import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'panel_detail.dart';

class InvalidCredentials implements Exception {}

/// The server is temporarily refusing requests (flood block after a
/// burst, timeout, truncated/empty body, HTTP 404/403/5xx).
///
/// IMPORTANT (v1.4): this is NOT bad credentials. It must never log
/// the user out or push them to re-login — the panel recovers on its
/// own after ~a minute.
class ServerBusyException implements Exception {
  final String message;

  const ServerBusyException([
    this.message = 'السيرفر ما عم يرد حالياً — استنى 60 ثانية وجرّب بعدين',
  ]);
}

/// Maps a failed fetch to the right exception.
///
/// v1.6: a bare HTTP status is NEVER enough to call the credentials
/// bad. Only a 401 whose body actually parses as `auth=0` means bad
/// credentials (see [_classify401] — used by [_fetchJson]); every
/// other failure — 404/403/5xx, timeouts, empty/truncated bodies,
/// and a 401 with an empty or unparseable body — is a temporarily
/// unresponsive server.
Exception classifyFetchError({
  int? statusCode,
  bool timedOut = false,
  bool emptyBody = false,
}) {
  return const ServerBusyException();
}

/// Decides what an HTTP 401 means from its BODY (v1.6): only a body
/// that parses as JSON with `user_info.auth == 0` is bad credentials.
/// An empty/unparseable body, or a body that says auth=1, is a
/// temporarily unresponsive server (the panel answers 401 on stream
/// URLs while the single connection slot is occupied, and on API
/// calls during a flood block).
Exception _classify401(List<int> bodyBytes) {
  try {
    if (bodyBytes.isEmpty) return const ServerBusyException();
    final decoded = jsonDecode(utf8.decode(bodyBytes, allowMalformed: true));
    final info = decoded is Map ? decoded['user_info'] : null;
    if (info is Map) {
      final auth = info['auth'];
      if (auth == 0 || auth == '0') return InvalidCredentials();
    }
  } catch (_) {
    // Unparseable body: not provably bad credentials.
  }
  return const ServerBusyException();
}

