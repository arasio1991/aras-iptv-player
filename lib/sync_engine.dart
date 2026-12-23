import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';
import 'package:xml/xml.dart';

import 'db.dart';
import 'db_ffi.dart';
import 'models.dart';
import 'xtream_service.dart';

/// v2.0 sync engine — the XCIPTV system, in our own code.
///
/// Behavior copied from the XCIPTV evidence (PCAP2 + REA binary):
/// - ONE 6-request PARALLEL burst (3 tiny category lists + 3 full
///   lists), 50 s timeout, **0 retries**. Categories paint as soon
///   as the tiny lists land; the big lists fill the DB behind them.
/// - Each list is parsed + inserted in a BACKGROUND isolate, in a
///   single SQLite transaction (atomic replace). A killed sync loses
///   only the in-flight list — completed lists are marked in
///   sync_state, so the next run RESUMES where it stopped.
/// - No per-category network requests, no re-fetch on home return.
///   Manual refresh any time; plus a daily auto-refresh (v3.0.1)
///   when the last sync is >= 24 h old (see [DbLibrary]).
/// - EPG: ONE bulk xmltv.php, at most once per 12 h, parsed into
///   the DB in the background, never blocking home.
/// - Posters are NOT fetched here at all: the panel's
///   `stream_icon`/`cover` URLs are stored verbatim and the image
///   pipeline loads them lazily from the CDN (see PosterImage).
///
/// The HTTP fetch runs on the main isolate (async I/O — it never
/// blocks the UI thread) so the request count is injectable and
/// countable in tests (MockClient); the heavy work (UTF-8 decode,
/// JSON parse of ~12 MB, row mapping, SQLite insert) runs in
/// background isolates via [Isolate.run].

/// Progress of a sync: one event per list that finishes.
class SyncProgress {
  final String listKey;
  final int doneLists;
  final int totalLists;
  final int count;

  const SyncProgress({
    required this.listKey,
    required this.doneLists,
    required this.totalLists,
    required this.count,
  });

  double get fraction =>
      totalLists > 0 ? (doneLists / totalLists).clamp(0.0, 1.0) : 0.0;
}

/// Result of [SyncEngine.sync].
class SyncReport {
  /// Rows inserted per list key (only lists fetched this run).
  final Map<String, int> counts;

  /// List keys that failed this run (stayed incomplete → retried
  /// next sync).
  final List<String> failed;
  final int totalLists;
  final int doneLists;

  /// True when at least one list failed with [InvalidCredentials]
  /// (a 401 whose body parses as `user_info.auth == 0`). The UI
  /// uses this to offer re-login instead of a pointless retry —
  /// without it a credentials failure would look exactly like a
  /// temporarily busy server.
  final bool authFailed;

  /// True when at least one list was fetched fine but could not be
  /// saved (v2.0.2: PCAP3 — the phone downloads all 6 lists, yet
  /// every background-isolate save failed). The UI uses this to say
  /// the save failed instead of blaming the server.
  final bool insertFailed;

  const SyncReport({
    required this.counts,
    required this.failed,
    required this.totalLists,
    required this.doneLists,
    this.authFailed = false,
    this.insertFailed = false,
  });

  bool get allComplete => failed.isEmpty && doneLists >= totalLists;
}

/// Which of the 6 lists still need fetching. Pure (unit-tested):
/// everything not marked complete, or all 6 on a forced refresh.
List<String> listsNeedingSync(
  Set<String> complete, {
  bool force = false,
}) {
  if (force) return List.of(SyncLists.all);
  return SyncLists.all.where((k) => !complete.contains(k)).toList();
}

/// EPG 12-hour gate (pure, unit-tested): download when never done,
/// or when the last download is 12 h or older.
bool shouldDownloadEpg(int lastDownloadMs, int nowMs) {
  if (lastDownloadMs <= 0) return true;
  return nowMs - lastDownloadMs >=
      const Duration(hours: 12).inMilliseconds;
}

