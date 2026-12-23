import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'curated.dart';
import 'db.dart';
import 'filters.dart';
import 'models.dart';
import 'sync_engine.dart';
import 'xtream_service.dart';

/// v2.0 — the DB-backed library the home screen uses for Xtream
/// accounts (XCIPTV system).
///
/// This is the [ChangeNotifier] the UI listens to. It mirrors the
/// parts of [LazyLibrary]'s surface the UI needs, but every value
/// comes from the local SQLite database — never from the network,
/// never from a giant in-memory parse:
///
/// - [initialize] opens the DB, loads the categories + counts +
///   rails from disk (fast — one small query each), then starts the
///   sync in the BACKGROUND when any list is incomplete. The UI
///   paints categories the moment they land; the big lists fill in
///   behind them. First run with an empty DB shows a syncing state,
///   never a blocking spinner.
/// - [refreshLists] is the ONLY manual way data is re-fetched
///   (from Settings / the app-bar button). In addition, a complete
///   DB auto-refreshes ONCE A DAY (v3.0.1): when the last sync is
///   >= 24 h old, a background refresh runs; the rest of the day
///   every open is instant from cache, even after killing the app.
///   There is still no re-fetch on home return and no expiry of
///   the cached data itself.
/// - Category items, search and rails are async DB queries.
/// - Episodes load on demand (DB first, else one get_series_info).
///
/// M3U accounts do NOT use this class — they keep the legacy
/// [LazyLibrary] path (see home_screen.dart).
class DbLibrary extends ChangeNotifier {
  final XtreamAccount account;
  final XtreamService service;

  /// Injectable HTTP client for the sync engine (tests pass a
  /// MockClient so the request count can be asserted; production
  /// passes nothing and the engine uses a real client).
  final http.Client? httpClient;

  late AppDatabase db;
  late SyncEngine engine;

  DbLibrary({required this.account, required this.service, this.httpClient});

  List<XtreamCategory> liveCategories = [];
  List<XtreamCategory> vodCategories = [];
  List<XtreamCategory> seriesCategories = [];

  /// Categories have been read from the DB (even if empty).
  bool listsLoaded = false;

  /// The last sync failed AND there are no categories at all to
  /// show (first run with no network). Partial failures with data
  /// on disk surface via [syncFailedLists] instead.
  bool listsFailed = false;

  /// A sync burst is running in the background right now.
  bool syncing = false;

  /// Lists completed (including ones already complete before this
  /// run) out of [syncTotal] (always 6).
  int syncDone = 0;
  int get syncTotal => SyncLists.all.length;

  /// List keys that failed in the last sync run.
  List<String> syncFailedLists = [];

  /// True when the last sync run hit an [InvalidCredentials]
  /// failure (a 401 whose body parses as `user_info.auth == 0`).
  /// The home screen uses this to offer re-login instead of a
  /// pointless retry. A busy-server failure never sets this.
  bool authFailed = false;

  /// True when the last sync run fetched lists fine but could not
  /// save them (v2.0.2: PCAP3). The home screen uses this to say
  /// the save failed instead of blaming the server.
  bool saveFailed = false;

  /// Curated home rails from the DB (recomputed when vod/series
  /// data lands). Empty until the first recompute.
  List<CuratedRail> rails = [];
  CuratedEntry? hero;

  int totalChannels = 0;
  int totalMovies = 0;
  int totalSeries = 0;

  bool get hasAnyData =>
      totalChannels > 0 || totalMovies > 0 || totalSeries > 0;

  bool get hasLists =>
      liveCategories.isNotEmpty ||
      vodCategories.isNotEmpty ||
      seriesCategories.isNotEmpty;

  bool _disposed = false;

  List<XtreamCategory> categoriesOf(CategoryKind kind) => switch (kind) {
        CategoryKind.live => liveCategories,
        CategoryKind.vod => vodCategories,
        CategoryKind.series => seriesCategories,
      };

  int get totalCategories =>
      liveCategories.length +
      vodCategories.length +
      seriesCategories.length;

