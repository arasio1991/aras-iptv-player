import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'db.dart';
import 'models.dart';
import 'panel_detail.dart';
import 'xtream_service.dart';

/// IMDb ratings via OMDb (v3.0) — on-demand fetch + SQLite cache.
///
/// The user decided (design round 1): ratings are IMDb ONLY, via the
/// OMDb API (omdbapi.com — free key, 1,000 requests/day). ONE call
/// returns IMDb + Rotten Tomatoes + Metacritic; only the IMDb rating
/// (and the runtime) is used — Rotten Tomatoes was DROPPED by the
/// user. Panel ratings are NOT the source of truth, and any rating
/// >= 9.5 is hidden as unreliable (the real IMDb ceiling is ~9.3).
///
/// THE KEY: the user confirmed 2026-10-27 ~22:06 that the key MUST
/// be in the build. It is NEVER hardcoded in committed source.
/// Resolution order (first non-empty wins):
///   1. A key the user typed in Settings (secure storage — see
///      [OmdbKeyStore] in storage.dart). This is the runtime path.
///   2. The build-time define `--dart-define=OMDB_API_KEY=...`,
///      fed in CI from the GitHub Actions secret `OMDB_API_KEY`
///      (see WORKFLOW_v30_changes.md — the workflow edit is applied
///      by the user in the GitHub web UI).
/// When no key is configured anywhere, the client stays inert and
/// the UI falls back to the panel rating (still hidden when >= 9.5).
///
/// REQUEST DISCIPLINE (the panel flood-block lesson applies here
/// too — never bulk): fetches are on-demand only, for titles the
/// user actually sees (hero / detail / visible cards first), one at
/// a time with a 300 ms gap between network calls, de-duplicated
/// in-flight per title, and cached in SQLite forever (a rating
/// barely changes). 11,267 movies would take 11+ days at 1,000/day
/// — bulk is never attempted.

/// Build-time OMDb key (empty when the build did not pass one).
const String omdbApiKeyDefine =
    String.fromEnvironment('OMDB_API_KEY', defaultValue: '');

/// The GitHub Actions secret name that feeds the build-time define.
const String omdbSecretName = 'OMDB_API_KEY';

/// Ratings >= this are hidden as unreliable (real IMDb ceiling ~9.3;
/// a 10.0 is bad panel data, never a real score).
const double unreliableRatingAt = 9.5;

/// The rating the UI may display, or null when nothing honest can
/// be shown. OMDb wins when present; otherwise the panel rating is
/// used. A rating >= 9.5 is hidden either way; <= 0 means "no
/// rating" and is hidden too.
double? displayRating({double panelRating = 0, double? omdbRating}) {
  final value = omdbRating ?? panelRating;
  if (value <= 0) return null;
  if (value >= unreliableRatingAt) return null;
  return value;
}

/// Strips the year from a panel title for the OMDb `t=` parameter:
/// "(2023)" anywhere, or a bare trailing year ("Movie 2023").
/// OMDb gets the clean name + the year as a separate `y=` param.
String cleanTitleForOmdb(String name) {
  var clean = name.replaceAll(RegExp(r'\(\s*(?:19|20)\d{2}\s*\)'), '');
  clean = clean.replaceAll(RegExp(r'\b(?:19|20)\d{2}\s*$'), '');
  return clean.trim();
}

/// Parses OMDb's `Runtime` ("169 min") into a [Duration]; null when
/// the value is missing or unparseable ("N/A").
Duration? parseOmdbRuntime(String? runtime) {
  if (runtime == null) return null;
  final m = RegExp(r'(\d+)').firstMatch(runtime);
  if (m == null) return null;
  final minutes = int.tryParse(m.group(1)!);
  if (minutes == null || minutes <= 0) return null;
  return Duration(minutes: minutes);
}

/// What one OMDb call returns for a title (only the fields we use).
/// Plot/director/actors/genre feed the detail screens; they are
/// fetched on demand when a detail screen opens and cached in
/// memory for the session AND persisted in SQLite (v3.0.1 — the
/// ratings table holds the full payload, see [AppDatabase]).
class OmdbTitle {
  final double? imdbRating;
  final Duration? runtime;
  final String? plot;
  final String? director;
  final String? actors;
  final String? genre;

  const OmdbTitle({
    this.imdbRating,
    this.runtime,
    this.plot,
    this.director,
    this.actors,
    this.genre,
  });