/// Parses one fetched list's bytes into DB rows. Pure (unit-tested,
/// no I/O): UTF-8 decode + JSON parse + the tested parse functions
/// + the row mappers. Rows with an unusable id (0) are dropped —
/// the panel always sends real ids; a 0 means a malformed entry.
List<Map<String, Object?>> parseListRows(
  String listKey,
  Uint8List bytes,
  XtreamAccount account,
) {
  final text = utf8.decode(bytes, allowMalformed: true);
  final decoded = jsonDecode(text);
  switch (listKey) {
    case SyncLists.liveCategories:
      return [
        for (final c in parseCategories(decoded)) categoryRow('live', c),
      ];
    case SyncLists.vodCategories:
      return [
        for (final c in parseCategories(decoded)) categoryRow('vod', c),
      ];
    case SyncLists.seriesCategories:
      return [
        for (final c in parseCategories(decoded)) categoryRow('series', c),
      ];
    case SyncLists.liveStreams:
      return [
        for (final c in parseLiveStreams(decoded, account, const {}))
          if (c.streamId > 0) liveRow(c),
      ];
    case SyncLists.vodStreams:
      return [
        for (final m in parseVodStreams(decoded, account, const {}))
          if (m.streamId > 0) vodRow(m),
      ];
    case SyncLists.series:
      return [
        for (final s in parseSeriesList(decoded, account, const {}))
          if ((int.tryParse(s.seriesId ?? '') ?? 0) > 0) seriesRow(s),
      ];
    default:
      throw ArgumentError('Unknown sync list: $listKey');
  }
}

/// xmltv.php programme time: "20261027003000 +0300" (or without an
/// offset) → epoch seconds. 0 when unparseable (the programme is
/// dropped by the caller).
int xmltvEpoch(String raw) {
  final m = RegExp(
    r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\s*([+-]\d{4}))?',
  ).firstMatch(raw.trim());
  if (m == null) return 0;
  final utc = DateTime.utc(
    int.parse(m[1]!),
    int.parse(m[2]!),
    int.parse(m[3]!),
    int.parse(m[4]!),
    int.parse(m[5]!),
    int.parse(m[6]!),
  );
  var ms = utc.millisecondsSinceEpoch;
  final off = m[7];
  if (off != null) {
    final sign = off.startsWith('-') ? -1 : 1;
    final oh = int.parse(off.substring(1, 3));
    final om = int.parse(off.substring(3, 5));
    ms -= sign * (oh * 3600 + om * 60) * 1000;
  }
  return ms ~/ 1000;
}

/// Arguments for one background list-insert task. Everything in here
/// must be sendable across isolates (plain data only).
class _InsertTaskArgs {
  final String dbPath;
  final String listKey;
  final Uint8List bytes;
  final XtreamAccount account;
  final RootIsolateToken? token;
  final bool useFfi;

  /// True only when the task actually runs in a background isolate.
  /// sqflite returns the SAME database instance per path within one
  /// isolate — closing it inline would kill the main connection too.
  final bool closeAfter;

  const _InsertTaskArgs({
    required this.dbPath,
    required this.listKey,
    required this.bytes,
    required this.account,
    required this.token,
    required this.useFfi,
    required this.closeAfter,
  });
}

/// Background task: parse one list's bytes + atomic-replace it in
/// the DB + mark it complete. Runs in a background isolate via
/// [Isolate.run] (production) or directly on the calling isolate
/// (tests, with useFfi: true). Returns the inserted row count.
Future<int> _insertListTask(_InsertTaskArgs args) async {
  final factory = args.useFfi ? ffiDatabaseFactory() : databaseFactory;
  if (!args.useFfi && args.token != null) {
    // sqflite's method-channel factory needs the binary messenger
    // in a background isolate.
    BackgroundIsolateBinaryMessenger.ensureInitialized(args.token!);
  }
  final db = await AppDatabase.openAt(args.dbPath, factory: factory);
  try {
    final rows = parseListRows(args.listKey, args.bytes, args.account);
    return await db.replaceList(args.listKey, rows);
  } finally {
    if (args.closeAfter) await db.close();
  }
}

/// Arguments for the background EPG task (same sendability rule).
class _EpgTaskArgs {
  final String dbPath;
  final Uint8List bytes;
  final int nowMs;
  final RootIsolateToken? token;
  final bool useFfi;

  /// See [_InsertTaskArgs.closeAfter].
  final bool closeAfter;

  const _EpgTaskArgs({
    required this.dbPath,
    required this.bytes,
    required this.nowMs,
    required this.token,
    required this.useFfi,
    required this.closeAfter,
  });
}

