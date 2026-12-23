import 'dart:io';

import 'package:aras_iptv/db.dart';
import 'package:aras_iptv/filters.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/panel_detail.dart';
import 'package:aras_iptv/random_pick.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v3.0.4 data-layer tests — items 1, 2, 3 (B1), 5 (B8/B9), 6.
/// All local fixtures, NO live panel requests.
///
/// B2/B3 (SQL full-DB filter path) was DROPPED from v3.0.4 by a
/// scope change (user, 2026-10-28 ~18:10 — deferred to v3.0.5),
/// so there are no filteredVods/count tests here on purpose.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('distinctYears (v3.0.4 item 1)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v304_years_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('returns years from the whole catalog, not just top-500',
        () async {
      // 501 top-rated movies (year 2020) push one low-rated 1999
      // movie far outside the old top-500 grid subset.
      final batch = db.raw.batch();
      for (var i = 0; i < 501; i++) {
        batch.insert('vods', {
          'stream_id': 1000 + i,
          'name': 'Top Movie $i (2020)',
          'cover': '',
          'rating': 9.9,
          'year': 2020,
          'added': 1700000000,
          'category_id': '20',
          'container_extension': 'mp4',
          'url': '',
        });
      }
      batch.insert('vods', {
        'stream_id': 9999,
        'name': 'Old Obscure (1999)',
        'cover': '',
        'rating': 0.5,
        'year': 1999,
        'added': 1700000000,
        'category_id': '20',
        'container_extension': 'mp4',
        'url': '',
      });
      batch.insert('series', {
        'series_id': 301,
        'name': 'Old Series (1985)',
        'cover': '',
        'rating': 9.0,
        'year': 1985,
        'added': 1700000000,
        'category_id': '30',
      });
      await batch.commit(noResult: true);

      expect(await db.distinctYears(), [2020, 1999, 1985]);
    });

    test('empty catalog returns no years', () async {
      expect(await db.distinctYears(), isEmpty);
    });
  });

  group('search stream ids (v3.0.4 item 2, B7)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v304_search_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
      await db.raw.insert('live_streams', {
        'stream_id': 77,
        'name': 'Bein Sports HD',
        'cover': '',
        'epg_channel_id': '',
        'added': 0,
        'category_id': '10',
        'url': 'http://x/77',
      });
      await db.raw.insert('vods', {
        'stream_id': 1234,
        'name': 'Inception (2010)',
        'cover': '',
        'rating': 8.8,
        'year': 2010,
        'added': 1700000000,
        'category_id': '20',
        'genre': 'Action, Sci-Fi',
        'container_extension': 'mp4',
        'url': 'http://x/1234',
      });
      await db.raw.insert('series', {
        'series_id': 301,
        'name': 'Breaking Bad (2008)',
        'cover': '',
        'rating': 9.5,
        'year': 2008,
        'added': 1700000000,
        'category_id': '30',
        'genre': 'Crime, Drama',
      });
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('searchVods returns the real stream_id and panel genre',
        () async {
      final hits = await db.searchVods('Inception');
      expect(hits, hasLength(1));
      // Before the fix this was 0 (detail fell back to OMDb-only
      // because get_vod_info was called with vod_id=0).
      expect(hits.first.streamId, 1234);
      expect(hits.first.genre, 'Action, Sci-Fi');
      // The year column is selected too; Movie carries no year
      // field, so the year is title-derived.
      expect(releaseYearFromTitle(hits.first.name), 2010);
      final rows = await db.raw.query(
        'vods',
        columns: ['year'],
        where: 'stream_id = ?',
        whereArgs: [1234],
      );
      expect(rows.first['year'], 2010);
    });

    test('searchLive returns the real stream_id', () async {
      final hits = await db.searchLive('Bein');
      expect(hits, hasLength(1));
      expect(hits.first.streamId, 77);
    });

    test('searchSeries keeps series_id and genre', () async {
      final hits = await db.searchSeries('Breaking');
      expect(hits, hasLength(1));
      expect(hits.first.seriesId, '301');
      expect(hits.first.genre, 'Crime, Drama');
    });
  });

  group('per-title panel genre (v3.0.4 item 3, B1)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v304_genre_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('v4 -> v5 migration adds genre and backfills from cache',
        () async {
      final path = p.join(tmp.path, 'v4.db');
      final v4 = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 4,
          onCreate: (sqdb, version) async {
            // v4 schema: vods/series WITHOUT the genre column.
            await sqdb.execute('''
              CREATE TABLE categories(
                kind TEXT NOT NULL,
                category_id TEXT NOT NULL,
                name TEXT NOT NULL,
                genre TEXT NOT NULL DEFAULT '',
                PRIMARY KEY (kind, category_id)
              )''');
            await sqdb.execute('''
              CREATE TABLE vods(
                stream_id INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                cover TEXT NOT NULL DEFAULT '',
                rating REAL NOT NULL DEFAULT 0,
                year INTEGER NOT NULL DEFAULT 0,
                added INTEGER NOT NULL DEFAULT 0,
                category_id TEXT NOT NULL DEFAULT '',
                container_extension TEXT NOT NULL DEFAULT 'mp4',
                url TEXT NOT NULL DEFAULT ''
              )''');
            await sqdb.execute('''
              CREATE TABLE series(
                series_id INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                cover TEXT NOT NULL DEFAULT '',
                rating REAL NOT NULL DEFAULT 0,
                year INTEGER NOT NULL DEFAULT 0,
                added INTEGER NOT NULL DEFAULT 0,
                category_id TEXT NOT NULL DEFAULT ''
              )''');
            await sqdb.execute('''
              CREATE TABLE panel_details(
                kind TEXT NOT NULL,
                item_id TEXT NOT NULL,
                genre TEXT,
                plot TEXT,
                cast TEXT,
                director TEXT,
                rating REAL,
                year INTEGER,
                runtime_secs INTEGER,
                trailer TEXT,
                poster TEXT,
                backdrop TEXT,
                tmdb_id INTEGER,
                fetched_at INTEGER NOT NULL,
                PRIMARY KEY (kind, item_id)
              )''');
            await sqdb.execute('''
              CREATE TABLE sync_state(
                key TEXT PRIMARY KEY, value TEXT NOT NULL)''');
          },
        ),
      );
      await v4.insert('vods', {
        'stream_id': 201,
        'name': 'History Film (2015)',
        'cover': '',
        'rating': 7.5,
        'year': 2015,
        'added': 1700000000,
        'category_id': '20',
        'container_extension': 'mp4',
        'url': '',
      });
      await v4.insert('vods', {
        'stream_id': 202,
        'name': 'No Detail Film (2016)',
        'cover': '',
        'rating': 7.0,
        'year': 2016,
        'added': 1700000000,
        'category_id': '20',
        'container_extension': 'mp4',
        'url': '',
      });
      // Only the first title has a cached panel detail.
      await v4.insert('panel_details', {
        'kind': 'movie',
        'item_id': '201',
        'genre': 'History, Drama',
        'fetched_at': 1780000000000,
      });
      await v4.close();

      final migrated = await AppDatabase.openAt(
        path,
        factory: databaseFactoryFfi,
      );
      addTearDown(migrated.close);

      final vods = await migrated.allVods(limit: 10);
      final withDetail =
          vods.firstWhere((m) => m.streamId == 201);
      final withoutDetail =
          vods.firstWhere((m) => m.streamId == 202);
      // Backfilled from the cached panel detail (no network).
      expect(withDetail.genre, 'History, Drama');
      // No cached detail → stays '' (category fallback applies).
      expect(withoutDetail.genre, '');
    });

    test('savePanelDetail writes the genre into the title row',
        () async {
      await db.raw.insert('vods', {
        'stream_id': 201,
        'name': 'History Film (2015)',
        'cover': '',
        'rating': 7.5,
        'year': 2015,
        'added': 1700000000,
        'category_id': '20',
        'container_extension': 'mp4',
        'url': '',
      });
      await db.raw.insert('series', {
        'series_id': 301,
        'name': 'War Series (2019)',
        'cover': '',
        'rating': 8.0,
        'year': 2019,
        'added': 1700000000,
        'category_id': '30',
      });
      await db.savePanelDetail(
        'movie',
        '201',
        const PanelDetail(genre: 'History, Drama'),
      );
      await db.savePanelDetail(
        'series',
        '301',
        const PanelDetail(genre: 'War, Drama'),
      );
      expect((await db.allVods(limit: 10)).first.genre,
          'History, Drama');
      expect((await db.allSeries(limit: 10)).first.genre, 'War, Drama');
      // The panel_details cache itself still holds the detail.
      expect(
        (await db.cachedPanelDetail('movie', '201'))?.genre,
        'History, Drama',
      );
    });

    test('a catalog sync restores cached genres (replaceList)',
        () async {
      await db.savePanelDetail(
        'movie',
        '201',
        const PanelDetail(genre: 'History, Drama'),
      );
      // Sync models carry no genre (''), as the panel list
      // responses have no genre field.
      await db.replaceList(SyncLists.vodStreams, [
        vodRow(const Movie(
          name: 'History Film (2015)',
          group: 'أفلام',
          logo: '',
          url: '',
          rating: 7.5,
          added: 1700000000,
          streamId: 201,
          categoryId: '20',
        )),
      ]);
      expect((await db.allVods(limit: 10)).first.genre,
          'History, Drama');
    });
  });

  group('tabFilterMatches panel genre (v3.0.4 item 3, B1)', () {
    test('panel genre matches a dead chip (History)', () {
      expect(
        tabFilterMatches(
          const TabFilter(genre: 'History'),
          name: 'History Film (2015)',
          group: 'أفلام أجنبية',
          panelRating: 7.5,
          genre: 'History, Drama',
        ),
        isTrue,
      );
    });

    test('panel genre wins over the category classification', () {
      // Category says Action, panel says Comedy: an Action chip
      // must NOT match this title anymore.
      expect(
        tabFilterMatches(
          const TabFilter(genre: 'Action'),
          name: 'Funny Film (2020)',
          group: 'Action Movies',
          panelRating: 7.0,
          genre: 'Comedy',
        ),
        isFalse,
      );
      expect(
        tabFilterMatches(
          const TabFilter(genre: 'Comedy'),
          name: 'Funny Film (2020)',
          group: 'Action Movies',
          panelRating: 7.0,
          genre: 'Comedy',
        ),
        isTrue,
      );
    });

    test('empty panel genre falls back to category classification',
        () {
      expect(
        tabFilterMatches(
          const TabFilter(genre: 'Action'),
          name: 'Fast Film (2021)',
          group: 'Action Movies',
          panelRating: 7.0,
          genre: '',
        ),
        isTrue,
      );
      expect(
        tabFilterMatches(
          const TabFilter(genre: 'Action'),
          name: 'Quiet Film (2021)',
          group: 'أفلام أجنبية',
          panelRating: 7.0,
          genre: '',
        ),
        isFalse,
      );
    });

    test('Arabic panel genre matches its chip', () {
      expect(
        tabFilterMatches(
          const TabFilter(genre: 'Action'),
          name: 'فيلم أكشن (2022)',
          group: 'أفلام أجنبية',
          panelRating: 7.0,
          genre: 'أكشن، دراما',
        ),
        isTrue,
      );
    });
  });

  group('Arabic panel genres (v3.0.4 item 5, B9)', () {
    test('normalizePanelGenre maps Arabic genres to chips', () {
      expect(normalizePanelGenre('أكشن'), 'Action');
      expect(normalizePanelGenre('دراما'), 'Drama');
      expect(normalizePanelGenre('كوميديا'), 'Comedy');
      expect(normalizePanelGenre('رعب'), 'Horror');
      expect(normalizePanelGenre('رومانسي'), 'Romance');
      expect(normalizePanelGenre('خيال علمي'), 'Sci-Fi');
      expect(normalizePanelGenre('جريمة'), 'Crime');
      expect(normalizePanelGenre('إثارة'), 'Thriller');
      expect(normalizePanelGenre('مغامرات'), 'Adventure');
      expect(normalizePanelGenre('تاريخي'), 'History');
      expect(normalizePanelGenre('حرب'), 'War');
      expect(normalizePanelGenre('موسيقى'), 'Music');
      expect(normalizePanelGenre('موسيقي'), 'Musical');
      expect(normalizePanelGenre('غموض'), 'Mystery');
      expect(normalizePanelGenre('وثائقي'), 'Documentary');
      expect(normalizePanelGenre('عائلي'), 'Family');
      expect(normalizePanelGenre('رسوم متحركة'), 'Animation');
      expect(normalizePanelGenre('رياضة'), 'Sport');
      expect(normalizePanelGenre('سيرة ذاتية'), 'Biography');
      expect(normalizePanelGenre('غربي'), 'Western');
      expect(normalizePanelGenre('نوار'), 'Film-Noir');
    });

    test('Arabic genres are not stripped to empty', () {
      expect(panelGenreMatches('أكشن، دراما', 'Action'), isTrue);
      expect(panelGenreMatches('كوميديا / رومنسية', 'Romance'),
          isTrue);
      expect(panelGenreMatches('تاريخي', 'History'), isTrue);
      expect(panelGenreMatches('تاريخي', 'Comedy'), isFalse);
    });

    test('splitPanelGenres also splits on &', () {
      expect(splitPanelGenres('أكشن & دراما'), ['أكشن', 'دراما']);
      expect(splitPanelGenres('Action & Adventure'),
          ['Action', 'Adventure']);
      // Previous separators still work.
      expect(splitPanelGenres('History, Drama'), ['History', 'Drama']);
      expect(splitPanelGenres('Action / Sci-Fi'),
          ['Action', 'Sci-Fi']);
    });

    test('English normalization is unchanged', () {
      expect(normalizePanelGenre('Action'), 'Action');
      expect(normalizePanelGenre('Science Fiction'), 'Sci-Fi');
      expect(normalizePanelGenre('Sci-Fi'), 'Sci-Fi');
      expect(normalizePanelGenre('Film-Noir'), 'Film-Noir');
      expect(normalizePanelGenre('Unknown Genre'), isNull);
    });
  });

  group('pickRandomPanelTitle bigger pool (v3.0.4 item 5, B8/B9)', () {
    List<Movie> movies(int n, {int matchAt = -1}) => [
          for (var i = 0; i < n; i++)
            Movie(
              name: 'Movie $i',
              group: 'أفلام',
              logo: '',
              url: '',
              streamId: 1000 + i,
            ),
        ];

    test('rare genre found late in a 40-candidate pool', () async {
      final candidates = movies(40);
      final genres = {
        for (var i = 0; i < 40; i++)
          1000 + i: i == 30 ? 'History, Drama' : 'Action',
      };
      // Default maxTries is 40: the History title at index 30 is
      // examined (with the old limit of 8 it never would be).
      final pick = await pickRandomPanelTitle<Movie>(
        candidates: candidates,
        idOf: movieKey,
        genre: 'History',
        genreOf: (m) async => genres[m.streamId],
        recentIds: <Object>{},
      );
      expect(pick?.streamId, 1030);
    });

    test('genre branch skips recentIds', () async {
      final candidates = movies(3);
      final recent = <Object>{1000, 1001};
      final pick = await pickRandomPanelTitle<Movie>(
        candidates: candidates,
        idOf: movieKey,
        genre: 'Action',
        genreOf: (_) async => 'Action',
        recentIds: recent,
      );
      expect(pick?.streamId, 1002);
      expect(recent, {1000, 1001, 1002});
    });

    test('genre branch clears recentIds and retries when exhausted',
        () async {
      final candidates = movies(3);
      final recent = <Object>{1000, 1001, 1002};
      final pick = await pickRandomPanelTitle<Movie>(
        candidates: candidates,
        idOf: movieKey,
        genre: 'Action',
        genreOf: (_) async => 'Action',
        recentIds: recent,
      );
      // One title picked after the clear; the set holds only it.
      expect(pick, isNotNull);
      expect(recent, {pick!.streamId});
    });

    test('no match at all returns null', () async {
      final candidates = movies(5);
      final recent = <Object>{1000};
      final pick = await pickRandomPanelTitle<Movie>(
        candidates: candidates,
        idOf: movieKey,
        genre: 'War',
        genreOf: (_) async => 'Action',
        recentIds: recent,
      );
      expect(pick, isNull);
    });
  });

  group('random pool defaults (v3.0.4 item 5, B8)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v304_random_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
      final batch = db.raw.batch();
      for (var i = 0; i < 45; i++) {
        batch.insert('vods', {
          'stream_id': 2000 + i,
          'name': 'Movie $i',
          'cover': '',
          'rating': 7.0,
          'year': 2020,
          'added': 1700000000,
          'category_id': '20',
          'container_extension': 'mp4',
          'url': '',
        });
        batch.insert('series', {
          'series_id': 3000 + i,
          'name': 'Series $i',
          'cover': '',
          'rating': 7.0,
          'year': 2020,
          'added': 1700000000,
          'category_id': '30',
        });
      }
      await batch.commit(noResult: true);
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('randomVods / randomSeries default to 40 candidates',
        () async {
      expect((await db.randomVods()).length, 40);
      expect((await db.randomSeries()).length, 40);
      expect((await db.randomVods(limit: 3)).length, 3);
    });
  });
}