  factory OmdbTitle.fromJson(Map<String, dynamic> json) {
    double? rating;
    final raw = json['imdbRating'];
    if (raw is num) {
      rating = raw.toDouble();
    } else if (raw is String) {
      rating = double.tryParse(raw);
    }
    String? text(dynamic v) {
      final s = v?.toString().trim() ?? '';
      return (s.isEmpty || s == 'N/A') ? null : s;
    }

    return OmdbTitle(
      imdbRating: rating,
      runtime: parseOmdbRuntime(json['Runtime']?.toString()),
      plot: text(json['Plot']),
      director: text(json['Director']),
      actors: text(json['Actors']),
      genre: text(json['Genre']),
    );
  }
}

/// Why an OMDb fetch ended the way it did (v3.0.1). [fetch]
/// collapses all of these to null; the priority detail lane needs
/// the distinction to decide whether a retry is worth it.
enum OmdbFetchOutcome {
  /// A usable payload came back.
  ok,

  /// OMDb answered `"Response":"False"` — the title is definitively
  /// not found. Retrying cannot help.
  notFound,

  /// No key configured (or an empty title). No network was touched.
  noKey,

  /// Network error, timeout, non-200, or an unparseable body —
  /// possibly transient, worth exactly one retry.
  transient,
}

/// One OMDb fetch, with its outcome attached.
class OmdbFetchResult {
  final OmdbTitle? title;
  final OmdbFetchOutcome outcome;

  const OmdbFetchResult(this.title, this.outcome);
}

/// Minimal OMDb client: one title per call, no retries, short
/// timeout. A null key means "no key configured" — [fetch] returns
/// null immediately and never touches the network.
class OmdbClient {
  final String? apiKey;
  final http.Client _client;

  OmdbClient({this.apiKey, http.Client? client})
      : _client = client ?? http.Client();

  bool get hasKey => apiKey != null && apiKey!.isNotEmpty;

  /// Same client with a different key (the service resolves the
  /// effective key per call but must keep the injected http client
  /// — tests inject a mock; production keeps the real one).
  OmdbClient copyWith({String? apiKey}) =>
      OmdbClient(apiKey: apiKey ?? this.apiKey, client: _client);

  /// Fetches one title by clean name (+ year when known). Returns
  /// null on any failure (no key, network error, non-200, OMDb
  /// "Response":"False", unparseable body) — the caller falls back
  /// to the panel rating. Never throws for a bad response.
  Future<OmdbTitle?> fetch({
    required String title,
    int? year,
  }) async {
    final result = await fetchRaw(title: title, year: year);
    return result.title;
  }

  /// Like [fetch], but the outcome is reported so the caller can
  /// tell a transient failure (worth one retry) from a definitive
  /// "not found" or a missing key. Never throws for a bad response.
  Future<OmdbFetchResult> fetchRaw({
    required String title,
    int? year,
  }) async {
    final key = apiKey;
    if (key == null || key.isEmpty) {
      return const OmdbFetchResult(null, OmdbFetchOutcome.noKey);
    }
    final clean = cleanTitleForOmdb(title);
    if (clean.isEmpty) {
      return const OmdbFetchResult(null, OmdbFetchOutcome.noKey);
    }
    // The year comes from the title itself when the caller did not
    // pass one (panel titles carry "(YYYY)").
    final y = year ?? releaseYearFromTitle(title);
    final params = <String, String>{
      't': clean,
      'apikey': key,
    };
    if (y > 0) params['y'] = y.toString();
    final uri = Uri.https('www.omdbapi.com', '/', params);
    http.Response res;
    try {
      res = await _client.get(uri).timeout(
            const Duration(seconds: 15),
          );
    } catch (_) {
      return const OmdbFetchResult(null, OmdbFetchOutcome.transient);
    }
    if (res.statusCode != 200) {
      return const OmdbFetchResult(null, OmdbFetchOutcome.transient);
    }
    try {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        return const OmdbFetchResult(null, OmdbFetchOutcome.transient);
      }
      if (decoded['Response']?.toString() != 'True') {
        return const OmdbFetchResult(null, OmdbFetchOutcome.notFound);
      }
      return OmdbFetchResult(
        OmdbTitle.fromJson(decoded),
        OmdbFetchOutcome.ok,
      );
    } catch (_) {
      return const OmdbFetchResult(null, OmdbFetchOutcome.transient);
    }
  }
}

/// Rating + runtime service: SQLite cache first, on-demand OMDb
/// fetch second, panel fallback last. One fetch at a time, 300 ms
/// between network calls, in-flight requests de-duplicated per
/// title key.
class RatingsService {
  /// SQLite cache (Xtream path). Null on the M3U path, which has no
  /// catalog DB — the service then works with the session cache
  /// only and never touches SQLite.
  final AppDatabase? db;
  final OmdbClient client;