/// Background task: parse a bulk xmltv.php document + atomically
/// replace the EPG tables + record the download time. Returns
/// (channels, programmes) counts. Throws on malformed XML — the
/// caller treats it as a failed EPG sync (no marker is set).
Future<(int, int)> _insertEpgTask(_EpgTaskArgs args) async {
  final factory = args.useFfi ? ffiDatabaseFactory() : databaseFactory;
  if (!args.useFfi && args.token != null) {
    BackgroundIsolateBinaryMessenger.ensureInitialized(args.token!);
  }
  final text = utf8.decode(args.bytes, allowMalformed: true);
  final doc = XmlDocument.parse(text);
  final channels = <Map<String, Object?>>[];
  final programmes = <Map<String, Object?>>[];
  for (final ch in doc.findAllElements('channel')) {
    final id = ch.getAttribute('id') ?? '';
    if (id.isEmpty) continue;
    final name =
        ch.getElement('display-name')?.innerText.trim() ?? '';
    channels.add({
      'channel_id': id,
      'display_name': name.isEmpty ? id : name,
    });
  }
  for (final pr in doc.findAllElements('programme')) {
    final channel = pr.getAttribute('channel') ?? '';
    final start = xmltvEpoch(pr.getAttribute('start') ?? '');
    final stop = xmltvEpoch(pr.getAttribute('stop') ?? '');
    if (channel.isEmpty || start == 0 || stop == 0) continue;
    programmes.add({
      'channel_id': channel,
      'start': start,
      'stop': stop,
      'title': pr.getElement('title')?.innerText.trim() ?? '',
      'description': pr.getElement('desc')?.innerText.trim() ?? '',
    });
  }
  final db = await AppDatabase.openAt(args.dbPath, factory: factory);
  try {
    await db.replaceEpg(channels, programmes);
    await db.setEpgDownloadedAtMs(args.nowMs);
    return (channels.length, programmes.length);
  } finally {
    if (args.closeAfter) await db.close();
  }
}

class SyncEngine {
  /// XCIPTV's retry policy, seen in the binary: 50 s timeout,
  /// **0 retries** — no retry storm is possible by construction.
  static const fetchTimeout = Duration(seconds: 50);

  final XtreamAccount account;
  final AppDatabase db;
  final http.Client _client;

  /// False in tests: parse+insert runs inline on the calling
  /// isolate (with [useFfi]) instead of [Isolate.run].
  final bool useIsolates;

  /// True in tests: background tasks open the DB through the FFI
  /// factory (method channels are unavailable in test isolates).
  final bool useFfi;

  /// Optional explicit DB path (tests): when set, [sync] and
  /// [syncEpg] use this instead of [AppDatabase.dbPathFor] (which
  /// needs path_provider).
  final String? dbPath;

  /// v3.0.1 — EPG running guard: [syncEpg] must never run two
  /// downloads near each other. The 12 h gate timestamp is written
  /// only at the END of the insert, so without this guard a second
  /// concurrent call sees the old timestamp and downloads the
  /// whole xmltv.php again (PCAP4: twice in 16 s).
  bool _epgRunning = false;

  SyncEngine({
    required this.account,
    required this.db,
    http.Client? client,
    this.useIsolates = true,
    this.useFfi = false,
    this.dbPath,
  }) : _client = client ?? http.Client();

  /// The 6 burst URLs, keyed by sync-list key.
  Map<String, String> get burstUrls => {
        SyncLists.liveCategories: account.liveCategoriesUrl,
        SyncLists.vodCategories: account.vodCategoriesUrl,
        SyncLists.seriesCategories: account.seriesCategoriesUrl,
        SyncLists.liveStreams: account.liveStreamsAllUrl,
        SyncLists.vodStreams: account.vodStreamsAllUrl,
        SyncLists.series: account.seriesAllUrl,
      };

  /// One panel GET: 50 s timeout, 0 retries. A 401 is decided from
  /// its body ([classify401Body]); every other failure is a
  /// temporarily busy server — never bad credentials.
  Future<Uint8List> fetchBytes(String url) async {
    final res = await _client.get(Uri.parse(url)).timeout(fetchTimeout);
    if (res.statusCode == 401) throw classify401Body(res.bodyBytes);
    if (res.statusCode != 200) throw const ServerBusyException();
    if (res.bodyBytes.isEmpty) throw const ServerBusyException();
    return res.bodyBytes;
  }