/// Public wrapper for [_classify401] (v2.0): the sync engine's
/// background isolate tasks classify 401s with the same rule —
/// only a body that parses as `user_info.auth == 0` is bad
/// credentials; anything else is a temporarily busy server.
Exception classify401Body(List<int> bodyBytes) => _classify401(bodyBytes);
String cacheSuffix(String key) {
  var hash = 5381;
  for (final c in key.codeUnits) {
    hash = ((hash << 5) + hash + c) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// Progress of a playlist load. The bar only ever moves forward:
/// - JSON path (v1.3): done/total are categories, text is
///   "جارٍ تحميل القنوات... فئة X من Y".
/// - M3U fallback (v1.2): done/total are bytes, text is a percentage
///   or megabytes downloaded.
class LoadProgress {
  final int done;
  final int total;
  final String text;

  const LoadProgress({
    required this.done,
    required this.total,
    required this.text,
  });

  double get fraction => total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
}

/// One Xtream category (live / VOD / series).
class XtreamCategory {
  final String id;
  final String name;

  const XtreamCategory({required this.id, required this.name});
}

/// Talks to the Xtream Codes server.
///
/// LOADING STRATEGY (v1.5 — lazy):
/// Startup makes at most 4 small requests: get_account_info (1) +
/// the 3 category lists. NO streams are fetched at startup. A
/// category's streams load only when the user opens that category
/// (one request), and are cached per category per account. v1.3 fired
/// ~250 requests in parallel and v1.4 the same ~250 sequentially
/// (~3/sec) — both tripped the panel's flood block (empty HTTP 404
/// for ~1 min). The request COUNT was the problem, not the
/// parallelism, so v1.5 never fetches all categories up front.
/// "Load all for search" exists as an explicit user action only:
/// one request every 2 seconds, with progress and a stop button.
/// 2. Last resort: the streamed M3U download (38 MB) with the
/// stale-cache fallback. The server ignores HTTP Range (returns the
/// full file with HTTP 200), so byte-resume is impossible — but a
/// stalled download is now PARSED PARTIALLY (v1.5): the complete
/// entries that arrived are shown immediately and the list is marked
/// partial, with an "إكمال التحميل" button to re-download.
/// 3. Login validation uses get_account_info (tiny response).
/// Live stream URLs are {server}/{user}/{pass}/{id} (no extension, no
/// /live/ segment — the /live/{u}/{p}/{id}.ts form returns 401 here).
///
/// ERROR MAPPING (v1.6): only a 401 whose BODY parses as auth=0
/// means bad credentials. HTTP 404/403/5xx, timeouts, empty bodies
/// and a 401 with an empty/unparseable body are a temporarily
/// unresponsive server (ServerBusyException) and must never log the
/// user out.
///
/// ENCODING NOTE (v1.1 fix): the server sends NO charset header, so
/// Dart's http package decodes `res.body` as Latin-1 and Arabic
/// group-titles come out as mojibake. Everything here decodes from
/// `res.bodyBytes` with `utf8.decode` explicitly.
///
/// USER-AGENT (v1.6): no custom header is sent anywhere — the
/// verified working ffprobe test used a stock UA, and an unknown
/// custom UA may be rejected on streams. The http client and the
/// player both use their library defaults.
class XtreamService {
  /// Delay between sequential requests (flood protection, v1.4).
  static const interRequestDelay = Duration(milliseconds: 300);

  /// Delay between requests of the explicit "load all for search"
  /// action (v1.5): one request every 2 seconds, user-initiated only.
  static const loadAllDelay = Duration(seconds: 2);

  /// Injectable HTTP client (v1.5): tests pass a MockClient so the
  /// request count can be asserted; production uses a real client.
  final http.Client _client;

  XtreamService({http.Client? client}) : _client = client ?? http.Client();

  /// In-memory cache of series episodes loaded via get_series_info.
  final _seriesCache = <String, SeriesItem>{};

  /// In-memory cache of series panel details (v3.0.3): populated
  /// whenever a get_series_info response parses (see
  /// [fetchSeriesEpisodes]) — the same response carries both the
  /// episodes and the `info` detail payload.
  final Map<String, PanelDetail?> _seriesInfoCache = {};

  /// Fetches and parses get_account_info. Throws [InvalidCredentials]
  /// only when the server answers 401 with a body that parses as
  /// auth=0 (or a parsed auth=0 / non-Active status, checked by the
  /// caller via [AccountInfo.isValid]); anything else throws
  /// [ServerBusyException].
  Future<AccountInfo> getAccountInfo(XtreamAccount account) async {
    final decoded = await _fetchJson(account.accountInfoUrl);
    if (decoded is! Map<String, dynamic>) {
      if (decoded is Map) {
        return AccountInfo.fromJson(Map<String, dynamic>.from(decoded));
      }
      throw const ServerBusyException();
    }
    return AccountInfo.fromJson(decoded);
  }

  /// True when the account's single stream slot is currently in use
  /// (v1.6). Returns false when the slot is free OR when the check
  /// itself fails — a failed check must never block playback.
  Future<bool> isSlotBusy(XtreamAccount account) async {
    try {
      final info = await getAccountInfo(account);
      return info.maxConnections > 0 &&
          info.activeConnections >= info.maxConnections;
    } catch (_) {
      return false;
    }
  }

  /// Polls the account info until the stream slot frees up (v1.6).
  /// Returns true when the slot is free (or the check is
  /// unavailable); false when the slot is still busy after
  /// [maxPolls] checks spaced [interval] apart (~2 minutes by
  /// default). [onBusy] fires on every busy check so the UI can say
  /// it is waiting. Never throws.
  Future<bool> waitForFreeSlot(
    XtreamAccount account, {
    Duration interval = const Duration(seconds: 10),
    int maxPolls = 12,
    void Function()? onBusy,
  }) async {
    for (var i = 0; i < maxPolls; i++) {
      if (!await isSlotBusy(account)) return true;
      onBusy?.call();
      if (i == maxPolls - 1) break;
      await Future.delayed(interval);
    }
    return false;
  }

  /// Returns (true, null) when the credentials are valid.
  /// A temporarily unresponsive server returns (false, 'busy' text) —
  /// it is NOT bad credentials and must not trigger a logout.
  /// At most 2 attempts with a 5s backoff (v1.6): login validation
  /// must not hammer a struggling server.
  Future<({bool ok, String? error})> validate(XtreamAccount account) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final info = await getAccountInfo(account);
        if (!info.isValid) {
          return (ok: false, error: 'بيانات الدخول غلط أو الاشتراك منتهي');
        }
        return (ok: true, error: null);
      } on InvalidCredentials {
        return (ok: false, error: 'بيانات الدخول غلط أو الاشتراك منتهي');
      } on ServerBusyException {
        // Retry below.
      } catch (_) {
        // Retry below.
      }
      if (attempt == 0) {
        await Future.delayed(const Duration(seconds: 5));
      }
    }
    return (
      ok: false,
      error: 'السيرفر ما عم يرد حالياً — استنى 60 ثانية وجرّب بعدين',
    );
  }

  /// Loads the playlist for any source — M3U download only (v1.5).
  ///
  /// The old JSON full-load (v1.3/v1.4: fetch every category up
  /// front) is GONE: it fired ~250 requests and tripped the panel's
  /// flood block. Xtream accounts now load through [LazyLibrary]:
  /// 3 category lists at startup, streams lazily per category.
  /// This method is the M3U path: the primary loader for M3U
  /// accounts (also used by login validation) and the last-resort
  /// fallback for Xtream accounts when the category lists fail.
  /// A stalled download is parsed partially and marked
  /// [PlaylistData.isPartial] instead of failing outright.
  Future<PlaylistData> fetchPlaylist(
    PlaylistSource source, {
    bool forceRefresh = false,
    void Function(LoadProgress)? onProgress,
  }) async {
    if (source is M3uAccount) {
      return _fetchFromM3uUrl(
        source.url,
        source,
        forceRefresh: forceRefresh,
        onProgress: onProgress,
      );
    }
    final account = source as XtreamAccount;
    return _fetchFromM3u(
      account,
      forceRefresh: forceRefresh,
      onProgress: onProgress,
    );
  }

  /// The 3 category lists (live / VOD / series) — the ONLY requests
  /// the lazy loader makes at startup (v1.5). Fetched sequentially
  /// with [interRequestDelay] between them; a failing list yields an
  /// empty list instead of throwing so one bad list never blocks the
  /// other two. ONE attempt per list (v1.6): a retry would only add
  /// requests against a server that is already refusing.
  Future<CategoryLists> fetchCategoryLists(XtreamAccount account) async {
    final live = await _safeCategories(
      account.liveCategoriesUrl,
      timeout: const Duration(seconds: 15),
      attempts: 1,
    );
    await Future.delayed(interRequestDelay);
    final vod = await _safeCategories(
      account.vodCategoriesUrl,
      timeout: const Duration(seconds: 15),
      attempts: 1,
    );
    await Future.delayed(interRequestDelay);
    final series = await _safeCategories(
      account.seriesCategoriesUrl,
      timeout: const Duration(seconds: 15),
      attempts: 1,
    );
    return CategoryLists(live: live, vod: vod, series: series);
  }

  /// Fetches one category's streams (exactly ONE request, v1.5 lazy
  /// loading). The category name is passed in by the caller — the
  /// items' group is the category they came from, so no extra
  /// category-list request is needed here. 30s timeout, ONE attempt
  /// (v1.6): the category screen offers a manual retry for that
  /// category instead of hammering. Throws [ServerBusyException] on
  /// failure — never [InvalidCredentials] except on a 401 whose body
  /// parses as auth=0.
  Future<List<T>> fetchCategoryStreams<T>(
    XtreamAccount account,
    CategoryKind kind,
    XtreamCategory category,
  ) async {
    // The items of this category all belong to this category name.
    final names = {category.id: category.name};
    switch (kind) {
      case CategoryKind.live:
        final decoded = await _fetchJson(
          account.liveStreamsUrl(category.id),
          attempts: 1,
        );
        return parseLiveStreams(decoded, account, names) as List<T>;
      case CategoryKind.vod:
        final decoded = await _fetchJson(
          account.vodStreamsUrl(category.id),
          attempts: 1,
        );
        return parseVodStreams(decoded, account, names) as List<T>;
      case CategoryKind.series:
        final decoded = await _fetchJson(
          account.seriesListUrl(category.id),
          attempts: 1,
        );
        return parseSeriesList(decoded, account, names) as List<T>;
    }
  }

  // -------------------------------------------------------------------------
  // JSON API path (v1.3 primary, v1.4 sequential + progressive)
  // -------------------------------------------------------------------------

  /// Fetches one JSON document (v1.6: ONE attempt by default — a
  /// retry only ever happens when a caller explicitly passes
  /// attempts: 2, and then with a ≥5s backoff). A response must be
  /// HTTP 200 AND parse as valid JSON. A 401 is decided from its
  /// body ([_classify401]); every other failure throws
  /// [ServerBusyException].
  Future<dynamic> _fetchJson(
    String url, {
    Duration timeout = const Duration(seconds: 30),
    int attempts = 1,
  }) async {
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        final res = await _client.get(Uri.parse(url)).timeout(timeout);
        if (res.statusCode == 401) {
          throw _classify401(res.bodyBytes);
        }
        if (res.statusCode != 200) {
          throw classifyFetchError(statusCode: res.statusCode);
        }
        if (res.bodyBytes.isEmpty) {
          throw classifyFetchError(emptyBody: true);
        }
        final text = utf8.decode(res.bodyBytes, allowMalformed: true);
        final decoded = jsonDecode(text);
        if (decoded == null) {
          throw classifyFetchError(emptyBody: true);
        }
        return decoded;
      } on InvalidCredentials {
        rethrow;
      } on ServerBusyException {
        if (attempt == attempts - 1) rethrow;
        await Future.delayed(Duration(seconds: 5 * (attempt + 1)));
      } on TimeoutException {
        if (attempt == attempts - 1) {
          throw classifyFetchError(timedOut: true);
        }
        await Future.delayed(Duration(seconds: 5 * (attempt + 1)));
      } catch (_) {
        // FormatException (truncated body) and anything else: the
        // server answered but the payload is unusable — retry, then
        // report it as a busy server, never as bad credentials.
        if (attempt == attempts - 1) throw const ServerBusyException();
        await Future.delayed(Duration(seconds: 5 * (attempt + 1)));
      }
    }
    throw const ServerBusyException();
  }

  Future<List<XtreamCategory>> _safeCategories(
    String url, {
    Duration timeout = const Duration(seconds: 30),
    int attempts = 1,
  }) async {
    try {
      return parseCategories(
        await _fetchJson(url, timeout: timeout, attempts: attempts),
      );
    } on InvalidCredentials {
      rethrow;
    } catch (_) {
      return [];
    }
  }

  /// Loads a series' episodes lazily via get_series_info. Series that
  /// already carry episodes (M3U fallback) or have no series id are
  /// returned unchanged. Results are cached in memory for the session.
  Future<SeriesItem> fetchSeriesEpisodes(
    XtreamAccount account,
    SeriesItem series,
  ) async {
    if (series.seriesId == null || series.seriesId!.isEmpty) return series;
    if (series.episodes.isNotEmpty) return series;
    final cached = _seriesCache[series.seriesId!];
    if (cached != null) return cached;
    final decoded = await _fetchJson(account.seriesInfoUrl(series.seriesId!));
    // v3.0.3: the same response carries the `info` detail payload —
    // cache it so [fetchSeriesDetail] needs no second request.
    if (decoded is Map<String, dynamic>) {
      _seriesInfoCache[series.seriesId!] = PanelDetail.fromSeriesInfoJson(
        decoded,
      );
    } else if (decoded is Map) {
      _seriesInfoCache[series.seriesId!] = PanelDetail.fromSeriesInfoJson(
        Map<String, dynamic>.from(decoded),
      );
    }
    final episodes = parseSeriesEpisodes(decoded, account);
    final loaded = SeriesItem(
      name: series.name,
      group: series.group,
      logo: series.logo,
      seriesId: series.seriesId,
      episodes: episodes,
    );
    _seriesCache[series.seriesId!] = loaded;
    return loaded;
  }

  /// One get_vod_info request for a movie's panel detail (v3.0.3).
  /// No retries, no bursts — any failure (network, bad body,
  /// unparseable JSON) returns null, never throws.
  Future<PanelDetail?> fetchVodDetail(
    XtreamAccount account,
    int streamId,
  ) async {
    try {
      final decoded = await _fetchJson(account.vodInfoUrl(streamId));
      if (decoded is Map<String, dynamic>) {
        return PanelDetail.fromVodInfoJson(decoded);
      }
      if (decoded is Map) {
        return PanelDetail.fromVodInfoJson(Map<String, dynamic>.from(decoded));
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// A series' panel detail (v3.0.3): the session cache first
  /// (populated by [fetchSeriesEpisodes] whenever it parses a
  /// get_series_info response); otherwise one
  /// [fetchSeriesEpisodes] call, then the cache again (null when
  /// that fetch failed). Requires a real [SeriesItem] (with a
  /// name) — no dummy items are constructed here.
  Future<PanelDetail?> fetchSeriesDetail(
    XtreamAccount account,
    SeriesItem series,
  ) async {
    final id = series.seriesId;
    if (id == null || id.isEmpty) return null;
    final cached = _seriesInfoCache[id];
    if (cached != null) return cached;
    try {
      await fetchSeriesEpisodes(account, series);
    } catch (_) {
      return null;
    }
    return _seriesInfoCache[id];
  }

  // -------------------------------------------------------------------------
  // JSON cache (v1.3, playlist_v3.json; v1.4 per-account suffixed)
  // -------------------------------------------------------------------------

  Future<Directory> _docs() async => getApplicationDocumentsDirectory();

  String _suffix(PlaylistSource source) => cacheSuffix(source.cacheKey);

  Future<File> _jsonCacheFile(PlaylistSource source) async {
    final dir = await _docs();
    return File('${dir.path}/playlist_v3_${_suffix(source)}.json');
  }

  Future<File> _legacyJsonCacheFile() async {
    final dir = await _docs();
    return File('${dir.path}/playlist_v3.json');
  }

  Future<PlaylistData?> _loadJsonCache(PlaylistSource source) async {
    for (final file in [
      await _jsonCacheFile(source),
      await _legacyJsonCacheFile(),
    ]) {
      try {
        if (!await file.exists()) continue;
        // v1.7: NO expiry — a loaded list stays cached FOREVER until
        // the user manually refreshes. (The 12h TTL is gone.)
        final text = await file.readAsString(encoding: utf8);
        final decoded = jsonDecode(text);
        if (decoded is! Map<String, dynamic>) continue;
        final data = PlaylistData.fromJson(decoded);
        // A cache that decodes but holds nothing is corrupt, not empty.
        if (data.channels.isEmpty &&
            data.movies.isEmpty &&
            data.series.isEmpty) {
          continue;
        }
        return data;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// v3.0.4: true when the M3U JSON cache is missing or >= 24 h old.
  /// Mirrors `DbLibrary._dailyRefreshDue` (same 24 h window, measured
  /// from the newest cache file's modification time). A stale cache
  /// is never deleted here — it stays on disk as the fallback if a
  /// re-download fails — and a successful re-download refreshes the
  /// mtime via [_saveJsonCache], so this can never loop.
  Future<bool> _m3uJsonCacheStale(PlaylistSource source) async {
    DateTime? newest;
    for (final file in [
      await _jsonCacheFile(source),
      await _legacyJsonCacheFile(),
    ]) {
      try {
        if (!await file.exists()) continue;
        final modified = await file.lastModified();
        if (newest == null || modified.isAfter(newest)) {
          newest = modified;
        }
      } catch (_) {
        continue;
      }
    }
    if (newest == null) return true;
    return DateTime.now().difference(newest) >= const Duration(hours: 24);
  }

  Future<void> _saveJsonCache(PlaylistSource source, PlaylistData data) async {
    try {
      final file = await _jsonCacheFile(source);
      await file.writeAsString(jsonEncode(data.toJson()), encoding: utf8);
    } catch (_) {
      // Cache write failure must not fail the load.
    }
  }

  // -------------------------------------------------------------------------
  // M3U path (v1.2 downloader; v1.5 partial-aware)
  // Last resort only for Xtream accounts; primary for M3U accounts.
  // -------------------------------------------------------------------------

  /// The M3U file for a source (full download target).
  Future<File> _m3uFile(PlaylistSource source) async {
    final dir = await _docs();
    return File('${dir.path}/playlist_v2_${_suffix(source)}.m3u');
  }

  /// Parses any existing M3U file cache WITHOUT any network call
  /// (v1.5 startup fallback — a stale list beats an empty screen):
  /// the suffixed file, the legacy v1.1 file, the v1.0.2 file (with
  /// mojibake repair), and a kept partial download. Returns null when
  /// no file exists or nothing parses. [isPartial] is true when the
  /// data came from a partial download.
  Future<PlaylistData?> loadM3uFileCache(PlaylistSource source) async {
    final dir = await _docs();
    final file = await _m3uFile(source);
    final candidates = <(File, bool, bool)>[
      (file, false, false),
      (File('${file.path}.partial'), true, false),
      (File('${dir.path}/playlist_v2.m3u'), false, false),
      (File('${dir.path}/playlist.m3u'), false, true),
    ];
    for (final (candidate, partial, repair) in candidates) {
      try {
        if (!await candidate.exists()) continue;
        final raw = await candidate.readAsString(encoding: utf8);
        final text = repair ? repairMojibake(raw) : raw;
        // A kept partial download parses with its cut-off tail line
        // dropped (parsePartialM3u); full files parse normally.
        final data = partial
            ? await compute(parsePartialM3u, text)
            : await compute(parseM3u, text);
        if (data.channels.isEmpty &&
            data.movies.isEmpty &&
            data.series.isEmpty) {
          continue;
        }
        return data.copyWith(isStale: true, isPartial: partial);
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// Downloads an M3U playlist from a plain URL (M3U account mode),
  /// parses it and caches it as JSON. A stalled download is parsed
  /// partially (v1.5) and returned marked [PlaylistData.isPartial]
  /// instead of throwing — the complete entries that arrived are
  /// shown immediately.
  Future<PlaylistData> _fetchFromM3uUrl(
    String m3uUrl,
    PlaylistSource source, {
    bool forceRefresh = false,
    void Function(LoadProgress)? onProgress,
  }) async {
    if (!forceRefresh) {
      final cached = await _loadJsonCache(source);
      if (cached != null) {
        // v3.0.4: a JSON cache older than 24 h is stale — fall
        // through to re-download instead of returning it (BUG 2:
        // the playlist used to be frozen forever). The stale file
        // stays on disk as the fallback below if the download fails.
        if (!await _m3uJsonCacheStale(source)) return cached;
      } else {
        final fromFile = await loadM3uFileCache(source);
        if (fromFile != null) return fromFile;
      }
    }
    final file = await _m3uFile(source);
    try {
      final result = await _downloadM3u(m3uUrl, file, onProgress: onProgress);
      // A partial download parses with its cut-off tail dropped.
      final data = await compute(
        result.complete ? parseM3u : parsePartialM3u,
        result.text,
      );
      final marked = data.copyWith(isPartial: !result.complete);
      await _saveJsonCache(source, marked);
      return marked;
    } on ServerBusyException {
      // Fall through to the stale-cache fallback below.
    }
    final fromFile = await loadM3uFileCache(source);
    if (fromFile != null) return fromFile;
    // v3.0.4: the stale JSON cache is still better than an empty
    // screen when the re-download fails — never wipe the list on a
    // failed refresh.
    final staleJson = await _loadJsonCache(source);
    if (staleJson != null) return staleJson.copyWith(isStale: true);
    throw const ServerBusyException('تعذّر تحميل قائمة القنوات');
  }

  /// Downloads (or loads from cache) and parses the M3U playlist
  /// (Xtream fallback). Same partial-aware behaviour as
  /// [_fetchFromM3uUrl]: a stalled download still yields the entries
  /// that arrived, marked partial.
  Future<PlaylistData> _fetchFromM3u(
    XtreamAccount account, {
    bool forceRefresh = false,
    void Function(LoadProgress)? onProgress,
  }) async {
    final file = await _m3uFile(account);
    // v1.7: an existing M3U file is used FOREVER (no 12h expiry) —
    // only a manual refresh re-downloads it.
    if (!forceRefresh && await file.exists()) {
      final text = await file.readAsString(encoding: utf8);
      final data = await compute(parseM3u, text);
      return data;
    }
    try {
      final result = await _downloadM3u(
        account.playlistUrl,
        file,
        onProgress: onProgress,
      );
      // A partial download parses with its cut-off tail dropped.
      final data = await compute(
        result.complete ? parseM3u : parsePartialM3u,
        result.text,
      );
      return data.copyWith(isPartial: !result.complete);
    } on ServerBusyException {
      // Fall through to the stale-cache fallback below.
    }
    final fromFile = await loadM3uFileCache(account);
    if (fromFile != null) return fromFile;
    throw const ServerBusyException('تعذّر تحميل قائمة القنوات');
  }

  /// One streamed M3U download (v1.5, partial-aware).
  ///
  /// The playlist is ~38 MB and the user's connection is extremely
  /// slow, so the download streams to disk with progress reporting
  /// and a 10-minute overall timeout. Stall tolerance is 120s with
  /// no bytes (was 30s) — his connection regularly pauses for a
  /// minute. The server ignores HTTP Range, so a stalled download
  /// can NEVER resume from where it stopped; instead the partial
  /// file is KEPT (never deleted, never restarted from 0 silently)
  /// and its complete entries are parsed and returned with
  /// [M3uDownloadResult.complete] false. A 404 here is the flood
  /// block, NOT bad credentials (v1.4). Throws only when zero bytes
  /// arrived or the server refused the request outright.
  /// v3.0.4: uses the injected [_client] (not a fresh one) so the
  /// download is interceptable by a fake client in tests.
  Future<M3uDownloadResult> _downloadM3u(
    String url,
    File file, {
    void Function(LoadProgress)? onProgress,
  }) async {
    final request = http.Request('GET', Uri.parse(url));
    final streamed = await _client
        .send(request)
        .timeout(const Duration(seconds: 60))
        .catchError(
          (Object e) =>
              throw const ServerBusyException('تعذّر تحميل قائمة القنوات'),
          test: (e) => e is TimeoutException,
        );
    if (streamed.statusCode != 200) {
      throw classifyFetchError(statusCode: streamed.statusCode);
    }
    final len = streamed.contentLength;
    final total = len != null && len > 0 ? len : null;
    final partial = File('${file.path}.partial');
    final sink = partial.openWrite();
    var downloaded = 0;
    var stalled = false;
    final started = DateTime.now();
    try {
      await for (final chunk in streamed.stream.timeout(
        const Duration(seconds: 120),
      )) {
        sink.add(chunk);
        downloaded += chunk.length;
        onProgress?.call(
          LoadProgress(
            done: downloaded,
            total: total ?? 0,
            text: total != null && total > 0
                ? 'عم حمّل قائمة القنوات... ${(downloaded / total * 100).round()}%'
                : 'عم حمّل قائمة القنوات... ${(downloaded / 1048576).toStringAsFixed(1)} م.ب',
          ),
        );
        // Overall cap: even a trickling download stops after 15
        // minutes and yields what arrived (partial, not a failure).
        if (DateTime.now().difference(started) > const Duration(minutes: 15)) {
          stalled = true;
          break;
        }
      }
    } on TimeoutException {
      // Stalled (no bytes for 120s): keep what arrived.
      stalled = true;
    } finally {
      await sink.close();
    }
    if (downloaded == 0) {
      if (await partial.exists()) await partial.delete();
      throw const ServerBusyException('تعذّر تحميل قائمة القنوات');
    }
    // Decode from raw bytes: the server sends no charset, and
    // `res.body` would mis-decode Arabic as Latin-1 (mojibake).
    final bytes = await partial.readAsBytes();
    final text = utf8.decode(bytes, allowMalformed: true);
    if (!stalled) {
      await file.writeAsString(text, encoding: utf8);
      if (await partial.exists()) await partial.delete();
      return M3uDownloadResult(text: text, complete: true);
    }
    return M3uDownloadResult(text: text, complete: false);
  }

  /// Clears playlist caches. With [only], clears that account's
  /// suffixed files only; without it, clears every playlist cache
  /// file (including the legacy un-suffixed ones). Per-account
  /// caches (v1.5) are `playlist_v3_<hash>_...` — the hash is
  /// followed by '_' for category caches, so both separators match.
  Future<void> clearCache([PlaylistSource? only]) async {
    try {
      final dir = await _docs();
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.path.split('/').last;
        if (only != null) {
          final hash = _suffix(only);
          if (!name.contains('_${hash}_') && !name.contains('_$hash.')) {
            continue;
          }
        } else {
          if (!name.startsWith('playlist_') && name != 'playlist.m3u') {
            continue;
          }
        }
        await entity.delete();
      }
    } catch (_) {
      // Cache cleanup is best-effort.
    }
  }

  // -------------------------------------------------------------------------
  // Category-lists cache (v1.5): the 3 lists are tiny, so they are
  // cached on disk — v1.7: FOREVER, no 12h expiry. Startup usually
  // costs ZERO list requests.
  // -------------------------------------------------------------------------

  Future<File> _categoriesCacheFile(PlaylistSource source) async {
    final dir = await _docs();
    return File('${dir.path}/playlist_v3_${_suffix(source)}_categories.json');
  }

  /// Reads the cached category lists, or null when absent. v1.7:
  /// no expiry — once loaded, the lists stay until the user
  /// manually refreshes. Used by startup and by [LazyLibrary].
  Future<CategoryLists?> loadCachedCategoryLists(PlaylistSource source) async {
    try {
      final file = await _categoriesCacheFile(source);
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString(encoding: utf8));
      if (decoded is! Map<String, dynamic>) return null;
      return CategoryLists.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveCategoryLists(
    PlaylistSource source,
    CategoryLists lists,
  ) async {
    try {
      final file = await _categoriesCacheFile(source);
      await file.writeAsString(jsonEncode(lists.toJson()), encoding: utf8);
    } catch (_) {
      // Cache write failure must not fail the load.
    }
  }

  // -------------------------------------------------------------------------
  // Per-category stream cache (v1.5): each opened category is cached
  // separately per account — v1.7: FOREVER, no 12h expiry.
  // Re-opening it costs no request until a manual refresh.
  // -------------------------------------------------------------------------

  String _categoryCacheName(
    PlaylistSource source,
    CategoryKind kind,
    String categoryId,
  ) => 'playlist_v3_${_suffix(source)}_cat_${kind.name}_$categoryId.json';

  Future<File> _categoryCacheFile(
    PlaylistSource source,
    CategoryKind kind,
    String categoryId,
  ) async {
    final dir = await _docs();
    return File('${dir.path}/${_categoryCacheName(source, kind, categoryId)}');
  }

  /// Reads one category's cached items, or null. v1.7: no expiry —
  /// a loaded category stays cached until a manual refresh.
  Future<List<T>?> loadCategoryCache<T>(
    PlaylistSource source,
    CategoryKind kind,
    String categoryId,
    T Function(Map<String, dynamic>) fromJson,
  ) async {
    try {
      final file = await _categoryCacheFile(source, kind, categoryId);
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString(encoding: utf8));
      if (decoded is! Map<String, dynamic>) return null;
      final items = decoded['items'];
      if (items is! List) return null;
      return items
          .whereType<Map>()
          .map((m) => fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> saveCategoryCache<T>(
    PlaylistSource source,
    CategoryKind kind,
    String categoryId,
    List<T> items,
    Map<String, dynamic> Function(T) toJson,
  ) async {
    try {
      final file = await _categoryCacheFile(source, kind, categoryId);
      await file.writeAsString(
        jsonEncode({
          'kind': kind.name,
          'id': categoryId,
          'items': items.map(toJson).toList(),
        }),
        encoding: utf8,
      );
    } catch (_) {
      // Cache write failure must not fail the load.
    }
  }
}

// ---------------------------------------------------------------------------
// Lazy loading model (v1.5)
// ---------------------------------------------------------------------------

/// Which kind of content a category holds.
enum CategoryKind { live, vod, series }

/// Per-category load state (v1.5). A failed category shows a retry
/// button for THAT category only — never a global failure.
enum CategoryLoadState { notLoaded, loading, loaded, failed }

/// The 3 category lists (live / VOD / series) — the only thing the
/// lazy loader fetches at startup.
class CategoryLists {
  final List<XtreamCategory> live;
  final List<XtreamCategory> vod;
  final List<XtreamCategory> series;

  const CategoryLists({
    required this.live,
    required this.vod,
    required this.series,
  });

  bool get isEmpty => live.isEmpty && vod.isEmpty && series.isEmpty;

  int get total => live.length + vod.length + series.length;

  Map<String, dynamic> toJson() => {
    'live': live.map((c) => {'id': c.id, 'name': c.name}).toList(),
    'vod': vod.map((c) => {'id': c.id, 'name': c.name}).toList(),
    'series': series.map((c) => {'id': c.id, 'name': c.name}).toList(),
  };

  factory CategoryLists.fromJson(Map<String, dynamic> json) => CategoryLists(
    live: _catsFromJson(json['live']),
    vod: _catsFromJson(json['vod']),
    series: _catsFromJson(json['series']),
  );
}

List<XtreamCategory> _catsFromJson(dynamic v) {
  if (v is! List) return [];
  return v
      .whereType<Map>()
      .map(
        (m) => XtreamCategory(
          id: m['id']?.toString() ?? '',
          name: m['name']?.toString() ?? '',
        ),
      )
      .where((c) => c.id.isNotEmpty && c.name.isNotEmpty)
      .toList();
}

/// Result of an M3U download (v1.5, partial-aware). The server ignores
/// HTTP Range, so a stalled download can never resume — instead the
/// complete entries that arrived are returned with [complete] false.
class M3uDownloadResult {
  final String text;
  final bool complete;

  const M3uDownloadResult({required this.text, required this.complete});
}

/// One category in the lazy library. [isLegacy] marks a
/// pseudo-category built from an old full cache / M3U (id
/// `legacy:<group name>`): its items are already in memory and it is
/// never fetched from the server.
class LazyCategory {
  final CategoryKind kind;
  final XtreamCategory category;
  final bool isLegacy;
  CategoryLoadState state;
  List<Channel> channels;
  List<Movie> movies;
  List<SeriesItem> series;

  LazyCategory({
    required this.kind,
    required this.category,
    this.isLegacy = false,
    this.state = CategoryLoadState.notLoaded,
    List<Channel>? channels,
    List<Movie>? movies,
    List<SeriesItem>? series,
  }) : channels = channels ?? const [],
       movies = movies ?? const [],
       series = series ?? const [];

  int get itemCount => switch (kind) {
    CategoryKind.live => channels.length,
    CategoryKind.vod => movies.length,
    CategoryKind.series => series.length,
  };
}

/// Maps a full [PlaylistData] (old cache / M3U) onto category ids.
/// Items whose group name matches a category name land under that
/// category's id; unmatched groups map to `legacy:<group>` so they
/// are still shown as already-loaded legacy categories.
Map<String, List<T>> mapItemsToCategories<T>(
  List<T> items,
  String Function(T) groupOf,
  List<XtreamCategory> cats,
) {
  final byName = {for (final c in cats) c.name: c.id};
  final out = <String, List<T>>{};
  for (final item in items) {
    final g = groupOf(item);
    final key = byName[g] ?? 'legacy:$g';
    (out[key] ??= []).add(item);
  }
  return out;
}

/// The lazy library (v1.5): owns the category lists and every
/// category's items + load state, and notifies listeners on change.
///
/// Startup ([initialize]) costs at most 4 small requests:
/// get_account_info is fetched by the home screen (1) + the 3
/// category lists — and usually 0, because the lists are cached on
/// disk FOREVER (v1.7: no expiry — lists stay until the user
/// manually refreshes). NO streams are fetched at startup. A
/// category's streams load only when the user opens it
/// ([loadCategory], exactly one request, per-category disk cache). Search works across
/// already-loaded categories; [loadAllForSearch] is an explicit,
/// stoppable, 1-request-per-2-seconds background action.
///
/// REFRESH (v1.6 manual only, v1.7 never-expiring): there is NO
/// background refresh on open any more — the v1.5 auto-refresh
/// fired requests while the user was trying to watch — and caches
/// never expire on their own either. The user refreshes from
/// Settings or the app-bar button ([refreshLists]) and only then
/// are the lists re-fetched.
class LazyLibrary extends ChangeNotifier {
  final XtreamService service;
  final PlaylistSource source;

  LazyLibrary({required this.service, required this.source});

  List<LazyCategory> liveCategories = [];
  List<LazyCategory> vodCategories = [];
  List<LazyCategory> seriesCategories = [];

  bool listsLoaded = false;
  bool listsFailed = false;
  bool listsFromCache = false;

  /// True when the shown data came from an old cache.
  bool isStale = false;

  /// True when the shown M3U list is incomplete (v1.5 partial).
  bool isPartial = false;

  bool m3uResuming = false;

  /// "Load all for search" progress.
  bool loadingAll = false;
  int loadAllDone = 0;
  int loadAllTotal = 0;
  bool _stopLoadAll = false;

  final _inFlight = <String, Future<void>>{};
  PlaylistData? _legacyData;

  List<LazyCategory> categoriesOf(CategoryKind kind) => switch (kind) {
    CategoryKind.live => liveCategories,
    CategoryKind.vod => vodCategories,
    CategoryKind.series => seriesCategories,
  };

  int get totalCategories =>
      liveCategories.length + vodCategories.length + seriesCategories.length;

  int get loadedCategoryCount => [
    ...liveCategories,
    ...vodCategories,
    ...seriesCategories,
  ].where((c) => c.state == CategoryLoadState.loaded).length;

  int get totalChannels =>
      liveCategories.fold(0, (s, c) => s + c.channels.length);

  int get totalMovies => vodCategories.fold(0, (s, c) => s + c.movies.length);

  int get totalSeries =>
      seriesCategories.fold(0, (s, c) => s + c.series.length);

  bool get hasAnyData =>
      totalChannels > 0 || totalMovies > 0 || totalSeries > 0;

  bool get hasLists =>
      liveCategories.isNotEmpty ||
      vodCategories.isNotEmpty ||
      seriesCategories.isNotEmpty;

  List<Channel> searchLive(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return [];
    return liveCategories
        .expand((c) => c.channels)
        .where((ch) => ch.name.toLowerCase().contains(q))
        .toList();
  }

  List<Movie> searchMovies(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return [];
    return vodCategories
        .expand((c) => c.movies)
        .where((m) => m.name.toLowerCase().contains(q))
        .toList();
  }

  List<SeriesItem> searchSeries(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return [];
    return seriesCategories
        .expand((c) => c.series)
        .where((s) => s.name.toLowerCase().contains(q))
        .toList();
  }

  /// Category-name search (v1.6): filters the loaded category lists
  /// by name. Needs no network — the names come from the lists — so
  /// it works even when no category's streams are loaded yet. Used
  /// by the tab search boxes next to the loaded-items results.
  List<LazyCategory> searchCategories(CategoryKind kind, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return [];
    return categoriesOf(kind)
        .where((c) => c.category.name.toLowerCase().contains(q))
        .toList();
  }

  /// Startup: cached lists (0 requests) + any existing full cache
  /// (JSON v1.3/v1.4, M3U files — 0 requests), then the 3 category
  /// lists only when no cached lists exist. Throws
  /// [InvalidCredentials] only when the server answers 401 — the
  /// home screen turns that into the login error.
  Future<void> initialize() async {
    if (source is M3uAccount) {
      try {
        final data = await service.fetchPlaylist(source);
        _import(data, null);
      } catch (_) {
        listsFailed = true;
      }
      notifyListeners();
      return;
    }
    final account = source as XtreamAccount;
    // 1. Cached lists (0 requests).
    var lists = await service.loadCachedCategoryLists(account);
    listsFromCache = lists != null;
    // 2. Any existing full cache — imported with no network at all.
    //    v1.4 migration check: _loadJsonCache reads the suffixed
    //    playlist_v3_<hash>.json AND the legacy playlist_v3.json, so
    //    a v1.3 partial cache (814/0/0) is found and its channels are
    //    shown instead of an empty screen.
    final legacy = await _loadLegacyData();
    // 3. No cached lists: fetch them (3 small requests, max).
    if (lists == null) {
      try {
        final fetched = await service.fetchCategoryLists(account);
        lists = fetched.isEmpty ? null : fetched;
      } on InvalidCredentials {
        rethrow;
      } catch (_) {
        lists = null;
      }
    }
    if (lists != null) {
      await service.saveCategoryLists(account, lists);
      _applyLists(lists);
      if (legacy != null) _import(legacy, lists);
      listsLoaded = true;
      notifyListeners();
      // v1.6: NO background refresh here. Refreshing is manual only
      // (Settings / app-bar button) — never while the user is
      // trying to watch.
      return;
    }
    // Lists failed and no cached lists: show whatever we have as
    // legacy pseudo-categories, and try the lists once in the
    // background so the mapping can upgrade to real ids.
    if (legacy != null) {
      _import(legacy, null);
      listsFailed = true;
      notifyListeners();
      return;
    }
    // Nothing at all: last resort is the M3U download (partial-aware).
    try {
      final m3u = await service.fetchPlaylist(account, forceRefresh: true);
      _import(m3u, null);
    } catch (_) {
      listsFailed = true;
    }
    notifyListeners();
  }

  /// Re-fetches the 3 category lists (background-safe: failures keep
  /// the old lists). Returns true on success, false on failure —
  /// never throws (v3.0.4: the home screen shows the success SnackBar
  /// only when this returns true).
  ///
  /// v3.0.4 (BUG 1): M3U sources used to return early here — a silent
  /// no-op while the UI showed success. An M3U refresh now
  /// re-downloads the playlist (same body as [resumeM3uDownload]).
  Future<bool> refreshLists() async {
    if (source is M3uAccount) {
      try {
        final data = await service.fetchPlaylist(source, forceRefresh: true);
        _import(data, _currentLists());
        isPartial = data.isPartial;
        isStale = false;
        listsFailed = false;
        notifyListeners();
        return true;
      } catch (_) {
        return false;
      }
    }
    if (source is! XtreamAccount) return false;
    final account = source as XtreamAccount;
    CategoryLists? lists;
    try {
      final fetched = await service.fetchCategoryLists(account);
      lists = fetched.isEmpty ? null : fetched;
    } catch (_) {
      return false;
    }
    if (lists == null) return false;
    await service.saveCategoryLists(account, lists);
    _applyLists(lists);
    if (_legacyData != null) _import(_legacyData!, lists);
    listsLoaded = true;
    listsFailed = false;
    notifyListeners();
    return true;
  }

  /// Loads one category's streams: per-category disk cache first
  /// (0 requests), otherwise exactly one network request (v1.6: no
  /// retries inside the fetch — the category screen offers a manual
  /// retry for that category instead). Concurrent opens of the same
  /// category share one in-flight request. Legacy pseudo-categories
  /// and already-loaded categories return immediately.
  Future<void> loadCategory(LazyCategory cat) {
    if (cat.isLegacy) return Future.value();
    if (cat.state == CategoryLoadState.loaded) return Future.value();
    final key = '${cat.kind.name}|${cat.category.id}';
    final existing = _inFlight[key];
    if (existing != null) return existing;
    final fut = _loadCategoryNow(cat);
    _inFlight[key] = fut;
    return fut.whenComplete(() => _inFlight.remove(key));
  }

  /// Forces a fresh network fetch for a loaded category (the refresh
  /// action on the category screen). Legacy categories have no
  /// server id and cannot be re-fetched.
  Future<void> reloadCategory(LazyCategory cat) async {
    if (cat.isLegacy) return;
    cat.state = CategoryLoadState.notLoaded;
    cat.channels = const [];
    cat.movies = const [];
    cat.series = const [];
    notifyListeners();
    await loadCategory(cat);
  }

  Future<void> _loadCategoryNow(LazyCategory cat) async {
    cat.state = CategoryLoadState.loading;
    notifyListeners();
    if (source is XtreamAccount) {
      final cached = await _loadCategoryFromDisk(cat);
      if (cached) {
        cat.state = CategoryLoadState.loaded;
        notifyListeners();
        return;
      }
    }
    try {
      final account = source as XtreamAccount;
      switch (cat.kind) {
        case CategoryKind.live:
          cat.channels = await service.fetchCategoryStreams<Channel>(
            account,
            cat.kind,
            cat.category,
          );
        case CategoryKind.vod:
          cat.movies = await service.fetchCategoryStreams<Movie>(
            account,
            cat.kind,
            cat.category,
          );
        case CategoryKind.series:
          cat.series = await service.fetchCategoryStreams<SeriesItem>(
            account,
            cat.kind,
            cat.category,
          );
      }
      cat.state = CategoryLoadState.loaded;
      await _saveCategoryToDisk(cat);
    } catch (_) {
      cat.state = CategoryLoadState.failed;
    }
    notifyListeners();
  }

  Future<bool> _loadCategoryFromDisk(LazyCategory cat) async {
    switch (cat.kind) {
      case CategoryKind.live:
        final items = await service.loadCategoryCache<Channel>(
          source,
          cat.kind,
          cat.category.id,
          Channel.fromJson,
        );
        if (items == null) return false;
        cat.channels = items;
        return true;
      case CategoryKind.vod:
        final items = await service.loadCategoryCache<Movie>(
          source,
          cat.kind,
          cat.category.id,
          Movie.fromJson,
        );
        if (items == null) return false;
        cat.movies = items;
        return true;
      case CategoryKind.series:
        final items = await service.loadCategoryCache<SeriesItem>(
          source,
          cat.kind,
          cat.category.id,
          SeriesItem.fromJson,
        );
        if (items == null) return false;
        cat.series = items;
        return true;
    }
  }

  Future<void> _saveCategoryToDisk(LazyCategory cat) async {
    switch (cat.kind) {
      case CategoryKind.live:
        await service.saveCategoryCache<Channel>(
          source,
          cat.kind,
          cat.category.id,
          cat.channels,
          (c) => c.toJson(),
        );
      case CategoryKind.vod:
        await service.saveCategoryCache<Movie>(
          source,
          cat.kind,
          cat.category.id,
          cat.movies,
          (m) => m.toJson(),
        );
      case CategoryKind.series:
        await service.saveCategoryCache<SeriesItem>(
          source,
          cat.kind,
          cat.category.id,
          cat.series,
          (s) => s.toJson(),
        );
    }
  }

  /// Explicit "load all for search": every not-yet-loaded category,
  /// ONE request every 2 seconds, stoppable. Never automatic.
  Future<void> loadAllForSearch() async {
    if (loadingAll) return;
    final pending = [
      ...liveCategories,
      ...vodCategories,
      ...seriesCategories,
    ].where((c) => !c.isLegacy && c.state != CategoryLoadState.loaded).toList();
    if (pending.isEmpty) return;
    loadingAll = true;
    loadAllTotal = pending.length;
    loadAllDone = 0;
    _stopLoadAll = false;
    notifyListeners();
    for (var i = 0; i < pending.length; i++) {
      if (_stopLoadAll) break;
      if (i > 0) await Future.delayed(XtreamService.loadAllDelay);
      if (_stopLoadAll) break;
      await loadCategory(pending[i]);
      loadAllDone = i + 1;
      notifyListeners();
    }
    loadingAll = false;
    notifyListeners();
  }

  void stopLoadAll() {
    _stopLoadAll = true;
  }

  /// Re-downloads the M3U playlist in the background ("إكمال
  /// التحميل" for a partial list). The server ignores Range, so this
  /// is a fresh full download; a stall again yields a (possibly
  /// larger) partial list instead of failing.
  Future<void> resumeM3uDownload({
    void Function(LoadProgress)? onProgress,
  }) async {
    if (m3uResuming) return;
    m3uResuming = true;
    notifyListeners();
    try {
      final data = await service.fetchPlaylist(
        source,
        forceRefresh: true,
        onProgress: onProgress,
      );
      _import(data, _currentLists());
      isPartial = data.isPartial;
      isStale = false;
    } catch (_) {
      // Keep the partial list; the button stays available.
    } finally {
      m3uResuming = false;
      notifyListeners();
    }
  }

  /// Clears all in-memory state (used after the disk caches are
  /// cleared from Settings).
  void reset() {
    liveCategories = [];
    vodCategories = [];
    seriesCategories = [];
    listsLoaded = false;
    listsFailed = false;
    listsFromCache = false;
    isStale = false;
    isPartial = false;
    loadingAll = false;
    loadAllDone = 0;
    loadAllTotal = 0;
    _legacyData = null;
    notifyListeners();
  }

  CategoryLists? _currentLists() {
    if (!hasLists) return null;
    return CategoryLists(
      live: liveCategories
          .where((c) => !c.isLegacy)
          .map((c) => c.category)
          .toList(),
      vod: vodCategories
          .where((c) => !c.isLegacy)
          .map((c) => c.category)
          .toList(),
      series: seriesCategories
          .where((c) => !c.isLegacy)
          .map((c) => c.category)
          .toList(),
    );
  }

  Future<PlaylistData?> _loadLegacyData() async {
    // v1.3/v1.4 JSON cache (suffixed or legacy playlist_v3.json).
    final json = await service._loadJsonCache(source);
    if (json != null) return json;
    // M3U file caches (full or partial, with mojibake repair).
    return service.loadM3uFileCache(source);
  }

  void _applyLists(CategoryLists lists) {
    liveCategories = _mergeCategories(
      liveCategories,
      CategoryKind.live,
      lists.live,
    );
    vodCategories = _mergeCategories(
      vodCategories,
      CategoryKind.vod,
      lists.vod,
    );
    seriesCategories = _mergeCategories(
      seriesCategories,
      CategoryKind.series,
      lists.series,
    );
  }

  List<LazyCategory> _mergeCategories(
    List<LazyCategory> existing,
    CategoryKind kind,
    List<XtreamCategory> fresh,
  ) {
    final byId = {for (final c in existing) c.category.id: c};
    final out = <LazyCategory>[];
    for (final cat in fresh) {
      final old = byId[cat.id];
      if (old != null && !old.isLegacy) {
        // Keep loaded items/state; the name may have changed.
        out.add(
          LazyCategory(
            kind: kind,
            category: cat,
            state: old.state,
            channels: old.channels,
            movies: old.movies,
            series: old.series,
          ),
        );
      } else {
        out.add(LazyCategory(kind: kind, category: cat));
      }
    }
    return out;
  }

  /// Imports a full [PlaylistData] (old cache / M3U) into the
  /// library. With real [lists], items map onto real category ids
  /// (never overwriting network-loaded items); unmatched groups
  /// become legacy pseudo-categories. Without lists, everything
  /// becomes legacy pseudo-categories so the screen is never empty.
  /// Re-running is safe: legacy pseudo-categories are rebuilt from
  /// scratch and real categories are only filled when not loaded.
  void _import(PlaylistData data, CategoryLists? lists) {
    _legacyData = data;
    isStale = data.isStale;
    isPartial = data.isPartial;
    // Drop previous legacy pseudo-categories; they are rebuilt below.
    liveCategories = liveCategories.where((c) => !c.isLegacy).toList();
    vodCategories = vodCategories.where((c) => !c.isLegacy).toList();
    seriesCategories = seriesCategories.where((c) => !c.isLegacy).toList();
    if (lists == null) {
      liveCategories.addAll(
        _legacyCategories(CategoryKind.live, data.groups, data.channels),
      );
      vodCategories.addAll(
        _legacyCategories(CategoryKind.vod, data.movieGroups, data.movies),
      );
      seriesCategories.addAll(
        _legacyCategories(CategoryKind.series, data.seriesGroups, data.series),
      );
      return;
    }
    _importKind<Channel>(
      lists.live,
      liveCategories,
      CategoryKind.live,
      data.channels,
      (c) => c.group,
      (cat, items) => cat.channels = items,
    );
    _importKind<Movie>(
      lists.vod,
      vodCategories,
      CategoryKind.vod,
      data.movies,
      (m) => m.group,
      (cat, items) => cat.movies = items,
    );
    _importKind<SeriesItem>(
      lists.series,
      seriesCategories,
      CategoryKind.series,
      data.series,
      (s) => s.group,
      (cat, items) => cat.series = items,
    );
  }

  void _importKind<T>(
    List<XtreamCategory> cats,
    List<LazyCategory> targets,
    CategoryKind kind,
    List<T> items,
    String Function(T) groupOf,
    void Function(LazyCategory, List<T>) setItems,
  ) {
    final mapped = mapItemsToCategories(items, groupOf, cats);
    for (final cat in targets) {
      if (cat.state == CategoryLoadState.loaded) continue;
      final found = mapped[cat.category.id];
      if (found != null && found.isNotEmpty) {
        setItems(cat, found);
        cat.state = CategoryLoadState.loaded;
      }
    }
    for (final entry in mapped.entries) {
      if (!entry.key.startsWith('legacy:')) continue;
      final group = entry.key.substring('legacy:'.length);
      targets.add(
        LazyCategory(
          kind: kind,
          category: XtreamCategory(id: entry.key, name: group),
          isLegacy: true,
          state: CategoryLoadState.loaded,
          channels: kind == CategoryKind.live
              ? (entry.value as List<Channel>)
              : const [],
          movies: kind == CategoryKind.vod
              ? (entry.value as List<Movie>)
              : const [],
          series: kind == CategoryKind.series
              ? (entry.value as List<SeriesItem>)
              : const [],
        ),
      );
    }
  }

  List<LazyCategory> _legacyCategories<T>(
    CategoryKind kind,
    List<String> groups,
    List<T> items,
  ) {
    final out = <LazyCategory>[];
    for (final group in groups) {
      final mine = items.where((i) {
        final g = switch (i) {
          Channel(group: final g) => g,
          Movie(group: final g) => g,
          SeriesItem(group: final g) => g,
          _ => '',
        };
        return g == group;
      }).toList();
      if (mine.isEmpty) continue;
      out.add(
        LazyCategory(
          kind: kind,
          category: XtreamCategory(id: 'legacy:$group', name: group),
          isLegacy: true,
          state: CategoryLoadState.loaded,
          channels: kind == CategoryKind.live
              ? (mine as List<Channel>)
              : const [],
          movies: kind == CategoryKind.vod ? (mine as List<Movie>) : const [],
          series: kind == CategoryKind.series
              ? (mine as List<SeriesItem>)
              : const [],
        ),
      );
    }
    return out;
  }
}

/// Fetches one item-list per category id, SEQUENTIALLY (v1.4 flood
/// protection): one request at a time, [interRequestDelay] between
/// requests. A category that throws is skipped (it contributes
/// nothing); [onCategoryDone] is called exactly once per category id,
/// success or skip, so a progress bar built on it only ever moves
/// forward.
Future<List<T>> fetchPerCategory<T>({
  required List<String> ids,
  required Future<List<T>> Function(String id) fetchOne,
  required void Function() onCategoryDone,
  Duration interRequestDelay = const Duration(milliseconds: 300),
}) async {
  final results = <T>[];
  for (var i = 0; i < ids.length; i++) {
    if (i > 0 && interRequestDelay > Duration.zero) {
      await Future.delayed(interRequestDelay);
    }
    try {
      final list = await fetchOne(ids[i]);
      results.addAll(list);
    } catch (_) {
      // Skipped category: contributes nothing.
    } finally {
      onCategoryDone();
    }
  }
  return results;
}

// ---------------------------------------------------------------------------
// JSON parsing helpers (pure functions — unit-tested)
// ---------------------------------------------------------------------------

String _str(dynamic v, [String fallback = '']) =>
    v == null ? fallback : v.toString();

int _int(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString()) ?? fallback;
}

/// Parses a panel `rating` (number or string like "7.5").
/// Unparseable / missing reads as 0 = no rating (v1.8).
double _rating(dynamic v) {
  if (v is num) return v.toDouble();
  if (v == null) return 0;
  return double.tryParse(v.toString()) ?? 0;
}

/// Parses a panel `added` timestamp. Xtream sends unix seconds
/// (sometimes as a string); a millisecond value is divided down.
/// Unparseable / missing reads as 0 = unknown (v1.8).
int _addedTs(dynamic v) {
  final n = _int(v, 0);
  if (n > 1000000000000) return n ~/ 1000;
  return n;
}

/// Parses a get_*_categories response. Entries with an empty id or
/// name are dropped.
List<XtreamCategory> parseCategories(dynamic json) {
  if (json is! List) return [];
  final out = <XtreamCategory>[];
  for (final item in json) {
    if (item is! Map) continue;
    final id = _str(item['category_id']);
    final name = _str(item['category_name']).trim();
    if (id.isEmpty || name.isEmpty) continue;
    out.add(XtreamCategory(id: id, name: name));
  }
  return out;
}

/// Parses a get_live_streams response for one category. `categoryNames`
/// maps category id → category name (from the categories call).
List<Channel> parseLiveStreams(
  dynamic json,
  XtreamAccount account,
  Map<String, String> categoryNames,
) {
  if (json is! List) return [];
  final out = <Channel>[];
  for (final item in json) {
    if (item is! Map) continue;
    final id = _str(item['stream_id']);
    final name = _str(item['name']).trim();
    if (id.isEmpty || name.isEmpty) continue;
    final group = categoryNames[_str(item['category_id'])] ?? 'أخرى';
    out.add(
      Channel(
        name: name,
        group: group,
        logo: _str(item['stream_icon']),
        url: account.liveStreamUrl(id),
        // v2.0: numeric id + category id for the DB (see parseLiveStreams).
        streamId: _int(item['stream_id'], 0),
        categoryId: _str(item['category_id']),
        // v3.0.2: the panel's EPG channel id (stored verbatim in
        // live_streams.epg_channel_id by liveRow — no schema change).
        epgChannelId: _str(item['epg_channel_id']),
      ),
    );
  }
  return out;
}

/// Parses a get_vod_streams response for one category.
List<Movie> parseVodStreams(
  dynamic json,
  XtreamAccount account,
  Map<String, String> categoryNames,
) {
  if (json is! List) return [];
  final out = <Movie>[];
  for (final item in json) {
    if (item is! Map) continue;
    final id = _str(item['stream_id']);
    final name = _str(item['name']).trim();
    if (id.isEmpty || name.isEmpty) continue;
    final group = categoryNames[_str(item['category_id'])] ?? 'أفلام';
    final ext = _str(item['container_extension'], 'mp4');
    out.add(
      Movie(
        name: name,
        group: group,
        logo: _str(item['stream_icon']),
        url: account.movieStreamUrl(id, ext),
        // v1.8: IMDb rating + added date for the curated rails.
        rating: _rating(item['rating']),
        added: _addedTs(item['added']),
        // v2.0: numeric id + category id for the DB (see parseLiveStreams).
        streamId: _int(item['stream_id'], 0),
        categoryId: _str(item['category_id']),
      ),
    );
  }
  return out;
}

/// Parses a get_series response for one category. Episodes are NOT
/// fetched here — they load lazily via get_series_info when the user
/// opens the series detail screen.
List<SeriesItem> parseSeriesList(
  dynamic json,
  XtreamAccount account,
  Map<String, String> categoryNames,
) {
  if (json is! List) return [];
  final out = <SeriesItem>[];
  for (final item in json) {
    if (item is! Map) continue;
    final id = _str(item['series_id']);
    final name = _str(item['name']).trim();
    if (id.isEmpty || name.isEmpty) continue;
    final group = categoryNames[_str(item['category_id'])] ?? 'مسلسلات';
    out.add(
      SeriesItem(
        name: name,
        group: group,
        logo: _str(item['cover']),
        seriesId: id,
        episodes: const [],
        // v1.8: IMDb rating + added date for the curated rails.
        rating: _rating(item['rating']),
        added: _addedTs(item['added']),
        // v2.0: category id for the DB (see parseLiveStreams).
        categoryId: _str(item['category_id']),
      ),
    );
  }
  return out;
}

/// Parses a get_series_info response: the `episodes` map is keyed by
/// season number ("1", "2", ...) and holds episode objects with id,
/// episode_num, title and container_extension.
List<Episode> parseSeriesEpisodes(dynamic json, XtreamAccount account) {
  if (json is! Map) return [];
  final episodesJson = json['episodes'];
  if (episodesJson is! Map) return [];
  final out = <Episode>[];
  for (final entry in episodesJson.entries) {
    final season = _int(entry.key, 1);
    final list = entry.value;
    if (list is! List) continue;
    for (final item in list) {
      if (item is! Map) continue;
      final id = _str(item['id']);
      if (id.isEmpty) continue;
      final epNum = _int(item['episode_num'], 0);
      final title = _str(item['title']).trim();
      final ext = _str(item['container_extension'], 'mp4');
      out.add(
        Episode(
          name: title.isNotEmpty
              ? title
              : (epNum > 0 ? 'الحلقة $epNum' : 'الحلقة'),
          season: _int(item['season'], season),
          episode: epNum,
          logo: '',
          url: account.seriesStreamUrl(id, ext),
          // v2.0: panel episode id for the DB primary key.
          episodeId: _int(item['id'], 0),
        ),
      );
    }
  }
  out.sort((a, b) {
    final bySeason = a.season.compareTo(b.season);
    if (bySeason != 0) return bySeason;
    final byEp = a.episode.compareTo(b.episode);
    if (byEp != 0) return byEp;
    return a.name.compareTo(b.name);
  });
  return out;
}

/// Repairs text that was decoded as Latin-1 from UTF-8 bytes (the v1.0.x
/// mojibake bug): re-encode as Latin-1 to recover the original bytes,
/// then decode as UTF-8. Returns the input unchanged when it is already
/// fine (correct Arabic has code points above Latin-1, so the re-encode
/// throws and the original is kept) or cannot be repaired.
String repairMojibake(String text) {
  try {
    return utf8.decode(latin1.encode(text), allowMalformed: true);
  } catch (_) {
    return text;
  }
}

/// Parses a TRUNCATED M3U text (v1.5 partial download): drops the
/// final line when it is incomplete (no trailing newline), so the
/// last cut-off entry is not shown with a broken URL. Complete
/// entries before the cut parse normally. A text that already ends
/// with a newline parses unchanged.
PlaylistData parsePartialM3u(String text) {
  final cut = text.lastIndexOf('\n');
  if (cut < 0) {
    return const PlaylistData(
      channels: [],
      groups: [],
      movies: [],
      movieGroups: [],
      series: [],
      seriesGroups: [],
    );
  }
  return parseM3u(text.substring(0, cut + 1));
}

/// Parses an M3U playlist into live channels, movies and series.
/// Runs in an isolate (the playlist is ~38 MB).
PlaylistData parseM3u(String text) {
  final channels = <Channel>[];
  final groupOrder = <String>[];
  final seenGroups = <String>{};
  final movies = <Movie>[];
  final movieGroupOrder = <String>[];
  final seenMovieGroups = <String>{};
  final seriesGroups = <String>{};
  final seriesByKey = <String, _SeriesBuilder>{};
  final seriesOrder = <String>[];
  final lines = text.split('\n');
  final attrRe = RegExp(r'([\w-]+)="([^"]*)"');
  // "Show Name S01 E05" / "Show Name S02E03" / "Show Name - S01 E01".
  final seasonEpRe = RegExp(
    r'^(.*?)\s*[Ss](\d{1,2})\s*[-–—]?\s*[Ee](\d{1,3})\b',
  );

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (!line.startsWith('#EXTINF')) continue;
    // v3.0.4: scan forward past interstitial `#`-lines
    // (#EXTVLCOPT, #EXTGRP, ...) to find the URL line — an entry
    // with such lines used to be dropped entirely. A following
    // #EXTINF means this entry has no URL at all (drop it, as
    // before) instead of stealing the next entry's URL.
    var j = i + 1;
    String? url;
    while (j < lines.length) {
      final candidate = lines[j].trim();
      if (candidate.startsWith('#EXTINF')) break;
      if (candidate.isEmpty || candidate.startsWith('#')) {
        j++;
        continue;
      }
      url = candidate;
      break;
    }
    if (url == null) continue;
    i = j;

    var name = '';
    var logo = '';
    var group = '';
    final comma = line.indexOf(',');
    if (comma >= 0) name = line.substring(comma + 1).trim();
    for (final m in attrRe.allMatches(line)) {
      switch (m.group(1)) {
        case 'tvg-name':
          if (name.isEmpty) name = m.group(2)!;
        case 'tvg-logo':
          logo = m.group(2)!;
        case 'group-title':
          group = m.group(2)!.trim();
      }
    }
    if (name.isEmpty) name = url.split('/').last;

    // Classification (v3.0.4): Xtream-shaped URLs classify by path
    // first — exactly as before. Anything else falls back to
    // group-title keywords + file extension: a VOD extension
    // (.mp4/.mkv/...) or a VOD group-title means movie, unless the
    // name carries SxxExx (with a VOD extension) or the group says
    // series, which means series. A plain .m3u8/.ts URL with no VOD
    // signal stays a live channel.
    final isXtreamMovie = url.contains('/movie/');
    final isXtreamSeries = url.contains('/series/');
    final seasonEpMatch = seasonEpRe.firstMatch(name);
    final groupLower = group.toLowerCase();
    final isSeriesGroup =
        groupLower.contains('series') ||
        groupLower.contains('tv show') ||
        groupLower.contains('مسلسل');
    final isMovieGroup =
        groupLower.contains('movie') ||
        groupLower.contains('film') ||
        groupLower.contains('vod') ||
        groupLower.contains('أفلام') ||
        groupLower.contains('افلام');
    final hasVodExtension = RegExp(r'\.(mp4|mkv|avi|mov|webm)(\?|&|#|$)')
        .hasMatch(url.toLowerCase());
    final isSeries =
        isXtreamSeries ||
        (!isXtreamMovie &&
            (isSeriesGroup || (seasonEpMatch != null && hasVodExtension)));
    final isMovie =
        !isSeries && (isXtreamMovie || isMovieGroup || hasVodExtension);

    if (isMovie) {
      final g = group.isEmpty ? 'أفلام' : group;
      movies.add(Movie(name: name, group: g, logo: logo, url: url));
      if (seenMovieGroups.add(g)) movieGroupOrder.add(g);
      continue;
    }

    if (isSeries) {
      final g = group.isEmpty ? 'مسلسلات' : group;
      seriesGroups.add(g);
      final match = seasonEpMatch;
      late final String seriesName;
      late final int season;
      late final int episode;
      late final String episodeName;
      if (match != null) {
        seriesName = match
            .group(1)!
            .trim()
            .replaceAll(RegExp(r'[\s\-–—:|]+$'), '');
        season = int.parse(match.group(2)!);
        episode = int.parse(match.group(3)!);
        episodeName = 'الحلقة $episode';
      } else {
        seriesName = name;
        season = 1;
        episode = 0;
        episodeName = name;
      }
      final key = seriesName.toLowerCase();
      final builder = seriesByKey.putIfAbsent(key, () {
        seriesOrder.add(key);
        return _SeriesBuilder(name: seriesName, group: g, logo: logo);
      });
      if (builder.logo.isEmpty && logo.isNotEmpty) builder.logo = logo;
      builder.episodes.add(
        Episode(
          name: episodeName,
          season: season,
          episode: episode,
          logo: logo,
          url: url,
        ),
      );
      continue;
    }

    final g = group.isEmpty ? 'أخرى' : group;
    channels.add(Channel(name: name, group: g, logo: logo, url: url));
    if (seenGroups.add(g)) groupOrder.add(g);
  }

  final series = <SeriesItem>[];
  for (final key in seriesOrder) {
    final b = seriesByKey[key]!;
    b.episodes.sort((a, c) {
      final bySeason = a.season.compareTo(c.season);
      if (bySeason != 0) return bySeason;
      final byEp = a.episode.compareTo(c.episode);
      if (byEp != 0) return byEp;
      return a.name.compareTo(c.name);
    });
    series.add(
      SeriesItem(
        name: b.name,
        group: b.group,
        logo: b.logo,
        episodes: List.unmodifiable(b.episodes),
      ),
    );
  }
  series.sort((a, b) => a.name.compareTo(b.name));
  final seriesGroupList = seriesGroups.toList()..sort();

  return PlaylistData(
    channels: channels,
    groups: groupOrder,
    movies: movies,
    movieGroups: movieGroupOrder,
    series: series,
    seriesGroups: seriesGroupList,
  );
}

class _SeriesBuilder {
  final String name;
  final String group;
  String logo;
  final episodes = <Episode>[];

  _SeriesBuilder({required this.name, required this.group, required this.logo});
}
