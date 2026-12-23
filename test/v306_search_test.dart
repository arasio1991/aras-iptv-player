import 'dart:io';

import 'package:aras_iptv/db.dart';
import 'package:aras_iptv/db_library.dart';
import 'package:aras_iptv/filters.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v3.0.6 (B2/B3) — SQL full-DB grid filter path.
///
/// Regression: the old grid tabs filtered the top-500 subset
/// ([AppDatabase.allSeries]/[allVods], rating DESC, added DESC)
/// in memory, so an old unrated title was invisible to grid
/// search even though it sat in the library — the user-proven
/// "house" case (only "House of Guinness" matched, "House" did
/// not). The new [DbLibrary.filterSeries]/[filterVods] path
/// queries the WHOLE table, so the count it yields is the true
/// match count. All local fixtures, NO live panel requests.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('full-DB grid filter (v3.0.6 B2/B3)', () {
    late Directory tmp;
    late AppDatabase db;
    late DbLibrary lib;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v306_filter_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
      lib = DbLibrary(
        account: const XtreamAccount(
          server: 'http://panel.test:2082',
          username: 'u',
          password: 'p',
        ),
        service: XtreamService(),
      );
      lib.db = db;

      final batch = db.raw.batch();
      batch.insert('categories', {
        'kind': 'series',
        'category_id': '1',
        'name': 'General',
        'genre': '',
      });
      batch.insert('categories', {
        'kind': 'series',
        'category_id': '2',
        'name': 'Action',
        'genre': 'action',
      });
      // 600 top-rated fillers: they occupy the entire old
      // top-500 window (rating 9.9, recent).
      for (var i = 0; i < 600; i++) {
        batch.insert('series', {
          'series_id': 1000 + i,
          'name': 'Filler Show $i',
          'cover': '',
          'rating': 9.9,
          'year': 2020,
          'added': 1700000000,
          'category_id': '1',
          'genre': '',
        });
      }
      batch.insert('series', {
        'series_id': 7001,
        'name': 'House of Guinness',
        'cover': '',
        'rating': 8.5,
        'year': 2025,
        'added': 1750000000,
        'category_id': '1',
        'genre': 'Drama',
      });
      batch.insert('series', {
        'series_id': 7002,
        'name': 'House',
        'cover': '',
        'rating': 0,
        'year': 2004,
        'added': 1100000000,
        'category_id': '1',
        'genre': 'Drama',
      });
      batch.insert('series', {
        'series_id': 7003,
        'name': 'Science House',
        'cover': '',
        'rating': 5.0,
        'year': 2010,
        'added': 1300000000,
        'category_id': '1',
        'genre': 'Science Fiction',
      });
      batch.insert('series', {
        'series_id': 7004,
        'name': 'Arabic Action House',
        'cover': '',
        'rating': 5.0,
        'year': 2015,
        'added': 1400000000,
        'category_id': '1',
        'genre': 'أكشن',
      });
      batch.insert('series', {
        'series_id': 7005,
        'name': 'Category Action Show',
        'cover': '',
        'rating': 5.0,
        'year': 2018,
        'added': 1450000000,
        'category_id': '2',
        'genre': '',
      });
      batch.insert('vods', {
        'stream_id': 8001,
        'name': 'House Movie (2020)',
        'cover': '',
        'rating': 0,
        'year': 2020,
        'added': 1600000000,
        'category_id': '1',
        'container_extension': 'mp4',
        'url': '',
      });
      await batch.commit(noResult: true);
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('regression: old top-500 window hides House, new path finds it',
        () async {
      final oldWindow = await db.allSeries();
      expect(oldWindow.length, 500);
      expect(oldWindow.map((s) => s.name), isNot(contains('House')));

      final found = await lib.filterSeries(
        const TabFilter(query: 'house'),
      );
      // True match count (honest count line input): every title
      // whose name contains "house", not just the top-500 slice.
      expect(
        found.map((s) => s.name),
        containsAll([
          'House of Guinness',
          'House',
          'Science House',
          'Arabic Action House',
        ]),
      );
      expect(found.length, 4);
    });

    test('text match is case-insensitive', () async {
      final found = await lib.filterSeries(
        const TabFilter(query: 'HOUSE'),
      );
      expect(found.length, 4);
      expect(found.map((s) => s.name), contains('House'));
    });

    test('LIKE wildcards in the query are escaped, not patterns',
        () async {
      final found = await lib.filterSeries(
        const TabFilter(query: '%'),
      );
      expect(found, isEmpty);
    });

    test('rating threshold uses the panel rating', () async {
      final found = await lib.filterSeries(
        const TabFilter(query: 'house', rating: RatingFilter.eightPlus),
      );
      expect(found.map((s) => s.name), ['House of Guinness']);
    });

    test('year filter uses the stored title-derived year', () async {
      final found = await lib.filterSeries(
        const TabFilter(query: 'house', year: 2004),
      );
      expect(found.map((s) => s.name), ['House']);
    });

    test('genre chip: panel genre alias Science Fiction -> Sci-Fi',
        () async {
      final found = await lib.filterSeries(
        const TabFilter(query: 'house', genre: 'Sci-Fi'),
      );
      expect(found.map((s) => s.name), ['Science House']);
    });

    test('genre chip: panel genre primary + category fallback', () async {
      final found = await lib.filterSeries(
        const TabFilter(genre: 'Action'),
      );
      // Panel alias 'أكشن' -> Action, plus the title with no
      // panel genre whose category name classifies as Action.
      expect(
        found.map((s) => s.name),
        containsAll(['Arabic Action House', 'Category Action Show']),
      );
      expect(found.map((s) => s.name), isNot(contains('House')));
    });

    test('combined text + year filter', () async {
      final found = await lib.filterSeries(
        const TabFilter(query: 'house', year: 2025),
      );
      expect(found.map((s) => s.name), ['House of Guinness']);
    });

    test('empty filter returns the whole catalog, rating-first',
        () async {
      final found = await lib.filterSeries(const TabFilter());
      expect(found.length, 605);
      expect(found.first.rating, 9.9);
      expect(found.map((s) => s.name), contains('House'));
    });

    test('movies path: old unrated title found by text', () async {
      final found = await lib.filterVods(
        const TabFilter(query: 'house'),
      );
      expect(found.map((m) => m.name), ['House Movie (2020)']);
    });

    test('M3U fallback: in-memory tabFilterMatches unchanged', () {
      // The M3U path still filters a loaded list in memory; its
      // semantics must not change (it never had a DB).
      expect(
        tabFilterMatches(
          const TabFilter(query: 'house'),
          name: 'House',
          group: 'General',
          panelRating: 0,
        ),
        isTrue,
      );
      expect(
        tabFilterMatches(
          const TabFilter(query: 'house', rating: RatingFilter.eightPlus),
          name: 'House',
          group: 'General',
          panelRating: 0,
        ),
        isFalse,
      );
      // Genre fallback via category name (no panel genre passed).
      expect(
        tabFilterMatches(
          const TabFilter(genre: 'Action'),
          name: 'Some Show',
          group: 'Action',
          panelRating: 5,
        ),
        isTrue,
      );
    });
  });
}
