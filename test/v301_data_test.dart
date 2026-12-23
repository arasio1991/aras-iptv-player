import 'dart:convert';
import 'dart:io';

import 'package:aras_iptv/db.dart';
import 'package:aras_iptv/db_library.dart';
import 'package:aras_iptv/favorites.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/ratings.dart';
import 'package:aras_iptv/screens/movie_detail_screen.dart';
import 'package:aras_iptv/sync_engine.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v3.0.1 data-layer tests — fixes 1, 3, 4, 6. All local fixtures +
/// a real SQLite database (FFI), NO live-network calls:
/// - Fix 1: initialize() with a complete DB loads rails + hero
///   with ZERO sync/network calls.
/// - Fix 3a: full OMDb details persist in SQLite (round trip,
///   v2 -> v3 migration preserves old rows, rating/runtime-only
///   saves never wipe stored details and vice versa).
/// - Fix 3b/3c: the detail fetch jumps the serial queue; it
///   retries exactly once on transient failure, never on OMDb
///   "Response":"False", never with no key.
/// - Fix 4: two concurrent syncEpg() calls download the xmltv
///   document exactly once.
/// - Fix 6: the 24 h daily-refresh decision (25 h old -> sync,
///   1 h old -> no sync, incomplete DB -> sync).
/// - Fix 3d: the movie detail screen shows an explicit empty-state
///   line when no details exist, and hides it when they do.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  // DbLibrary.initialize() opens the DB through the default
  // factory (AppDatabase.open) — point it at FFI in tests, as the
  // sqflite docs prescribe for test isolates.
  databaseFactory = databaseFactoryFfi;

  const account = XtreamAccount(
    server: 'http://test:8080',
    username: 'demo',
    password: 'demo',
  );

  const liveCategoriesJson = '''
[{"category_id":"10","category_name":"قنوات عربية"}]''';
  const vodCategoriesJson = '''
[{"category_id":"20","category_name":"أفلام أكشن"}]''';
  const seriesCategoriesJson = '''
[{"category_id":"30","category_name":"مسلسلات دراما"}]''';
  const liveStreamsJson = '''
[
  {"stream_id":101,"name":"MBC 1 HD","stream_icon":"http://x/logo1.png","category_id":"10"},
  {"stream_id":102,"name":"MBC 2","stream_icon":"http://x/logo2.png","category_id":"10"}
]''';
  const vodStreamsJson = '''
[
  {"stream_id":201,"name":"Inception (2010)","cover":"https://tmdb.imgpictur.link/images/aaa.jpg","rating":"8.8","added":"1700000000","category_id":"20","container_extension":"mkv"},
  {"stream_id":202,"name":"Old Film (1999)","cover":"https://tmdb.imgpictur.link/images/bbb.jpg","rating":7.5,"added":"1600000000","category_id":"20","container_extension":"mp4"}
]''';
  const seriesJson = '''
[
  {"series_id":301,"name":"Breaking Bad (2008)","cover":"https://tmdb.imgpictur.link/images/ccc.jpg","rating":"9.5","added":"1500000000","category_id":"30"}
]''';
  const xmltvFixture = '''
<tv>
  <channel id="c1"><display-name>Channel One</display-name></channel>
  <programme start="20261027003000 +0300" stop="20261027010000 +0300" channel="c1">
    <title>News</title><desc>Daily news</desc>
  </programme>
</tv>''';

  const omdbDuneJson = '''
{"Title":"Dune","Year":"2021","Runtime":"155 min","imdbRating":"8.0",
"Plot":"Paul Atreides leads...","Director":"Denis Villeneuve",
"Actors":"Timothee Chalamet, Zendaya","Genre":"Action, Adventure, Sci-Fi",
"Response":"True"}''';

  /// Mock panel: routes by the `action` query param (xmltv.php by
  /// path), records every request. Bodies are UTF-8 bytes, as the
  /// real panel sends them.
  MockClient mockPanel({
    required List<http.Request> seen,
    Duration xmltvDelay = Duration.zero,
  }) {
    return MockClient((http.Request req) async {
      seen.add(req);
      final action = req.url.queryParameters['action'] ?? '';
      if (action == 'xmltv.php' || req.url.path.endsWith('xmltv.php')) {
        if (xmltvDelay > Duration.zero) {
          await Future.delayed(xmltvDelay);
        }
        return http.Response.bytes(utf8.encode(xmltvFixture), 200);
      }
      final body = switch (action) {
        'get_live_categories' => liveCategoriesJson,
        'get_vod_categories' => vodCategoriesJson,
        'get_series_categories' => seriesCategoriesJson,
        'get_live_streams' => liveStreamsJson,
        'get_vod_streams' => vodStreamsJson,
        'get_series' => seriesJson,
        _ => '[]',
      };
      return http.Response.bytes(utf8.encode(body), 200);
    });
  }

  /// The 6 catalog actions of one sync burst.
  Set<String?> catalogActions(List<http.Request> seen) => seen
      .map((r) => r.url.queryParameters['action'])
      .where((a) => a != null && a != 'xmltv.php')
      .toSet();

  /// initialize() fires the sync fire-and-forget: poll until the
  /// library reports it finished (or fail loudly on timeout).
  Future<void> waitForSync(DbLibrary lib) async {
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (lib.syncing) {
      if (DateTime.now().isAfter(deadline)) {
        fail('background sync did not finish in 20 s');
      }
      await Future.delayed(const Duration(milliseconds: 50));
    }
  }

  group('Fix 1 + Fix 6: cold start rails + daily auto-refresh', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v301_');
      TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async {
          if (call.method == 'getApplicationDocumentsDirectory') {
            return tmp.path;
          }
          return null;
        },
      );
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    /// Seeds a COMPLETE catalog DB at the path initialize() will
    /// open, then overwrites the sync markers with controlled
    /// epochMs values ([completeMs] for all 6 lists, [epgMs] for
    /// the EPG marker).
    Future<void> seedCompleteDb({
      required int completeMs,
      required int epgMs,
    }) async {
      final path = p.join(
        tmp.path,
        'aras_v2_${cacheSuffix(account.cacheKey)}.db',
      );
      final seedDb = await AppDatabase.openAt(
        path,
        factory: databaseFactoryFfi,
      );
      final seen = <http.Request>[];
      final engine = SyncEngine(
        account: account,
        db: seedDb,
        client: mockPanel(seen: seen),
        useIsolates: false,
        useFfi: true,
        dbPath: path,
      );
      final report = await engine.sync();
      expect(report.allComplete, isTrue);
      for (final key in SyncLists.all) {
        await seedDb.setSyncValue(key, 'complete:$completeMs');
      }
      await seedDb.setEpgDownloadedAtMs(epgMs);
      await seedDb.close();
    }

    DbLibrary newLibrary(List<http.Request> seen) {
      final client = mockPanel(seen: seen);
      return DbLibrary(
        account: account,
        service: XtreamService(client: client),
        httpClient: client,
      );
    }

    test('Fix 1: complete DB loads rails + hero with ZERO requests',
        () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      // Synced 1 h ago (fresh), EPG downloaded just now: the
      // daily refresh must NOT run and the EPG gate must NOT fire.
      await seedCompleteDb(
        completeMs: now - const Duration(hours: 1).inMilliseconds,
        epgMs: now,
      );
      final seen = <http.Request>[];
      final lib = newLibrary(seen);
      await lib.initialize();

      expect(lib.listsLoaded, isTrue);
      expect(lib.syncing, isFalse);
      expect(lib.rails, isNotEmpty);
      expect(lib.hero, isNotNull);
      expect(lib.hero?.name, 'Breaking Bad (2008)'); // top rated 9.5
      expect(lib.totalMovies, 2);
      expect(lib.totalSeries, 1);
      // Give any stray background work a beat to show itself.
      await Future.delayed(const Duration(milliseconds: 300));
      expect(seen, isEmpty);
      expect(lib.syncFailedLists, isEmpty);
      lib.dispose();
    });

    test('Fix 6: last sync 25 h old -> background refresh runs',
        () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await seedCompleteDb(
        completeMs: now - const Duration(hours: 25).inMilliseconds,
        epgMs: 0,
      );
      final seen = <http.Request>[];
      final lib = newLibrary(seen);
      await lib.initialize();

      // Rails paint from cache immediately, before the refresh.
      expect(lib.rails, isNotEmpty);
      await waitForSync(lib);
      // A FORCED refresh: all 6 lists re-fetched (a non-forced
      // run would have fetched nothing — every list was complete).
      expect(
        catalogActions(seen),
        {
          'get_live_categories',
          'get_vod_categories',
          'get_series_categories',
          'get_live_streams',
          'get_vod_streams',
          'get_series',
        },
      );
      expect(lib.syncDone, 6);
      expect(lib.syncFailedLists, isEmpty);
      expect(lib.rails, isNotEmpty);
      // The refresh reset the daily clock.
      expect(await lib.db.lastSyncMs(), isNotNull);
      expect(
        now - (await lib.db.lastSyncMs())!,
        lessThan(const Duration(hours: 1).inMilliseconds),
      );
      // Let the post-sync background EPG check finish before the
      // DB is closed by dispose().
      await Future.delayed(const Duration(milliseconds: 300));
      lib.dispose();
    });

    test('Fix 6: last sync 1 h old -> no sync at all', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await seedCompleteDb(
        completeMs: now - const Duration(hours: 1).inMilliseconds,
        epgMs: now,
      );
      final seen = <http.Request>[];
      final lib = newLibrary(seen);
      await lib.initialize();
      await Future.delayed(const Duration(milliseconds: 300));

      expect(lib.syncing, isFalse);
      // NOTE: 7, not 6 — completeLists() counts the EPG
      // 'complete:' marker too (pre-existing behavior, out of
      // this fix's scope); the decision itself is proven by the
      // empty request log below.
      expect(lib.syncDone, 7);
      expect(seen, isEmpty);
      expect(lib.rails, isNotEmpty);
      expect(lib.syncFailedLists, isEmpty);
      lib.dispose();
    });

    test('Fix 6: incomplete DB -> sync runs (resume, not forced)',
        () async {
      final seen = <http.Request>[];
      final lib = newLibrary(seen);
      await lib.initialize();
      await waitForSync(lib);

      expect(catalogActions(seen), hasLength(6));
      expect(lib.syncDone, 6);
      expect(lib.syncFailedLists, isEmpty);
      expect(lib.rails, isNotEmpty);
      expect(lib.hero?.name, 'Breaking Bad (2008)');
      await Future.delayed(const Duration(milliseconds: 300));
      lib.dispose();
    });

    test('Fix 6: lastSyncMs ignores the EPG marker + failed markers',
        () async {
      final path = p.join(tmp.path, 'test.db');
      final db = await AppDatabase.openAt(
        path,
        factory: databaseFactoryFfi,
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      final oldMs = now - const Duration(hours: 30).inMilliseconds;
      // EPG downloaded NOW must not move the catalog clock...
      await db.setEpgDownloadedAtMs(now);
      // ...and a failed marker must not count either.
      await db.setSyncValue(
        SyncLists.liveStreams,
        'failed:$now',
      );
      await db.setSyncValue(
        SyncLists.vodStreams,
        'complete:$oldMs',
      );
      expect(await db.lastSyncMs(), oldMs);
      await db.setSyncValue(SyncLists.series, 'complete:$now');
      expect(await db.lastSyncMs(), now);
      await db.close();
    });
  });

  group('Fix 3a: full OMDb details persist in SQLite', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v301_3a_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    const details = OmdbTitle(
      imdbRating: 8.0,
      runtime: Duration(minutes: 155),
      plot: 'Paul Atreides leads...',
      director: 'Denis Villeneuve',
      actors: 'Timothee Chalamet, Zendaya',
      genre: 'Action, Adventure, Sci-Fi',
    );

    test('details round trip: save full payload, read it back whole',
        () async {
      expect(await db.cachedDetails('dune|2021'), isNull);
      await db.saveCachedDetails('dune|2021', details);
      final back = await db.cachedDetails('dune|2021');
      expect(back, isNotNull);
      expect(back!.imdbRating, 8.0);
      expect(back.runtime, const Duration(minutes: 155));
      expect(back.plot, 'Paul Atreides leads...');
      expect(back.director, 'Denis Villeneuve');
      expect(back.actors, 'Timothee Chalamet, Zendaya');
      expect(back.genre, 'Action, Adventure, Sci-Fi');
      // The same row still serves rating + runtime.
      expect(await db.cachedRating('dune|2021'), 8.0);
      expect(await db.cachedRuntime('dune|2021'),
          const Duration(minutes: 155));
    });

    test('a rating-only row is NOT a details row', () async {
      await db.saveCachedRating('inception|2010', 8.8,
          runtimeMs: 148 * 60000);
      expect(await db.cachedDetails('inception|2010'), isNull);
      expect(await db.cachedRating('inception|2010'), 8.8);
    });

    test('rating-only save does NOT wipe stored details', () async {
      await db.saveCachedDetails('dune|2021', details);
      await db.saveCachedRating('dune|2021', 9.0);
      final back = await db.cachedDetails('dune|2021');
      expect(back, isNotNull);
      expect(back!.plot, 'Paul Atreides leads...');
      expect(back.director, 'Denis Villeneuve');
      expect(back.actors, 'Timothee Chalamet, Zendaya');
      expect(back.genre, 'Action, Adventure, Sci-Fi');
      expect(back.imdbRating, 9.0); // the new rating landed
      expect(back.runtime, const Duration(minutes: 155));
    });

    test('runtime-only save does NOT wipe stored details', () async {
      await db.saveCachedDetails('dune|2021', details);
      await db.saveCachedRuntime(
        'dune|2021',
        const Duration(minutes: 160),
      );
      final back = await db.cachedDetails('dune|2021');
      expect(back, isNotNull);
      expect(back!.plot, 'Paul Atreides leads...');
      expect(back.runtime, const Duration(minutes: 160));
      expect(back.imdbRating, 8.0);
    });

    test('details save does NOT wipe the rating', () async {
      await db.saveCachedRating('dune|2021', 8.8);
      // OMDb payload with no usable rating (N/A) must keep it.
      await db.saveCachedDetails(
        'dune|2021',
        const OmdbTitle(
          plot: 'Paul Atreides leads...',
          director: 'Denis Villeneuve',
          actors: 'Timothee Chalamet, Zendaya',
          genre: 'Sci-Fi',
        ),
      );
      expect(await db.cachedRating('dune|2021'), 8.8);
      expect((await db.cachedDetails('dune|2021'))?.plot,
          'Paul Atreides leads...');
    });

    test('v2 -> v3 migration preserves old rows (has_details == 0)',
        () async {
      // Build a v2 database with the OLD ratings shape only, then
      // reopen it through AppDatabase.openAt: onUpgrade must add
      // the detail columns and the old row must survive.
      final path = p.join(tmp.path, 'v2.db');
      final v2 = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 2,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE ratings(
                title_key TEXT PRIMARY KEY,
                rating REAL,
                runtime_ms INTEGER,
                fetched_at INTEGER NOT NULL DEFAULT 0
              )''');
            await db.execute('''
              CREATE TABLE sync_state(
                key TEXT PRIMARY KEY, value TEXT NOT NULL)''');
          },
        ),
      );
      await v2.insert('ratings', {
        'title_key': 'inception|2010',
        'rating': 8.8,
        'runtime_ms': 148 * 60000,
        'fetched_at': 1780000000000,
      });
      await v2.close();

      final migrated = await AppDatabase.openAt(
        path,
        factory: databaseFactoryFfi,
      );
      expect(await migrated.cachedRating('inception|2010'), 8.8);
      expect(await migrated.cachedRuntime('inception|2010'),
          const Duration(minutes: 148));
      // Rating-only row: no details, marker 0.
      expect(await migrated.cachedDetails('inception|2010'), isNull);
      final rows = await migrated.raw.query(
        'ratings',
        columns: ['has_details'],
        where: 'title_key = ?',
        whereArgs: ['inception|2010'],
      );
      expect(rows.first['has_details'], 0);
      // And a details save works on the migrated table.
      await migrated.saveCachedDetails('inception|2010', details);
      expect((await migrated.cachedDetails('inception|2010'))?.plot,
          'Paul Atreides leads...');
      await migrated.close();
    });

    test('detailsFor reads SQLite before the network (kill + reopen)',
        () async {
      var calls = 0;
      final service = RatingsService(
        db: db,
        client: OmdbClient(
          apiKey: 'k',
          client: MockClient((_) async {
            calls++;
            return http.Response.bytes(
              utf8.encode(omdbDuneJson),
              200,
            );
          }),
        ),
        readStoredKey: () async => 'k',
      );
      // First call fetches + persists the full payload.
      final first = await service.detailsFor(title: 'Dune (2021)');
      expect(first?.plot, 'Paul Atreides leads...');
      expect(calls, 1);
      // A FRESH service (new session, as after kill + reopen)
      // reads the persisted details with zero network calls.
      final reopened = RatingsService(
        db: db,
        client: OmdbClient(
          apiKey: 'k',
          client: MockClient((_) async {
            calls++;
            return http.Response.bytes(
              utf8.encode(omdbDuneJson),
              200,
            );
          }),
        ),
        readStoredKey: () async => 'k',
      );
      final second = await reopened.detailsFor(title: 'Dune (2021)');
      expect(second?.plot, 'Paul Atreides leads...');
      expect(second?.director, 'Denis Villeneuve');
      expect(calls, 1);
    });
  });

  group('Fix 3b/3c: priority lane + one retry', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v301_3bc_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('Fix 3b: detail fetch jumps the serial rating queue', () async {
      var calls = 0;
      final service = RatingsService(
        db: db,
        client: OmdbClient(
          apiKey: 'k',
          client: MockClient((http.Request req) async {
            calls++;
            final t = req.url.queryParameters['t'] ?? '';
            // Simulated per-request server latency: the detail
            // title answers fast, card ratings slower — the point
            // is the detail must not WAIT for the serial lane to
            // drain (5 x 300 ms gaps + fetches) before it fires.
            await Future.delayed(
              t == 'Detail'
                  ? const Duration(milliseconds: 10)
                  : const Duration(milliseconds: 150),
            );
            return http.Response.bytes(
              utf8.encode(
                '{"Title":"$t","Year":"2020","Runtime":"120 min",'
                '"imdbRating":"8.0","Plot":"Plot $t","Director":"D",'
                '"Actors":"A","Genre":"Drama","Response":"True"}',
              ),
              200,
            );
          }),
        ),
        readStoredKey: () async => 'k',
      );
      final order = <String>[];
      // Five card-rating fetches queue up on the serial lane...
      final ratingFutures = [
        for (var i = 1; i <= 5; i++)
          service
              .ratingFor(title: 'Rating $i (2020)', panelRating: 0)
              .then((_) => order.add('rating$i')),
      ];
      // ...then the detail fetch must overtake all of them.
      final detail = await service.detailsFor(title: 'Detail (2020)');
      order.add('detail');
      expect(detail?.plot, 'Plot Detail');
      expect(order.first, 'detail');
      await Future.wait(ratingFutures);
      expect(order, hasLength(6));
      expect(calls, 6);
    });

    test('Fix 3c: detail fetch retries exactly once on transient failure',
        () async {
      var calls = 0;
      final service = RatingsService(
        db: db,
        client: OmdbClient(
          apiKey: 'k',
          client: MockClient((_) async {
            calls++;
            if (calls == 1) return http.Response('boom', 500);
            return http.Response.bytes(
              utf8.encode(omdbDuneJson),
              200,
            );
          }),
        ),
        readStoredKey: () async => 'k',
      );
      final title = await service.detailsFor(title: 'Dune (2021)');
      expect(title?.plot, 'Paul Atreides leads...');
      expect(calls, 2);
    });

    test('Fix 3c: no retry on OMDb Response:False', () async {
      var calls = 0;
      final service = RatingsService(
        db: db,
        client: OmdbClient(
          apiKey: 'k',
          client: MockClient((_) async {
            calls++;
            return http.Response.bytes(
              utf8.encode(
                  '{"Response":"False","Error":"Movie not found!"}'),
              200,
            );
          }),
        ),
        readStoredKey: () async => 'k',
      );
      expect(await service.detailsFor(title: 'Unknown Film'), isNull);
      expect(calls, 1);
    });

    test('Fix 3c: no call at all with no key', () async {
      var calls = 0;
      final service = RatingsService(
        db: db,
        client: OmdbClient(
          client: MockClient((_) async {
            calls++;
            return http.Response.bytes(
              utf8.encode(omdbDuneJson),
              200,
            );
          }),
        ),
        readStoredKey: () async => null,
      );
      expect(await service.detailsFor(title: 'Dune (2021)'), isNull);
      expect(calls, 0);
    });

    test('Fix 3c: concurrent detail fetches for one title dedupe',
        () async {
      var calls = 0;
      final service = RatingsService(
        db: db,
        client: OmdbClient(
          apiKey: 'k',
          client: MockClient((_) async {
            calls++;
            await Future.delayed(const Duration(milliseconds: 50));
            return http.Response.bytes(
              utf8.encode(omdbDuneJson),
              200,
            );
          }),
        ),
        readStoredKey: () async => 'k',
      );
      final results = await Future.wait([
        service.detailsFor(title: 'Dune (2021)'),
        service.detailsFor(title: 'Dune (2021)'),
      ]);
      expect(calls, 1);
      expect(results[0]?.plot, 'Paul Atreides leads...');
      expect(results[1]?.plot, 'Paul Atreides leads...');
    });
  });

  group('Fix 4: EPG double-download guard', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v301_4_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    SyncEngine engineFor(MockClient client) => SyncEngine(
          account: account,
          db: db,
          client: client,
          useIsolates: false, // insert inline (FFI) in tests
          useFfi: true,
          dbPath: p.join(tmp.path, 'test.db'),
        );

    test('two concurrent syncEpg calls download exactly once', () async {
      var xmltvCalls = 0;
      final seen = <http.Request>[];
      final client = MockClient((http.Request req) async {
        seen.add(req);
        if (req.url.path.endsWith('xmltv.php')) {
          xmltvCalls++;
          // Slow download so the two calls genuinely overlap.
          await Future.delayed(const Duration(milliseconds: 200));
          return http.Response.bytes(utf8.encode(xmltvFixture), 200);
        }
        return http.Response.bytes(utf8.encode('[]'), 200);
      });
      final engine = engineFor(client);
      final results =
          await Future.wait([engine.syncEpg(), engine.syncEpg()]);
      expect(results, [true, false]);
      expect(xmltvCalls, 1);
      expect(seen.where((r) => r.url.path.endsWith('xmltv.php')),
          hasLength(1));
      final programmes = await db.epgForChannel('c1', 0, 9999999999);
      expect(programmes, hasLength(1));
      expect(programmes.first['title'], 'News');
      // The timestamp WAS written, so a later sequential call
      // inside 12 h downloads nothing either.
      expect(await engine.syncEpg(), isFalse);
      expect(xmltvCalls, 1);
    });
  });

  group('Fix 3d: movie detail empty state', () {
    const movie = Movie(
      name: 'Unknown Film (2020)',
      group: 'قنوات عربية', // maps to no IMDb genre chip
      logo: '',
      url: 'http://test:8080/demo/demo/1.mkv',
      rating: 0,
      added: 0,
      streamId: 1,
      categoryId: '10',
    );

    Widget wrap(MovieDetailScreen screen) => MaterialApp(
          home: screen,
        );

    testWidgets('shows the empty-state line when no details exist',
        (tester) async {
      await tester.pumpWidget(wrap(MovieDetailScreen(
        movie: movie,
        source: account,
        format: StreamFormat.auto,
        favorites: MemoryFavorites(),
        ratings: null, // no service -> no details, ever
      )));
      // Bounded pumps, NOT pumpAndSettle: MetaLine rebuilds create
      // fresh rating futures on every build, so pumpAndSettle
      // never converges on this screen.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(
        find.text('لا تتوفر معلومات إضافية عن هذا العنوان'),
        findsOneWidget,
      );
    });

    testWidgets('hides the empty-state line when details load',
        (tester) async {
      // NOTE: no SQLite here on purpose — FFI DB work inside a
      // testWidgets (FakeAsync) zone hangs; the persistence path
      // is covered by the Fix 3a tests above. The mock answers
      // over the priority lane.
      final service = RatingsService(
        db: null,
        client: OmdbClient(
          apiKey: 'k',
          client: MockClient((_) async => http.Response.bytes(
                utf8.encode(
                  '{"Title":"Unknown Film","Year":"2020",'
                  '"Runtime":"120 min","imdbRating":"8.0",'
                  '"Plot":"A mysterious plot.","Director":"Jane Doe",'
                  '"Actors":"John Roe","Genre":"Drama",'
                  '"Response":"True"}',
                ),
                200,
              )),
        ),
        readStoredKey: () async => 'k',
      );
      await tester.pumpWidget(wrap(MovieDetailScreen(
        movie: movie,
        source: account,
        format: StreamFormat.auto,
        favorites: MemoryFavorites(),
        ratings: service,
      )));
      await tester.pumpAndSettle();
      expect(
        find.text('لا تتوفر معلومات إضافية عن هذا العنوان'),
        findsNothing,
      );
      expect(find.text('A mysterious plot.'), findsOneWidget);
      // Unmount first: MetaLine mints fresh rating futures on
      // every build, so leaving the screen mounted leaves a
      // serial-lane gap timer pending at teardown. Unmounted, the
      // last timer fires harmlessly and nothing reschedules.
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