  /// Reads the runtime-entered key (Settings); may be null.
  final Future<String?> Function() readStoredKey;

  /// Panel detail source (v3.0.3, Xtream path only). Both null on
  /// the M3U path — panel details are then unavailable and
  /// [detailsFor] behaves exactly as in v3.0.2 (OMDb only).
  final XtreamService? panelService;
  final XtreamAccount? panelAccount;

  RatingsService({
    required this.db,
    required this.client,
    required this.readStoredKey,
    this.panelService,
    this.panelAccount,
  });

  final _inFlight = <String, Future<OmdbTitle?>>{};
  Future<void> _tail = Future.value();
  DateTime _lastCall = DateTime.fromMillisecondsSinceEpoch(0);

  /// Session cache for full detail payloads (plot/director/actors/
  /// genre) — the SQLite cache now holds the full payload too
  /// (v3.0.1), so this only saves a DB read within one session.
  final _detailsCache = <String, OmdbTitle>{};

  /// Session cache for panel details (v3.0.3), keyed
  /// `'$kind|$itemId'`. A fetched detail is stored here AND in
  /// SQLite; a miss in both means one network fetch at most.
  final Map<String, PanelDetail?> _panelCache = {};

  /// Panel detail for one item (v3.0.3): session cache first, then
  /// the SQLite `panel_details` cache, then ONE network fetch via
  /// [panelService]/[panelAccount] (movie: get_vod_info with the
  /// numeric item id; series: get_series_info, requires
  /// [seriesItem]). The fetched detail is saved to SQLite and the
  /// session cache. Null when no panel source is configured, the
  /// id is unusable, or the fetch fails. Never throws. The panel
  /// call does NOT go through the OMDb serial queue.
  Future<PanelDetail?> panelDetailsFor({
    required String kind,
    required String itemId,
    SeriesItem? seriesItem,
  }) async {
    try {
      final cacheKey = '$kind|$itemId';
      final session = _panelCache[cacheKey];
      if (session != null) return session;
      final stored = await db?.cachedPanelDetail(kind, itemId);
      if (stored != null) {
        _panelCache[cacheKey] = stored;
        return stored;
      }
      final service = panelService;
      final account = panelAccount;
      if (service == null || account == null) return null;
      PanelDetail? fetched;
      if (kind == 'movie') {
        final streamId = int.tryParse(itemId);
        if (streamId == null) return null;
        fetched = await service.fetchVodDetail(account, streamId);
      } else if (kind == 'series') {
        if (seriesItem == null) return null;
        fetched = await service.fetchSeriesDetail(account, seriesItem);
      } else {
        return null;
      }
      if (fetched == null) return null;
      _panelCache[cacheKey] = fetched;
      await db?.savePanelDetail(kind, itemId, fetched);
      return fetched;
    } catch (_) {
      return null;
    }
  }

  /// The panel's genre string for one item, or null when the panel
  /// has none / the detail is unavailable.
  Future<String?> panelGenreFor({
    required String kind,
    required String itemId,
    SeriesItem? seriesItem,
  }) async =>
      (await panelDetailsFor(
        kind: kind,
        itemId: itemId,
        seriesItem: seriesItem,
      ))
          ?.genre;

  /// Full detail payload for a title (plot, director, actors, genre,
  /// rating, runtime) for the detail screens. v3.0.3: the PANEL
  /// detail is fetched first when [kind] + [itemId] are given
  /// (get_vod_info / get_series_info, one request, cached in
  /// SQLite); OMDb is fetched ONLY when the panel is missing or
  /// incomplete (blank plot/director/cast/genre, rating null or
  /// <= 0, runtime null) and the two payloads are merged with
  /// [mergePanelOmdb] (panel wins field by field). When called
  /// WITHOUT kind/itemId (M3U path) the behavior is identical to
  /// v3.0.2 (OMDb only). Null when neither source yields anything —
  /// the detail screen then shows the panel data only plus an
  /// explicit "no extra info" line.
  Future<OmdbTitle?> detailsFor({
    required String title,
    String? kind,
    String? itemId,
    SeriesItem? seriesItem,
  }) async {
    final year = releaseYearFromTitle(title);
    final baseKey = _cacheKey(title, year);
    final key = (kind != null && itemId != null)
        ? '$title|$kind|$itemId'
        : baseKey;
    final cached = _detailsCache[key];
    if (cached != null) return cached;
    PanelDetail? panel;
    if (kind != null && itemId != null) {
      panel = await panelDetailsFor(
        kind: kind,
        itemId: itemId,
        seriesItem: seriesItem,
      );
    }
    // v3.0.3: a missing runtime only counts for MOVIES — series
    // info never carries one (a series has per-episode runtimes),
    // so requiring it would send every series detail to OMDb and
    // put the serial queue back in front of panel detail.
    final needsOmdb = panel == null ||
        _isBlank(panel.plot) ||
        _isBlank(panel.director) ||
        _isBlank(panel.cast) ||
        _isBlank(panel.genre) ||
        panel.rating == null ||
        panel.rating! <= 0 ||
        (kind == 'movie' && panel.runtime == null);
    final OmdbTitle? omdb =
        needsOmdb ? await _detailsOmdb(title: title) : null;
    final merged = mergePanelOmdb(panel, omdb);
    if (merged != null) _detailsCache[key] = merged;
    return merged;
  }

