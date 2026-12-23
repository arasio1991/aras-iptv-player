import 'dart:io';

import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/screens/home_screen.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// v3.0.4 home-screen tests — year dropdown (item 1) and
/// double-back-to-exit (item 2). All local fixtures, NO live panel
/// requests, NO FFI: the shell tests use the M3U path (the Xtream/DB
/// path is the same widgets, and FFI inside a testWidgets FakeAsync
/// zone hangs, per the v3.0.1 Fix 3d note).
///
/// - Double-back: back on a non-home tab returns to Home; back with
///   the drawer open closes the drawer; on the home root the first
///   back shows the "اضغط مرة أخرى للخروج" hint and only a second
///   press within 2 s calls SystemNavigator.pop.
/// - Year dropdown: [MoviesTab] uses the shell's full-DB
///   [allYears] list instead of years parsed from the loaded
///   (top-500) titles, and falls back to the parsed years when no
///   full list is given (M3U / before the shell loads it).
void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('aras_iptv_v304_home_');
    // Secure storage (SettingsStore / CredStorage): empty store.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        switch (call.method) {
          case 'read':
            return null;
          case 'readAll':
            return <String, String>{};
          case 'containsKey':
            return false;
          default:
            return null;
        }
      },
    );
    // Path provider (M3U playlist cache dir).
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async {
        if (call.method == 'getApplicationDocumentsDirectory' ||
            call.method == 'getTemporaryDirectory') {
          return tempDir.path;
        }
        return null;
      },
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  /// Pumps the real [HomeScreen] on the M3U path. The shell (bottom
  /// nav, drawer, PopScope) renders on the first frame — that is all
  /// these tests need. Do NOT wait for the error view: the M3U load
  /// never resolves under FakeAsync (the download's 60 s HTTP
  /// timeout timer), so the load stays pending no matter how long
  /// we pump; on a real device the same failure shows the error
  /// view immediately.
  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: HomeScreen(
          account: M3uAccount(url: 'http://127.0.0.1:1/playlist.m3u'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // The PopScope wraps this Scaffold (its generic type argument
    // makes find.byType(PopScope) unreliable — the behaviour tests
    // below exercise it instead via handlePopRoute).
    expect(find.byType(Scaffold), findsOneWidget);
  }

  Future<void> pressBack(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  group('double-back-to-exit (v3.0.4 item 2)', () {
    testWidgets('back on a non-home tab returns to Home, no exit hint',
        (tester) async {
      await pumpHome(tester);

      // .first: 'الأفلام' also exists as a drawer item (built
      // offstage even while the drawer is closed); the bottom-nav
      // copy comes first in tree order.
      await tester.tap(find.text('الأفلام').first);
      await tester.pump();
      await pressBack(tester);

      // Tab-first: back to Home, no exit hint yet.
      expect(find.text('اضغط مرة أخرى للخروج'), findsNothing);

      // A second back now IS on the home root, so the hint shows —
      // proving the first back really reset the tab.
      await pressBack(tester);
      expect(find.text('اضغط مرة أخرى للخروج'), findsOneWidget);
    });

    testWidgets('back with the drawer open closes the drawer',
        (tester) async {
      await pumpHome(tester);

      final scaffoldState =
          tester.state<ScaffoldState>(find.byType(Scaffold));
      scaffoldState.openEndDrawer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(scaffoldState.isEndDrawerOpen, isTrue);
      expect(find.text('الإعدادات'), findsOneWidget);

      await pressBack(tester);

      expect(scaffoldState.isEndDrawerOpen, isFalse);
      expect(find.text('اضغط مرة أخرى للخروج'), findsNothing);
    });

    testWidgets('first back on Home hints, second back exits',
        (tester) async {
      await pumpHome(tester);

      final platformCalls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        platformCalls.add(call.method);
        return null;
      });

      await pressBack(tester);
      expect(find.text('اضغط مرة أخرى للخروج'), findsOneWidget);
      expect(platformCalls, isNot(contains('SystemNavigator.pop')));

      await pressBack(tester);
      expect(platformCalls, contains('SystemNavigator.pop'));
    });
  });

  group('year dropdown (v3.0.4 item 1)', () {
    const inception = Movie(
      name: 'Inception (2010)',
      group: 'أفلام أكشن',
      logo: '',
      url: 'http://test:8080/demo/demo/201.mkv',
      rating: 8.8,
      added: 1700000000,
      streamId: 201,
      categoryId: '20',
    );
    const oldFilm = Movie(
      name: 'Old Film (1999)',
      group: 'أفلام أكشن',
      logo: '',
      url: 'http://test:8080/demo/demo/202.mp4',
      rating: 7.5,
      added: 1600000000,
      streamId: 202,
      categoryId: '20',
    );

    LazyLibrary fixtureLibrary() {
      final lib = LazyLibrary(
        service: XtreamService(
          client: MockClient((_) async => http.Response('[]', 200)),
        ),
        source: const M3uAccount(url: 'http://test/playlist.m3u'),
      );
      lib.vodCategories = [
        LazyCategory(
          kind: CategoryKind.vod,
          category: const XtreamCategory(id: '20', name: 'أفلام أكشن'),
          state: CategoryLoadState.loaded,
          movies: [inception, oldFilm],
        ),
      ];
      lib.listsLoaded = true;
      return lib;
    }

    Future<List<int?>> pumpMoviesTab(
      WidgetTester tester, {
      List<int> allYears = const [],
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MoviesTab(
              library: fixtureLibrary(),
              onOpenMovie: (_) {},
              morphHamburger: false,
              onMorphTap: () {},
              allYears: allYears,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      final dropdown =
          tester.widget<DropdownButton<int>>(find.byType(DropdownButton<int>));
      return [for (final item in dropdown.items!) item.value];
    }

    testWidgets('uses the full-DB list, not the loaded titles',
        (tester) async {
      // The loaded titles only know 2010 and 1999; the full-DB
      // list also has 2024 — it must appear in the dropdown.
      final years = await pumpMoviesTab(
        tester,
        allYears: const [2024, 2010, 1999],
      );
      expect(years, containsAll([0, 2024, 2010, 1999]));
    });

    testWidgets('falls back to parsed years when no full list is given',
        (tester) async {
      final years = await pumpMoviesTab(tester);
      expect(years, containsAll([0, 2010, 1999]));
      expect(years, isNot(contains(2024)));
    });
  });
}