  /// Startup: DB first (instant), sync in the background when
  /// needed. Never throws for an empty DB — an empty DB just means
  /// "nothing synced yet".
  ///
  /// v3.0.1 — rails are loaded from the DB on startup too
  /// ([_reloadFromDb] with `railsToo: true`): before this fix the
  /// home showed only the hero on a cold start because [rails] was
  /// filled only inside a sync run. And the daily auto-refresh:
  /// a complete DB whose last sync is >= 24 h old (or missing its
  /// marker) gets a background refresh; a recent sync means no
  /// network at all — the UI paints from cache instantly.
  Future<void> initialize() async {
    db = await AppDatabase.open(account);
    engine = SyncEngine(account: account, db: db, client: httpClient);
    await _reloadFromDb(railsToo: true);
    listsLoaded = true;
    _notify();
    final complete = await db.completeLists();
    syncDone = complete.length;
    if (complete.length < SyncLists.all.length) {
      _runSync(force: false);
    } else if (await _dailyRefreshDue()) {
      // Daily auto-refresh (v3.0.1, user's decision 2026-10-28 —
      // supersedes the v1.8 "never auto-update" rule). force:true
      // is REQUIRED: engine.sync(force:false) skips every list
      // already marked complete, so a non-forced run would fetch
      // nothing. The UI already painted from cache; rails refresh
      // when the new data lands via onProgress.
      _runSync(force: true);
    } else {
      // Fully synced and fresh: kick off the EPG check in the
      // background (at most once per 12 h, never blocking).
      unawaited(engine.syncEpg());
    }
  }

  /// True when the catalog's last sync is missing or >= 24 h old.
  /// The 24 h window is measured from the latest `complete:`
  /// marker in sync_state (see [AppDatabase.lastSyncMs]).
  Future<bool> _dailyRefreshDue() async {
    final last = await db.lastSyncMs();
    if (last == null) return true;
    return DateTime.now().millisecondsSinceEpoch - last >=
        const Duration(hours: 24).inMilliseconds;
  }

  /// Manual refresh only (Settings / app-bar button): re-runs the
  /// full 6-request burst, then the EPG check.
  Future<void> refreshLists() async {
    if (syncing) return;
    syncFailedLists = [];
    _notify();
    await _runSync(force: true);
  }

  Future<void> _runSync({required bool force}) async {
    // v2.0.1 — a burst is already running: never fire a second one
    // on top of it (two bursts = 12 concurrent requests = the
    // flood-protection trip that killed the v2.0 first run).
    // _runSync owns the flag now (refreshLists used to set it).
    if (syncing) return;
    syncing = true;
    _notify();
    try {
      final report = await engine.sync(
        force: force,
        onProgress: (_) {
          // A list landed: refresh what the UI shows from the DB.
          unawaited(_reloadFromDb(railsToo: true));
        },
      );
      syncDone = report.doneLists;
      syncFailedLists = report.failed;
      authFailed = report.authFailed;
      saveFailed = report.insertFailed;
      listsFailed = report.failed.isNotEmpty && !hasLists;
      await _reloadFromDb(railsToo: true);
      if (report.failed.isEmpty) {
        unawaited(engine.syncEpg());
      }
    } finally {
      syncing = false;
      _notify();
    }
  }

  /// Re-reads categories + counts (+ rails when asked) from the DB.
  Future<void> _reloadFromDb({bool railsToo = false}) async {
    liveCategories = await db.categories('live');
    vodCategories = await db.categories('vod');
    seriesCategories = await db.categories('series');
    totalChannels = await db.itemCount('live_streams');
    totalMovies = await db.itemCount('vods');
    totalSeries = await db.itemCount('series');
    if (railsToo && (totalMovies > 0 || totalSeries > 0)) {
      rails = await db.allRails();
      hero = await db.hero();
    }
    _notify();
  }

  // --- Per-category items (async DB queries) -------------------------

  /// Distinct release years across the whole catalog (v3.0.4 —
  /// the year filter dropdown lists years beyond the top-500).
  Future<List<int>> distinctYears() => db.distinctYears();

  Future<List<Channel>> liveInCategory(String categoryId) =>
      db.liveInCategory(categoryId);

  Future<List<Movie>> vodsInCategory(String categoryId) =>
      db.vodsInCategory(categoryId);

  Future<List<SeriesItem>> seriesInCategory(String categoryId) =>
      db.seriesInCategory(categoryId);

  /// v3.0 — grid sources (top-rated first, capped).
  Future<List<Movie>> allVods({int limit = 500}) =>
      db.allVods(limit: limit);
  Future<List<SeriesItem>> allSeries({int limit = 500}) =>
      db.allSeries(limit: limit);

