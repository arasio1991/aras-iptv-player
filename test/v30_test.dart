import 'dart:convert';
import 'dart:io';

import 'package:aras_iptv/curated.dart';
import 'package:aras_iptv/db.dart';
import 'package:aras_iptv/favorites.dart';
import 'package:aras_iptv/filters.dart';
import 'package:aras_iptv/hero.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/nav_state.dart';
import 'package:aras_iptv/ratings.dart';
import 'package:aras_iptv/resume.dart';
import 'package:aras_iptv/widgets/v3_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v3.0 tests — redesign, our code. All local fixtures + a real
/// SQLite database (FFI), NO live-server calls:
/// - hero carousel: daily rotation, deterministic per day, overlap
///   allowed, de-duplicated pool, NEW badge rule
/// - morph button + bottom-nav hide/show thresholds (pure)
/// - resume positions: save/list/delete, <5s dropped, >=95%
///   deletes, progress + HH:MM formatting
/// - OMDb: client parsing + no-key inertness + cache-first service
///   + panel fallback + >= 9.5 hidden
/// - filters: IMDb genre chips (23, English), combined tab filter,
///   distinct years
/// - DB v1 -> v2 migration creates resume + ratings tables
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  CuratedEntry movie(
    String name, {
    int streamId = 0,
    double rating = 0,
    int added = 0,
  }) =>
      CuratedEntry.movie(Movie(
        name: name,
        group: 'أفلام أكشن',
        logo: '',
        url: 'http://x/$streamId.mkv',
        rating: rating,
        added: added,
        streamId: streamId,
        categoryId: '20',
      ));

  group('hero carousel (v3.0)', () {
    test('same day = same 10; next day shifts by one', () {
      final pool = [
        for (var i = 0; i < 15; i++)
          movie('Film $i (20${10 + i})', streamId: 100 + i, rating: 8),
      ];
      final day1 = selectHeroCarousel(pool, DateTime(2026, 10, 27));
      final day1Again =
          selectHeroCarousel(pool, DateTime(2026, 10, 27));
      expect(day1.map((e) => e.name), day1Again.map((e) => e.name));
      expect(day1, hasLength(10));
      final day2 = selectHeroCarousel(pool, DateTime(2026, 10, 28));
      expect(day2, hasLength(10));
      // Rotation by one: day 2 starts where day 1's second item was.
      expect(day2.first.name, day1[1].name);
      // Overlap is the norm: 9 of 10 carry over.
      final carry = day2.where((e) => day1.contains(e)).length;
      expect(carry, 9);
    });

    test('de-duplicates the merged pool, first occurrence wins', () {
      final pool = [
        movie('Inception (2010)', streamId: 201, rating: 8.8),
        movie('Inception (2010)', streamId: 201, rating: 8.8),
        movie('Dune (2021)', streamId: 202, rating: 8.1),
      ];
      expect(
        dedupeHeroPool(pool).map((e) => e.name),
        ['Inception (2010)', 'Dune (2021)'],
      );
    });

    test('small pool returns everything, empty pool returns empty', () {
      final pool = [movie('A (2020)', streamId: 1)];
      expect(selectHeroCarousel(pool, DateTime(2026, 10, 27)), pool);
      expect(selectHeroCarousel([], DateTime(2026, 10, 27)), isEmpty);
    });

    test('isRecentlyAdded: 14-day window, 0 = unknown', () {
      final now = DateTime(2026, 10, 27, 12);
      final recent =
          now.subtract(const Duration(days: 3)).millisecondsSinceEpoch ~/
              1000;
      final old =
          now.subtract(const Duration(days: 20)).millisecondsSinceEpoch ~/
              1000;
      expect(isRecentlyAdded(recent, now), isTrue);
      expect(isRecentlyAdded(old, now), isFalse);
      expect(isRecentlyAdded(0, now), isFalse);
    });
  });

  group('morph + bottom nav (v3.0)', () {
    test('morph flips at scroll > 50', () {
      expect(morphShowsHamburger(0), isFalse);
      expect(morphShowsHamburger(50), isFalse);
      expect(morphShowsHamburger(50.1), isTrue);
      expect(morphShowsHamburger(400), isTrue);
    });

    test('nav hides scrolling down past 90, shows scrolling up/top',
        () {
      expect(navShouldHide(offset: 100, previousOffset: 50), isTrue);
      expect(navShouldHide(offset: 100, previousOffset: 120), isFalse);
      expect(navShouldHide(offset: 50, previousOffset: 10), isFalse);
      // The 4 px deadband: tiny jitters never hide the nav.
      expect(navShouldHide(offset: 100, previousOffset: 98), isFalse);
      expect(navShouldHide(offset: 100, previousOffset: 95), isTrue);
      expect(navShouldShow(offset: 100, previousOffset: 120), isTrue);
      expect(navShouldShow(offset: 20, previousOffset: 100), isTrue);
      expect(navShouldShow(offset: 200, previousOffset: 150), isFalse);
      expect(navShouldShow(offset: 200, previousOffset: 198), isFalse);
    });
  });

  group('resume (v3.0)', () {
    test('HH:MM is zero-padded, never minutes-only', () {
      expect(formatDurationHHMM(const Duration(minutes: 155)), '02:35');
      expect(formatDurationHHMM(const Duration(minutes: 62)), '01:02');
      expect(formatDurationHHMM(const Duration(minutes: 9)), '00:09');
      expect(formatDurationHHMM(const Duration(minutes: 180)), '03:00');
      expect(formatDurationHHMM(Duration.zero), '00:00');
    });

    test('progress + finished at 95%', () {
      const entry = ResumeEntry(
        kind: 'movie',
        itemId: '201',
        name: 'Inception (2010)',
        cover: '',
        url: 'http://x/201.mkv',
        positionMs: 5766000,
        durationMs: 8880000,
        updatedAtMs: 1,
      );
      expect(entry.progress, closeTo(0.649, 0.001));
      expect(entry.isFinished, isFalse);
      expect(entry.remaining, const Duration(milliseconds: 3114000));
      expect(
        formatRemainingHHMM(entry.remaining!),
        '00:51',
      );
      const done = ResumeEntry(
        kind: 'movie',
        itemId: '201',
        name: 'Inception (2010)',
        cover: '',
        url: 'http://x/201.mkv',
        positionMs: 8500000,
        durationMs: 8880000,
        updatedAtMs: 1,
      );
      expect(done.isFinished, isTrue);
    });

    test('row round trip', () {
      const entry = ResumeEntry(
        kind: 'series',
        itemId: '301',
        name: 'Breaking Bad (2008)',
        cover: 'http://x/c.jpg',
        rating: 9.0,
        added: 1500000000,
        url: 'http://x/series/1.mkv',
        season: 1,
        episode: 2,
        episodeId: 12,
        positionMs: 1230000,
        durationMs: 3480000,
        updatedAtMs: 1780000000000,
      );
      final back = ResumeEntry.fromRow(entry.toRow());
      expect(back.kind, 'series');
      expect(back.season, 1);
      expect(back.episode, 2);
      expect(back.episodeId, 12);
      expect(back.positionMs, 1230000);
      expect(back.isSeries, isTrue);
    });
  });

  group('filters (v3.0)', () {
    test('IMDb genre chips: 23, English only, All first', () {
      expect(imdbGenres, hasLength(23));
      expect(imdbGenres.first, 'All');
      expect(imdbGenres, contains('Sci-Fi'));
      expect(imdbGenres, contains('Film-Noir'));
      // No Arabic anywhere in the chip list.
      for (final g in imdbGenres) {
        expect(g, isNot(contains('ا')));
      }
    });

    test('category genre maps to its IMDb chip', () {
      expect(imdbGenreOfItem('أفلام أكشن'), 'Action');
      expect(imdbGenreOfItem('Action Movies'), 'Action');
      expect(imdbGenreOfItem('مسلسلات دراما'), 'Drama');
      expect(imdbGenreOfItem('خيال علمي'), 'Sci-Fi');
      expect(imdbGenreOfItem('قنوات عربية'), isNull);
    });

    test('combined tab filter: query + rating + year + genre', () {
      const filter = TabFilter(
        query: 'inception',
        rating: RatingFilter.eightPlus,
        year: 2010,
        genre: 'Action',
      );
      expect(
        tabFilterMatches(
          filter,
          name: 'Inception (2010)',
          group: 'أفلام أكشن',
          panelRating: 8.8,
        ),
        isTrue,
      );
      // Rating too low.
      expect(
        tabFilterMatches(
          filter,
          name: 'Inception (2010)',
          group: 'أفلام أكشن',
          panelRating: 7.5,
        ),
        isFalse,
      );
      // Wrong year.
      expect(
        tabFilterMatches(
          filter,
          name: 'Inception (2015)',
          group: 'أفلام أكشن',
          panelRating: 8.8,
        ),
        isFalse,
      );
      // Wrong genre.
      expect(
        tabFilterMatches(
          filter,
          name: 'Inception (2010)',
          group: 'مسلسلات دراما',
          panelRating: 8.8,
        ),
        isFalse,
      );
      // Empty filter matches everything.
      expect(
        tabFilterMatches(
          const TabFilter(),
          name: 'Anything',
          group: 'whatever',
          panelRating: 0,
        ),
        isTrue,
      );
    });

    test('distinctYears: newest first, unknown skipped', () {
      expect(
        distinctYears(['A (2024)', 'B (2010)', 'C', 'D (2024)']),
        [2024, 2010],
      );
    });
  });

  group('ratings rules (v3.0)', () {
    test('displayRating: OMDb wins, >= 9.5 hidden, 0 hidden', () {
      expect(displayRating(panelRating: 8.8), 8.8);
      expect(displayRating(panelRating: 8.8, omdbRating: 8.6), 8.6);
      expect(displayRating(panelRating: 10.0), isNull);
      expect(displayRating(panelRating: 9.5), isNull);
      expect(displayRating(panelRating: 9.4), 9.4);
      expect(displayRating(panelRating: 8.8, omdbRating: 10.0), isNull);
      expect(displayRating(panelRating: 0), isNull);
      expect(displayRating(panelRating: 0, omdbRating: 0), isNull);
    });

    test('cleanTitleForOmdb strips the year', () {
      expect(cleanTitleForOmdb('Inception (2010)'), 'Inception');
      expect(cleanTitleForOmdb('Movie 2024'), 'Movie');
      expect(cleanTitleForOmdb('Dune: Part Two (2024)'), 'Dune: Part Two');
      expect(cleanTitleForOmdb('No Year'), 'No Year');
    });

    test('parseOmdbRuntime', () {
      expect(parseOmdbRuntime('169 min'), const Duration(minutes: 169));
      expect(parseOmdbRuntime('N/A'), isNull);
      expect(parseOmdbRuntime(null), isNull);
      expect(parseOmdbRuntime('garbage'), isNull);
    });

    test('OmdbClient without a key never touches the network',
        () async {
      var called = false;
      final client = OmdbClient(
        client: MockClient((_) async {
          called = true;
          return http.Response('{}', 200);
        }),
      );
      expect(client.hasKey, isFalse);
      expect(await client.fetch(title: 'Inception (2010)'), isNull);
      expect(called, isFalse);
    });

    test('OmdbClient parses IMDb rating + runtime', () async {
      final client = OmdbClient(
        apiKey: 'testkey',
        client: MockClient((http.Request req) async {
          expect(req.url.host, 'www.omdbapi.com');
          expect(req.url.queryParameters['t'], 'Inception');
          expect(req.url.queryParameters['y'], '2010');
          expect(req.url.queryParameters['apikey'], 'testkey');
          return http.Response.bytes(
            utf8.encode(
              '{"Title":"Inception","Year":"2010","Runtime":"148 min",'
              '"imdbRating":"8.8","Response":"True"}',
            ),
            200,
          );
        }),
      );
      final title = await client.fetch(title: 'Inception (2010)');
      expect(title?.imdbRating, 8.8);
      expect(title?.runtime, const Duration(minutes: 148));
    });

    test('OmdbClient returns null on Response False / non-200',
        () async {
      final falseClient = OmdbClient(
        apiKey: 'k',
        client: MockClient((_) async => http.Response.bytes(
              utf8.encode(
                  '{"Response":"False","Error":"Movie not found!"}'),
              200,
            )),
      );
      expect(await falseClient.fetch(title: 'Unknown Film'), isNull);

      final errClient = OmdbClient(
        apiKey: 'k',
        client: MockClient((_) async => http.Response('nope', 500)),
      );
      expect(await errClient.fetch(title: 'Inception'), isNull);
    });
  });

  group('DB: resume + ratings cache + migration (v3.0)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v30_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    ResumeEntry entry({
      String kind = 'movie',
      String itemId = '201',
      int positionMs = 5766000,
      int durationMs = 8880000,
      int updatedAtMs = 1780000000000,
    }) =>
        ResumeEntry(
          kind: kind,
          itemId: itemId,
          name: 'Inception (2010)',
          cover: 'http://x/a.jpg',
          rating: 8.8,
          added: 1700000000,
          url: 'http://x/201.mkv',
          positionMs: positionMs,
          durationMs: durationMs,
          updatedAtMs: updatedAtMs,
        );

    test('saveResume lists most-recent-first, capped at 20', () async {
      for (var i = 0; i < 25; i++) {
        await db.saveResume(entry(
          itemId: '${100 + i}',
          updatedAtMs: 1780000000000 + i,
        ));
      }
      final list = await db.resumeList();
      expect(list, hasLength(20));
      expect(list.first.itemId, '124'); // most recent
      expect(list.last.itemId, '105');
    });

    test('saveResume drops <5s and deletes >=95%', () async {
      await db.saveResume(entry(positionMs: 4000));
      expect(await db.resumeList(), isEmpty);

      await db.saveResume(entry(positionMs: 5766000));
      expect(await db.resumeList(), hasLength(1));

      // Reaching 95% removes the row (finished).
      await db.saveResume(entry(positionMs: 8500000));
      expect(await db.resumeList(), isEmpty);
    });

    test('saveResume upserts: same item keeps one row', () async {
      await db.saveResume(entry(positionMs: 1000000, updatedAtMs: 100));
      await db.saveResume(entry(positionMs: 2000000, updatedAtMs: 200));
      final list = await db.resumeList();
      expect(list, hasLength(1));
      expect(list.first.positionMs, 2000000);
    });

    test('deleteResume + clearResume', () async {
      await db.saveResume(entry(itemId: '201'));
      await db.saveResume(entry(itemId: '202'));
      await db.deleteResume('movie', '201');
      expect((await db.resumeList()).map((e) => e.itemId), ['202']);
      await db.clearResume();
      expect(await db.resumeList(), isEmpty);
    });

    test('ratings cache round trip', () async {
      expect(await db.cachedRating('inception|2010'), isNull);
      await db.saveCachedRating('inception|2010', 8.8,
          runtimeMs: 148 * 60000);
      expect(await db.cachedRating('inception|2010'), 8.8);
      expect(await db.cachedRuntime('inception|2010'),
          const Duration(minutes: 148));
      // Runtime-only row keeps the rating NULL (never 0).
      await db.saveCachedRuntime('dune|2021', const Duration(minutes: 155));
      expect(await db.cachedRating('dune|2021'), isNull);
      expect(await db.cachedRuntime('dune|2021'),
          const Duration(minutes: 155));
    });

    test('RatingsService: cache-first, then fetch, then fallback',
        () async {
      var calls = 0;
      final omdb = MockClient((_) async {
        calls++;
        return http.Response.bytes(
          utf8.encode(
            '{"Title":"Inception","Year":"2010","Runtime":"148 min",'
            '"imdbRating":"8.8","Response":"True"}',
          ),
          200,
        );
      });
      final service = RatingsService(
        db: db,
        client: OmdbClient(apiKey: 'k', client: omdb),
        readStoredKey: () async => 'k',
      );
      // First call fetches + caches; panel rating 7.0 is ignored —
      // OMDb wins.
      expect(
        await service.ratingFor(title: 'Inception (2010)', panelRating: 7.0),
        8.8,
      );
      expect(calls, 1);
      // Second call is cache-only (no network).
      expect(
        await service.ratingFor(title: 'Inception (2010)', panelRating: 7.0),
        8.8,
      );
      expect(calls, 1);
      // Runtime comes from the same cached row.
      expect(
        await service.runtimeFor(title: 'Inception (2010)'),
        const Duration(minutes: 148),
      );
      expect(calls, 1);
    });

    test('RatingsService without a key falls back to panel rating',
        () async {
      var calls = 0;
      final service = RatingsService(
        db: db,
        client: OmdbClient(
          client: MockClient((_) async {
            calls++;
            return http.Response('{}', 200);
          }),
        ),
        readStoredKey: () async => null,
      );
      expect(
        await service.ratingFor(title: 'Inception (2010)', panelRating: 8.8),
        8.8,
      );
      expect(calls, 0); // never touched the network
      expect(
        await service.ratingFor(title: 'Bad Data (2020)', panelRating: 10.0),
        isNull, // >= 9.5 hidden even in fallback
      );
    });

    test('heroPool merges top-rated + newest + trending', () async {
      await db.replaceList(SyncLists.vodStreams, [
        vodRow(const Movie(
          name: 'A (2024)',
          group: 'g',
          logo: '',
          url: 'http://x/1.mkv',
          rating: 9.0,
          added: 1500000000,
          streamId: 1,
          categoryId: '20',
        )),
        vodRow(const Movie(
          name: 'B (2010)',
          group: 'g',
          logo: '',
          url: 'http://x/2.mkv',
          rating: 8.8,
          added: 1700000000,
          streamId: 2,
          categoryId: '20',
        )),
      ]);
      final pool = await db.heroPool();
      expect(pool.map((e) => e.name), containsAll(['A (2024)', 'B (2010)']));
      final today =
          selectHeroCarousel(pool, DateTime(2026, 10, 27));
      expect(today, hasLength(2));
    });

    test('v1 -> v2 migration creates resume + ratings tables',
        () async {
      // Build a v1 database with the OLD schema only (the tables
      // _createSchema made before v3.0), then reopen it through
      // AppDatabase.openAt: onUpgrade must add the new tables and
      // the old rows must survive.
      final path = p.join(tmp.path, 'v1.db');
      final v1 = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE categories(
                kind TEXT NOT NULL,
                category_id TEXT NOT NULL,
                name TEXT NOT NULL,
                genre TEXT NOT NULL DEFAULT '',
                PRIMARY KEY (kind, category_id)
              )''');
            await db.execute('''
              CREATE TABLE sync_state(
                key TEXT PRIMARY KEY, value TEXT NOT NULL)''');
          },
        ),
      );
      await v1.insert('categories', {
        'kind': 'live',
        'category_id': '10',
        'name': 'قنوات عربية',
        'genre': '',
      });
      await v1.close();

      final migrated = await AppDatabase.openAt(
        path,
        factory: databaseFactoryFfi,
      );
      expect(
        (await migrated.categories('live')).map((c) => c.name),
        ['قنوات عربية'],
      );
      // New tables exist and work.
      await migrated.saveResume(entry());
      expect(await migrated.resumeList(), hasLength(1));
      await migrated.saveCachedRating('x|2020', 7.5);
      expect(await migrated.cachedRating('x|2020'), 7.5);
      await migrated.close();
    });
  });

  group('favorites (v3.0)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v30_fav_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    FavoriteItem item({
      String kind = 'movie',
      String itemId = '201',
      String name = 'Inception (2010)',
      int addedAtMs = 1780000000000,
    }) =>
        FavoriteItem(
          kind: kind,
          itemId: itemId,
          name: name,
          cover: 'http://x/a.jpg',
          rating: 8.8,
          added: 1700000000,
          url: 'http://x/201.mkv',
          categoryId: '20',
          addedAtMs: addedAtMs,
        );

    test('DbFavorites: toggle adds + removes, list most-recent-first',
        () async {
      final favs = DbFavorites(db);
      expect(await favs.isFavorite('movie', '201'), isFalse);
      expect(await favs.toggle(item()), isTrue);
      expect(await favs.isFavorite('movie', '201'), isTrue);
      await favs.toggle(item(
        itemId: '202',
        name: 'Dune (2021)',
        addedAtMs: 1780000001000,
      ));
      final list = await favs.list();
      expect(list.map((f) => f.itemId), ['202', '201']);
      expect(await favs.toggle(item()), isFalse);
      expect(await favs.isFavorite('movie', '201'), isFalse);
      expect(await favs.list(), hasLength(1));
    });

    test('DbFavorites: movie and series with the same id are separate',
        () async {
      final favs = DbFavorites(db);
      await favs.toggle(item(kind: 'movie', itemId: '7'));
      await favs.toggle(item(kind: 'series', itemId: '7'));
      expect(await favs.isFavorite('movie', '7'), isTrue);
      expect(await favs.isFavorite('series', '7'), isTrue);
      expect(await favs.list(), hasLength(2));
    });

    test('MemoryFavorites (M3U path): session-only toggle/list',
        () async {
      final favs = MemoryFavorites();
      expect(await favs.toggle(item()), isTrue);
      expect(await favs.toggle(item()), isFalse);
      expect(await favs.list(), isEmpty);
    });
  });

  group('OMDb details (v3.0)', () {
    test('OmdbTitle parses plot/director/actors/genre, N/A -> null',
        () async {
      final client = OmdbClient(
        apiKey: 'testkey',
        client: MockClient((_) async => http.Response.bytes(
              utf8.encode(
                '{"Title":"Dune","Year":"2021","Runtime":"155 min",'
                '"imdbRating":"8.0","Plot":"Paul Atreides leads...",'
                '"Director":"Denis Villeneuve",'
                '"Actors":"Timothee Chalamet, Zendaya",'
                '"Genre":"Action, Adventure, Sci-Fi","Response":"True"}',
              ),
              200,
            )),
      );
      final title = await client.fetch(title: 'Dune (2021)');
      expect(title?.plot, 'Paul Atreides leads...');
      expect(title?.director, 'Denis Villeneuve');
      expect(title?.actors, 'Timothee Chalamet, Zendaya');
      expect(title?.genre, 'Action, Adventure, Sci-Fi');
      expect(title?.imdbRating, 8.0);
      expect(title?.runtime, const Duration(minutes: 155));
    });

    test('OmdbTitle.fromJson maps N/A and missing fields to null', () {
      final t = OmdbTitle.fromJson({
        'imdbRating': 'N/A',
        'Runtime': 'N/A',
        'Plot': 'N/A',
        'Director': '',
        'Actors': null,
        'Genre': 'Drama',
      });
      expect(t.imdbRating, isNull);
      expect(t.runtime, isNull);
      expect(t.plot, isNull);
      expect(t.director, isNull);
      expect(t.actors, isNull);
      expect(t.genre, 'Drama');
    });

    test('RatingsService.detailsFor fetches once per title (session cache)',
        () async {
      var calls = 0;
      final service = RatingsService(
        db: null,
        client: OmdbClient(
          apiKey: 'k',
          client: MockClient((_) async {
            calls++;
            return http.Response.bytes(
              utf8.encode(
                '{"Title":"Dune","Year":"2021","Runtime":"155 min",'
                '"imdbRating":"8.0","Plot":"Paul.","Director":"Denis",'
                '"Actors":"Timothee","Genre":"Sci-Fi","Response":"True"}',
              ),
              200,
            );
          }),
        ),
        // The service resolves the key itself (stored key first);
        // the injected client's key alone does not authorize it.
        readStoredKey: () async => 'k',
      );
      final first = await service.detailsFor(title: 'Dune (2021)');
      final second = await service.detailsFor(title: 'Dune (2021)');
      expect(calls, 1);
      expect(first?.plot, 'Paul.');
      expect(second?.plot, 'Paul.');
      expect(await service.detailsFor(title: 'Dune (2021)'), same(first));
    });

    test('RatingsService.detailsFor returns null without a key',
        () async {
      final service = RatingsService(
        db: null,
        client: OmdbClient(
          client: MockClient((_) async {
            throw StateError('must not be called');
          }),
        ),
        readStoredKey: () async => null,
      );
      expect(await service.detailsFor(title: 'Dune (2021)'), isNull);
    });
  });

  group('MorphButton widget (v3.0)', () {
    Widget wrap(MorphButton button) => MaterialApp(
          home: Scaffold(
            body: Center(child: button),
          ),
        );

    testWidgets('v3.1.3: always hamburger, never the gear',
        (tester) async {
      // Both flag values render the same static 3-line burger:
      // no gear icon, exactly 3 burger lines, no morph animation.
      for (final flag in [false, true]) {
        await tester.pumpWidget(
          wrap(MorphButton(hamburger: flag, onTap: () {})),
        );
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.settings_rounded), findsNothing);
        final lines = find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.constraints?.maxWidth == 20 &&
              w.constraints?.maxHeight == 2.2,
        );
        expect(lines, findsNWidgets(3));
      }
    });

    testWidgets('tap calls onTap', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        wrap(MorphButton(hamburger: false, onTap: () => tapped = true)),
      );
      await tester.tap(find.byType(MorphButton));
      expect(tapped, isTrue);
    });
  });
}