  /// The v3.0.2 OMDb body of [detailsFor], extracted unchanged:
  /// session cache, then the SQLite cache (persisted across kills
  /// since v3.0.1), then ONE priority-lane OMDb fetch (which stores
  /// the full payload in SQLite). Null when no key is configured
  /// or the fetch fails.
  Future<OmdbTitle?> _detailsOmdb({required String title}) async {
    final year = releaseYearFromTitle(title);
    final key = _cacheKey(title, year);
    final cached = _detailsCache[key];
    if (cached != null) return cached;
    final stored = await db?.cachedDetails(key);
    if (stored != null) {
      _detailsCache[key] = stored;
      return stored;
    }
    final apiKey = await effectiveKey();
    if (apiKey == null) return null;
    final fetched = await _fetchPriority(key, () => client
        .copyWith(apiKey: apiKey)
        .fetchRaw(title: title, year: year > 0 ? year : null));
    if (fetched == null) return null;
    _detailsCache[key] = fetched;
    await db?.saveCachedDetails(key, fetched);
    return fetched;
  }

  /// Effective key: stored (Settings) key first, build-time define
  /// second. Empty when neither is configured.
  Future<String?> effectiveKey() async {
    final stored = await readStoredKey();
    if (stored != null && stored.trim().isNotEmpty) {
      return stored.trim();
    }
    if (omdbApiKeyDefine.isNotEmpty) return omdbApiKeyDefine;
    return null;
  }

  Future<bool> get hasKey async => (await effectiveKey()) != null;

  String _cacheKey(String title, int year) =>
      '${cleanTitleForOmdb(title).toLowerCase()}|${year > 0 ? year : ''}';

  /// The IMDb rating to DISPLAY for one title, or null when nothing
  /// honest can be shown. Cache first; on a miss and with a key,
  /// one OMDb fetch (stored in the cache); without a key, the panel
  /// rating. Ratings >= 9.5 are hidden in all cases.
  Future<double?> ratingFor({
    required String title,
    required double panelRating,
  }) async {
    final year = releaseYearFromTitle(title);
    final key = _cacheKey(title, year);
    final cached = await db?.cachedRating(key);
    if (cached != null && cached > 0) {
      return displayRating(panelRating: panelRating, omdbRating: cached);
    }
    final apiKey = await effectiveKey();
    if (apiKey == null) {
      return displayRating(panelRating: panelRating);
    }
    final fetched = await _fetchDeduped(key, () => client
        .copyWith(apiKey: apiKey)
        .fetch(title: title, year: year > 0 ? year : null));
    final fetchedRating = fetched?.imdbRating;
    if (fetchedRating != null) {
      // One fetch stores rating AND runtime together, so a later
      // runtimeFor() for the same title is cache-only (no second
      // network call for the same title).
      await db?.saveCachedRating(
        key,
        fetchedRating,
        runtimeMs: fetched?.runtime?.inMilliseconds,
      );
      return displayRating(
        panelRating: panelRating,
        omdbRating: fetchedRating,
      );
    }
    return displayRating(panelRating: panelRating);
  }

  /// The runtime (for the HH:MM duration) for one title, or null.
  /// Cache first (the cache row holds rating + runtime together);
  /// on a miss and with a key, one OMDb fetch.
  Future<Duration?> runtimeFor({required String title}) async {
    final year = releaseYearFromTitle(title);
    final key = _cacheKey(title, year);
    final cached = await db?.cachedRuntime(key);
    if (cached != null) return cached;
    final apiKey = await effectiveKey();
    if (apiKey == null) return null;
    final fetched = await _fetchDeduped(key, () => client
        .copyWith(apiKey: apiKey)
        .fetch(title: title, year: year > 0 ? year : null));
    if (fetched == null) return null;
    if (fetched.imdbRating != null) {
      await db?.saveCachedRating(key, fetched.imdbRating!,
          runtimeMs: fetched.runtime?.inMilliseconds);
    } else if (fetched.runtime != null) {
      await db?.saveCachedRuntime(key, fetched.runtime!);
    }
    return fetched.runtime;
  }

