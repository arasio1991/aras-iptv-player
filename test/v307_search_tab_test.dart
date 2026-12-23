import 'dart:io';

import 'package:aras_iptv/db.dart';
import 'package:aras_iptv/db_library.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/screens/home_screen.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v3.0.7 — comprehensive Search tab caps.
///
/// v3.0.6 fixed the grid tabs but left the Search tab capped twice:
/// (1) [AppDatabase.searchVods]/[searchSeries] default LIMIT 100
/// truncated broad queries, and (2) [_SearchTabState] capped the
/// DISPLAY at 12 rows total with movies looped first, so 12+
/// matching movies crowded out every series row (the user-proven
/// "house" case: series rows could show zero even when Dr House
/// matched). The count line also showed displayed rows, not true
/// matches. All local fixtures, NO live panel requests.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('Search tab SQL caps (v3.0.7)', () {
    late Directory tmp;
    late AppDatabase db;
    late DbLibrary lib;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v307_search_');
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
        'kind': 'vod',
        'category_id': '1',
        'name': 'Movies',
        'genre': '',
      });
      batch.insert('categories', {
        'kind': 'series',
        'category_id': '1',
        'name': 'Series',
        'genre': '',
      });
      // 150 movies matching 'house': above the old 100 cap.
      for (var i = 0; i < 150; i++) {
        batch.insert('vods', {
          'stream_id': 2000 + i,
          'name': 'House Movie $i',
          'cover': '',
          'rating': 5.0,
          'added': 1700000000,
          'url': '',
          'category_id': '1',
          'year': 2020,
          'genre': '',
        });
      }
      for (var i = 0; i < 5; i++) {
        batch.insert('series', {
          'series_id': 3000 + i,
          'name': 'House Show $i',
          'cover': '',
          'rating': 5.0,
          'year': 2020,
          'added': 1700000000,
          'category_id': '1',
          'genre': '',
        });
      }
      batch.insert('vods', {
        'stream_id': 9999,
        'name': 'Unrelated Film',
        'cover': '',
        'rating': 5.0,
        'added': 1700000000,
        'url': '',
        'category_id': '1',
        'year': 2020,
        'genre': '',
      });
      batch.insert('series', {
        'series_id': 9999,
        'name': 'Unrelated Show',
        'cover': '',
        'rating': 5.0,
        'year': 2020,
        'added': 1700000000,
        'category_id': '1',
        'genre': '',
      });
      await batch.commit(noResult: true);
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('default limit stays 100 for existing callers', () async {
      expect((await db.searchVods('house')).length, 100);
      expect((await db.searchSeries('house')).length, 5);
      expect((await lib.searchMovies('house')).length, 100);
      expect((await lib.searchSeries('house')).length, 5);
    });

    test('limit null removes the cap entirely', () async {
      expect((await db.searchVods('house', limit: null)).length, 150);
      expect((await db.searchSeries('house', limit: null)).length, 5);
      expect((await lib.searchMovies('house', limit: null)).length, 150);
      expect((await lib.searchSeries('house', limit: null)).length, 5);
    });

    test('search is case-insensitive and LIKE wildcards stay escaped',
        () async {
      expect((await db.searchVods('HOUSE', limit: null)).length, 150);
      // '%' is escaped, so it matches literally — no title contains
      // a literal '%', so an unescaped wildcard would be the only
      // way to return rows here.
      expect((await db.searchVods('House%', limit: null)).length, 0);
      expect((await db.searchVods('')).length, 0);
    });
  });

  group('SearchTab sections (v3.0.7 widget)', () {
    late LazyLibrary lib;

    LazyLibrary buildLibrary() {
      final library = LazyLibrary(
        service: XtreamService(),
        source: const XtreamAccount(
          server: 'http://panel.test:2082',
          username: 'u',
          password: 'p',
        ),
      );
      library.vodCategories = [
        LazyCategory(
          kind: CategoryKind.vod,
          category: const XtreamCategory(id: '1', name: 'Movies'),
          movies: [
            for (var i = 0; i < 15; i++)
              Movie(
                name: 'House Film $i',
                group: 'Movies',
                logo: '',
                url: '',
                rating: i < 3 ? 9.5 : 5.0,
              ),
            const Movie(
              name: 'Unrelated Film',
              group: 'Movies',
              logo: '',
              url: '',
              rating: 5.0,
            ),
          ],
        ),
      ];
      library.seriesCategories = [
        LazyCategory(
          kind: CategoryKind.series,
          category: const XtreamCategory(id: '1', name: 'Series'),
          series: [
            for (var i = 0; i < 3; i++)
              SeriesItem(
                name: 'House Show $i',
                group: 'Series',
                logo: '',
                episodes: const [],
                rating: 5.0,
              ),
            const SeriesItem(
              name: 'Unrelated Show',
              group: 'Series',
              logo: '',
              episodes: [],
              rating: 5.0,
            ),
          ],
        ),
      ];
      return library;
    }

    Future<void> pumpSearchTab(WidgetTester tester) async {
      lib = buildLibrary();
      // Tall viewport: the result list is lazy, so off-screen rows
      // are not built — give every row room so the assertions see
      // the full sectioned list, not just the visible window.
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SearchTab(
              library: lib,
              onOpenMovie: (_) {},
              onOpenSeries: (_) {},
              morphHamburger: false,
              onMorphTap: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> searchFor(WidgetTester tester, String query) async {
      await tester.enterText(find.byType(TextField).first, query);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
    }

    testWidgets('15 matching movies no longer crowd out series rows',
        (tester) async {
      await pumpSearchTab(tester);
      await searchFor(tester, 'house');
      // All three series rows are visible despite 15 movie matches.
      expect(find.text('House Show 0'), findsOneWidget);
      expect(find.text('House Show 2'), findsOneWidget);
      // Separate sections with per-section counts, and a true
      // total count (15 + 3), not the old capped 12.
      expect(find.text('الأفلام (15)'), findsOneWidget);
      expect(find.text('المسلسلات (3)'), findsOneWidget);
      expect(find.text('18 نتيجة'), findsOneWidget);
      // Non-matches stay filtered out.
      expect(find.text('Unrelated Film'), findsNothing);
      expect(find.text('Unrelated Show'), findsNothing);
    });

    testWidgets('type chip restricts to series only', (tester) async {
      await pumpSearchTab(tester);
      await searchFor(tester, 'house');
      await tester.tap(find.text('مسلسلات'));
      await tester.pumpAndSettle();
      expect(find.text('House Film 0'), findsNothing);
      expect(find.text('House Show 1'), findsOneWidget);
      expect(find.text('3 نتيجة'), findsOneWidget);
    });

    testWidgets('rating chip still filters after the uncapping',
        (tester) async {
      await pumpSearchTab(tester);
      await searchFor(tester, 'house');
      await tester.tap(find.text('★ 9+'));
      await tester.pumpAndSettle();
      // Only the three 9.5-rated movies survive; series are gone.
      expect(find.text('3 نتيجة'), findsOneWidget);
      expect(find.text('House Film 0'), findsOneWidget);
      expect(find.text('House Film 3'), findsNothing);
      expect(find.text('House Show 0'), findsNothing);
    });
  });
}