  /// Runs the sync.
  ///
  /// v2.0.2 (PCAP3, 2026-10-27): the 6 network fetches stay
  /// parallel — the capture proved all 6 return 200 with complete
  /// bodies in ~2 s — but the SAVES are now SEQUENTIAL, one list
  /// at a time. The v2.0 design ran 6 parallel background-isolate
  /// inserts on one SQLite file and on the user's phone every one
  /// of them failed (0/6 with a perfect network), so the app blamed
  /// the server for a local save failure. Sequential saves remove
  /// the write contention, and each save retries inline on the main
  /// isolate when the background isolate fails ([_insertOne]).
  /// [onProgress] fires once per list that finishes.
  Future<SyncReport> sync({
    bool force = false,
    void Function(SyncProgress)? onProgress,
  }) async {
    final complete = force ? <String>{} : await db.completeLists();
    final needed = listsNeedingSync(complete, force: force);
    final counts = <String, int>{};
    final failed = <String>[];
    if (needed.isEmpty) {
      counts['live'] = await db.itemCount('live_streams');
      counts['vod'] = await db.itemCount('vods');
      counts['series'] = await db.itemCount('series');
      return SyncReport(
        counts: counts,
        failed: failed,
        totalLists: SyncLists.all.length,
        doneLists: SyncLists.all.length,
      );
    }
    if (force) await db.clearSyncState();
    final path = dbPath ?? await AppDatabase.dbPathFor(account);
    final token = RootIsolateToken.instance;
    var done = SyncLists.all.length - needed.length;
    var authFailed = false;
    var insertFailed = false;
    Future<void> recordFailure(String key) async {
      failed.add(key);
      // Informational marker only — the list stays incomplete so
      // the next sync retries it (resume).
      await db.setSyncValue(
        key,
        'failed:${DateTime.now().millisecondsSinceEpoch}',
      );
    }

    // 1. Fetch all needed lists in parallel (proven safe).
    final fetched = <String, Uint8List>{};
    await Future.wait(needed.map((key) async {
      try {
        fetched[key] = await fetchBytes(burstUrls[key]!);
      } catch (e) {
        if (e is InvalidCredentials) authFailed = true;
        await recordFailure(key);
      }
    }));
    // 2. Save sequentially, one writer at a time.
    for (final key in needed) {
      final bytes = fetched[key];
      if (bytes == null) continue; // fetch failed, already recorded
      try {
        final count = await _insertOne(key, bytes, path, token);
        done++;
        counts[key] = count;
        onProgress?.call(SyncProgress(
          listKey: key,
          doneLists: done,
          totalLists: SyncLists.all.length,
          count: count,
        ));
      } catch (_) {
        // The bytes arrived fine but could not be saved — a local
        // failure, never the server. Report it as such so the UI
        // does not blame the server.
        insertFailed = true;
        await recordFailure(key);
      }
    }
    return SyncReport(
      counts: counts,
      failed: failed,
      totalLists: SyncLists.all.length,
      doneLists: done,
      authFailed: authFailed,
      insertFailed: insertFailed,
    );
  }

  /// Saves one fetched list. Tries the background isolate first
  /// (keeps big JSON parses off the UI thread); when the isolate
  /// save fails or hangs, retries inline on the calling isolate
  /// with the already-open database — a fetched list is never lost
  /// to a broken isolate channel. (v2.0.2: PCAP3 proved the phone
  /// downloads all 6 lists fine, yet every isolate save failed.)
  Future<int> _insertOne(
    String key,
    Uint8List bytes,
    String dbPath,
    RootIsolateToken? token,
  ) async {
    final inBackground = useIsolates && token != null;
    final args = _InsertTaskArgs(
      dbPath: dbPath,
      listKey: key,
      bytes: bytes,
      account: account,
      token: token,
      useFfi: useFfi,
      closeAfter: inBackground,
    );
    if (inBackground) {
      try {
        return await Isolate.run(() => _insertListTask(args)).timeout(
          const Duration(seconds: 30),
        );
      } catch (_) {
        // Fall through to the inline retry below.
      }
    }
    return _insertListTask(_InsertTaskArgs(
      dbPath: dbPath,
      listKey: key,
      bytes: bytes,
      account: account,
      token: null,
      useFfi: useFfi,
      closeAfter: false,
    ));
  }