  /// Serializes network calls (one at a time, >= 300 ms apart) and
  /// de-duplicates concurrent fetches for the same title key.
  Future<OmdbTitle?> _fetchDeduped(
    String key,
    Future<OmdbTitle?> Function() fetch,
  ) {
    final existing = _inFlight[key];
    if (existing != null) return existing;
    final future = _tail.then((_) async {
      final gap = DateTime.now().difference(_lastCall);
      if (gap < const Duration(milliseconds: 300)) {
        await Future.delayed(
          const Duration(milliseconds: 300) - gap,
        );
      }
      _lastCall = DateTime.now();
      return fetch();
    });
    _inFlight[key] = future;
    future.whenComplete(() => _inFlight.remove(key));
    _tail = future.then((_) {});
    return future;
  }

  /// Priority lane for detail fetches (v3.0.1, PCAP4): a detail
  /// screen opens while the hero/rails are still filling the serial
  /// queue with card-rating fetches — waiting behind dozens of them
  /// (~30–60 s) is what made the first detail open look empty.
  /// The detail fetch fires IMMEDIATELY, skipping the [_tail]
  /// chain entirely, but it is still de-duplicated per title via
  /// the shared [_inFlight] map and still updates [_lastCall], so
  /// the serial lane keeps its 300 ms gap after it.
  ///
  /// TRADEOFF: this lane deliberately breaks the "one at a time"
  /// discipline for one request. The cost is bounded — one detail
  /// fetch per detail screen open, one request per title (deduped),
  /// still inside the 1,000/day OMDb budget — and it never runs
  /// concurrently with itself for the same title. Card-rating
  /// fetches ([ratingFor]/[runtimeFor]) stay on the serial lane.
  ///
  /// RETRY: exactly ONE retry, and only on a transient failure
  /// (network error / timeout / non-200 / unparseable body). A
  /// definitive OMDb `"Response":"False"` is never retried, and a
  /// missing key never reaches this lane at all.
  Future<OmdbTitle?> _fetchPriority(
    String key,
    Future<OmdbFetchResult> Function() fetchRaw,
  ) {
    final existing = _inFlight[key];
    if (existing != null) return existing;
    final future = _runPriorityFetch(fetchRaw);
    _inFlight[key] = future;
    future.whenComplete(() => _inFlight.remove(key));
    return future;
  }

  Future<OmdbTitle?> _runPriorityFetch(
    Future<OmdbFetchResult> Function() fetchRaw,
  ) async {
    _lastCall = DateTime.now();
    var result = await fetchRaw();
    if (result.outcome == OmdbFetchOutcome.transient) {
      _lastCall = DateTime.now();
      result = await fetchRaw();
    }
    return result.title;
  }
}

/// Merges a panel detail payload with an OMDb payload into one
/// [OmdbTitle] (v3.0.3). Top-level here — NOT in panel_detail.dart
/// — to avoid an import cycle (panel_detail.dart must not import
/// ratings.dart). Null when both inputs are null. Field by field,
/// the panel wins when it carries a real value, else OMDb's:
/// rating = panel.rating when > 0, else omdb's; plot / director /
/// actors / genre = panel's when non-empty, else omdb's; runtime =
/// panel's, else omdb's.
OmdbTitle? mergePanelOmdb(PanelDetail? panel, OmdbTitle? omdb) {
  if (panel == null && omdb == null) return null;
  return OmdbTitle(
    imdbRating: (panel?.rating != null && panel!.rating! > 0)
        ? panel.rating
        : omdb?.imdbRating,
    runtime: panel?.runtime ?? omdb?.runtime,
    plot: _nonBlank(panel?.plot) ?? omdb?.plot,
    director: _nonBlank(panel?.director) ?? omdb?.director,
    actors: _nonBlank(panel?.cast) ?? omdb?.actors,
    genre: _nonBlank(panel?.genre) ?? omdb?.genre,
  );
}

bool _isBlank(String? s) => s == null || s.trim().isEmpty;

String? _nonBlank(String? s) => _isBlank(s) ? null : s!.trim();