  /// v3.0.6 (B2/B3) — full-DB grid filter: text + rating + year in
  /// SQL over the whole table (no 500-cap — the old in-memory
  /// filter over [allVods]/[allSeries] hid titles outside the
  /// top-500 window), genre matched in Dart via
  /// [genreChipMatches] (panel genre primary, category-name
  /// fallback — same logic as [tabFilterMatches]). The rating is
  /// the PANEL rating, unchanged. Returns matches in the same
  /// rating/recency order as [allVods]/[allSeries].
  Future<List<Movie>> filterVods(TabFilter f) async {
    final rows = await db.queryVods(
      query: f.query,
      minRating: ratingFilterMin(f.rating),
      year: f.year,
    );
    if (f.genre == 'All') return rows;
    return rows
        .where(
          (m) => genreChipMatches(
            f.genre,
            panelGenre: m.genre,
            group: m.group,
          ),
        )
        .toList();
  }

  /// v3.0.6 (B2/B3) — series counterpart of [filterVods].
  Future<List<SeriesItem>> filterSeries(TabFilter f) async {
    final rows = await db.querySeries(
      query: f.query,
      minRating: ratingFilterMin(f.rating),
      year: f.year,
    );
    if (f.genre == 'All') return rows;
    return rows
        .where(
          (s) => genreChipMatches(
            f.genre,
            panelGenre: s.genre,
            group: s.group,
          ),
        )
        .toList();
  }

  /// v3.0.3 — random "ملل" candidates (pre-randomized by SQLite).
  /// v3.0.4 (B8): 40 candidates — 8 was too few for rare genres.
  Future<List<Movie>> randomVods({int limit = 40}) =>
      db.randomVods(limit: limit);
  Future<List<SeriesItem>> randomSeries({int limit = 40}) =>
      db.randomSeries(limit: limit);

  // --- Search (async DB LIKE queries) ---------------------------------
  // v3.0.7 — nullable [limit] passed through: default 100 keeps
  // existing callers unchanged; the Search tab passes null = no cap.

  Future<List<Channel>> searchLive(String query) =>
      db.searchLive(query);

  Future<List<Movie>> searchMovies(String query, {int? limit = 100}) =>
      db.searchVods(query, limit: limit);

  Future<List<SeriesItem>> searchSeries(String query, {int? limit = 100}) =>
      db.searchSeries(query, limit: limit);

  Future<List<XtreamCategory>> searchCategories(
    CategoryKind kind,
    String query,
  ) {
    final k = switch (kind) {
      CategoryKind.live => 'live',
      CategoryKind.vod => 'vod',
      CategoryKind.series => 'series',
    };
    return db.searchCategories(k, query);
  }

  /// Episodes for one series (DB first, else one network request).
  Future<SeriesItem> episodesFor(SeriesItem series) =>
      engine.episodesFor(series, service);

  /// Resolves the EPG channel id for [channel] (v3.0.2 item 4):
  /// the stored panel id when the row has one, else the NAME
  /// fallback against the local EPG channels (see
  /// [AppDatabase.resolveEpgChannelIdFor]). Never throws: a failed
  /// lookup reads as "no EPG" ('') and playback is never blocked
  /// by it. [DbCategoryScreen] uses this so a channel tap there
  /// hands the full player the same resolved id the Channels tab
  /// hands over (the tab's panel path uses the same logic).
  Future<String> resolvePanelEpgId(Channel channel) async {
    try {
      return await db.resolveEpgChannelIdFor(channel) ?? '';
    } catch (_) {
      return channel.epgChannelId;
    }
  }

  /// Deletes the DB file and resets to a fresh state (Settings →
  /// clear cache). The next open re-syncs from scratch.
  Future<void> clearCache() async {
    await db.close();
    await AppDatabase.deleteFile(account);
    db = await AppDatabase.open(account);
    engine = SyncEngine(account: account, db: db);
    liveCategories = [];
    vodCategories = [];
    seriesCategories = [];
    listsLoaded = false;
    listsFailed = false;
    syncing = false;
    syncDone = 0;
    syncFailedLists = [];
    authFailed = false;
    saveFailed = false;
    rails = [];
    hero = null;
    totalChannels = 0;
    totalMovies = 0;
    totalSeries = 0;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(db.close());
    super.dispose();
  }
}