  /// Bulk EPG sync (XCIPTV: one xmltv.php, at most once per 12 h).
  /// Returns true when a download actually happened. Never throws —
  /// a failure just means "try again later", never a blocked home.
  ///
  /// v3.0.1 — double-download guard: a second concurrent call
  /// returns false immediately ([_epgRunning]), and the 12 h gate
  /// is re-checked after acquiring the guard, so a call that
  /// started while another was in flight cannot slip through on
  /// the stale timestamp. The insert gets the same isolate →
  /// inline fallback the catalog lists got in v2.0.2, so the
  /// download timestamp actually gets written.
  Future<bool> syncEpg() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!shouldDownloadEpg(await db.epgDownloadedAtMs(), now)) {
      return false;
    }
    if (_epgRunning) return false;
    _epgRunning = true;
    try {
      // Re-check the gate after acquiring the guard: the timestamp
      // may have been written while this call was waiting.
      if (!shouldDownloadEpg(await db.epgDownloadedAtMs(), now)) {
        return false;
      }
      final bytes = await fetchBytes(account.xmltvUrl);
      final path = dbPath ?? await AppDatabase.dbPathFor(account);
      final token = RootIsolateToken.instance;
      await _insertEpgOne(bytes, now, path, token);
      return true;
    } catch (_) {
      return false;
    } finally {
      _epgRunning = false;
    }
  }

  /// Saves one fetched EPG document. Tries the background isolate
  /// first (keeps the XML parse off the UI thread); when the
  /// isolate save fails or hangs, retries inline on the calling
  /// isolate with the already-open database — mirrors [_insertOne]
  /// (v2.0.2). Without this, a failed isolate insert leaves the
  /// download timestamp unwritten and the next call downloads
  /// the whole document again.
  Future<void> _insertEpgOne(
    Uint8List bytes,
    int nowMs,
    String dbPath,
    RootIsolateToken? token,
  ) async {
    final inBackground = useIsolates && token != null;
    final args = _EpgTaskArgs(
      dbPath: dbPath,
      bytes: bytes,
      nowMs: nowMs,
      token: token,
      useFfi: useFfi,
      closeAfter: inBackground,
    );
    if (inBackground) {
      try {
        await Isolate.run(() => _insertEpgTask(args)).timeout(
          const Duration(seconds: 30),
        );
        return;
      } catch (_) {
        // Fall through to the inline retry below.
      }
    }
    await _insertEpgTask(_EpgTaskArgs(
      dbPath: dbPath,
      bytes: bytes,
      nowMs: nowMs,
      token: null,
      useFfi: useFfi,
      closeAfter: false,
    ));
  }

  /// Episodes for one series: DB first (no network when already
  /// saved), else ONE get_series_info request via the existing
  /// service + save to the DB. The returned item keeps the original
  /// series' rating/added/category (the service's loader drops them).
  Future<SeriesItem> episodesFor(
    SeriesItem series,
    XtreamService service,
  ) async {
    final id = int.tryParse(series.seriesId ?? '') ?? 0;
    if (id == 0) return series;
    if (await db.hasEpisodes(id)) {
      final eps = await db.episodesForSeries(id);
      return SeriesItem(
        name: series.name,
        group: series.group,
        logo: series.logo,
        seriesId: series.seriesId,
        episodes: eps,
        rating: series.rating,
        added: series.added,
        categoryId: series.categoryId,
      );
    }
    final loaded = await service.fetchSeriesEpisodes(account, series);
    if (loaded.episodes.isNotEmpty) {
      await db.saveEpisodes(
        id,
        [for (final e in loaded.episodes) episodeRow(id, e)],
      );
    }
    return SeriesItem(
      name: series.name,
      group: series.group,
      logo: series.logo,
      seriesId: series.seriesId,
      episodes: loaded.episodes,
      rating: series.rating,
      added: series.added,
      categoryId: series.categoryId,
    );
  }
}
