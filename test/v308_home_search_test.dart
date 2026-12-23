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

/// v3.0.8 — home tab search caps.
///
/// v3.0.7 fixed the comprehensive Search tab but left the Home tab
/// search box capped twice: (1) [HomeTabState._runSearch] called
/// [DbLibrary.searchMovies]/[searchSeries] without a limit, so the
/// default LIMIT 100 truncated broad queries, and (2)
/// [_HomeTabState._searchRows] capped the DISPLAY at 8 rows total
/// with movies looped first, so 8+ matching movies crowded out
/// every series row. The header also showed no count at all.
/// All local fixtures, NO live panel requests.
///
/// Test-harness note: the widget tests seed in setUp, NOT in the
/// test body — batch inserts issued from a testWidgets body stall
/// the following pumpWidget in this environment (bisected: same
/// seed in setUp pumps in ~1 s, in the body it never returns),
/// while plain test() bodies are unaffected.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory tmp;
  late AppDatabase db;
  late DbLibrary lib;

  Future<void> openDb() async {
    tmp = await Directory.systemTemp.createTemp('aras_v308_home_');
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
  }

  Future<void> closeDb() async {
    await db.close();
    await tmp.delete(recursive: true);
  }

  Future<void> seed({required int movies, required int series}) async {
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
    for (var i = 0; i < movies; i++) {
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
    for (var i = 0; i < series; i++) {
      batch.insert('series', {
        'series_id': 3000 + i,
        'name': 'House Show $i',
        'cover': '',
        'rating': 7.0,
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
      'rating': 7.0,
      'year': 2020,
      'added': 1700000000,
      'category_id': '1',
      'genre': '',
    });
    await batch.commit(noResult: true);
  }

  group('Home tab search SQL caps (v3.0.8)', () {
    setUp(openDb);
    tearDown(closeDb);

    test('default limit stays 100; limit: null returns all 150',
        () async {
      await seed(movies: 150, series: 0);
      final capped = await lib.searchMovies('house');
      expect(capped.length, 100);
      final all = await lib.searchMovies('house', limit: null);
      expect(all.length, 150);
      final allSeries = await lib.searchSeries('house', limit: null);
      expect(allSeries.length, 0);
    });
  });

  group('Home tab search widget (v3.0.8)', () {
    // M3U path on purpose: the Xtream path runs its queries on
    // sqflite's background isolate, which does not complete under
    // the widget binding's fake time in this environment (bisected:
    // direct isolate queries complete in the body, yet the test
    // never completes afterwards). The SQL uncapping itself is
    // proven by the pure-Dart group above; this group proves the
    // display sections, the removed 8-row cap and the count line
    // on the in-memory path, which shares the same _movieRows /
    // _seriesRows / header code.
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
                name: 'House Movie $i',
                group: 'Movies',
                logo: '',
                url: '',
                rating: 5.0,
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
                rating: 7.0,
              ),
            const SeriesItem(
              name: 'Unrelated Show',
              group: 'Series',
              logo: '',
              episodes: [],
              rating: 7.0,
            ),
          ],
        ),
      ];
      library.listsLoaded = true;
      return library;
    }

    setUp(() {
      lib = buildLibrary();
    });

    // HomeTab never fully settles under pumpAndSettle (the pinned
    // sliver header + carousel keep frames pending — the same
    // reason v302's pumpTab uses bounded pumps), so advance with
    // bounded pumps instead. Enough for _loadHome's async queries
    // and the 300 ms search debounce to land.
    Future<void> pumpHome(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
    }

    Future<void> searchFor(WidgetTester tester, String query) async {
      await tester.enterText(find.byType(TextField).first, query);
      await tester.pump(const Duration(milliseconds: 400));
      await pumpHome(tester);
    }

    Future<void> pumpHomeTab(WidgetTester tester) async {
      // Tall viewport: the result list is lazy (SliverList), so
      // off-screen rows are not built — give every row room.
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeTab(
              library: lib,
              onNavigate: (_) {},
              onPlay: (_) {},
              onOpenSeries: (_) {},
              onOpenMovie: (_) {},
              morphHamburger: false,
              onMorphTap: () {},
              onOpenContinue: () {},
            ),
          ),
        ),
      );
      await pumpHome(tester);
    }

    testWidgets('15 matching movies no longer crowd out series rows',
        (tester) async {
      await pumpHomeTab(tester);
      await searchFor(tester, 'house');
      // All three series rows are visible despite 15 movie matches.
      expect(find.text('House Show 0'), findsOneWidget);
      expect(find.text('House Show 2'), findsOneWidget);
      // Separate sections with per-section counts, and a true
      // total count (15 + 3), not the old capped 8.
      expect(find.text('الأفلام (15)'), findsOneWidget);
      expect(find.text('المسلسلات (3)'), findsOneWidget);
      expect(
        find.text('نتائج البحث عن "house" — 18 نتيجة'),
        findsOneWidget,
      );
      // Non-matches stay filtered out.
      expect(find.text('Unrelated Film'), findsNothing);
      expect(find.text('Unrelated Show'), findsNothing);
    }, timeout: const Timeout(Duration(seconds: 90)));

    testWidgets('empty query clears results', (tester) async {
      await pumpHomeTab(tester);
      await searchFor(tester, 'house');
      expect(find.text('House Show 0'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '');
      await tester.pump(const Duration(milliseconds: 400));
      await pumpHome(tester);
      // The search UI is gone (sections + count line); the home
      // rails may legitimately show the same title again, so assert
      // on the search UI, not on the title itself.
      expect(find.text('الأفلام (15)'), findsNothing);
      expect(find.text('المسلسلات (3)'), findsNothing);
      expect(
        find.text('نتائج البحث عن "house" — 18 نتيجة'),
        findsNothing,
      );
    }, timeout: const Timeout(Duration(seconds: 90)));
  });
}
