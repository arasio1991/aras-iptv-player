import 'package:aras_iptv/netflix_theme.dart';
import 'package:aras_iptv/screens/tv_widgets.dart';
import 'package:aras_iptv/tv_detect.dart';
import 'package:aras_iptv/tv_keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// v3.0.5 Android TV tests — key mapping, grid columns, detection
/// override, and the focusable TV widgets (border on focus, OK
/// activation, left-edge drawer shortcut, sidebar order).
void main() {
  group('tvKeyAction', () {
    test('guide opens search', () {
      expect(tvKeyAction(LogicalKeyboardKey.guide), TvKeyAction.openSearch);
    });

    test('exit and escape exit the app', () {
      expect(tvKeyAction(LogicalKeyboardKey.exit), TvKeyAction.exitApp);
      expect(tvKeyAction(LogicalKeyboardKey.escape), TvKeyAction.exitApp);
    });

    test('media keys map to player actions', () {
      expect(
        tvKeyAction(LogicalKeyboardKey.mediaPlayPause),
        TvKeyAction.togglePlayPause,
      );
      expect(
        tvKeyAction(LogicalKeyboardKey.mediaPlay),
        TvKeyAction.togglePlayPause,
      );
      expect(
        tvKeyAction(LogicalKeyboardKey.mediaRewind),
        TvKeyAction.seekBack,
      );
      expect(
        tvKeyAction(LogicalKeyboardKey.mediaFastForward),
        TvKeyAction.seekForward,
      );
    });

    test('menu and arrows have no direct action (timer / traversal)', () {
      expect(tvKeyAction(LogicalKeyboardKey.contextMenu), TvKeyAction.none);
      expect(tvKeyAction(LogicalKeyboardKey.arrowLeft), TvKeyAction.none);
      expect(tvKeyAction(LogicalKeyboardKey.arrowRight), TvKeyAction.none);
      expect(tvKeyAction(LogicalKeyboardKey.select), TvKeyAction.none);
    });

    test('isTvMenuKey only matches the menu key', () {
      expect(isTvMenuKey(LogicalKeyboardKey.contextMenu), isTrue);
      expect(isTvMenuKey(LogicalKeyboardKey.guide), isFalse);
      expect(isTvMenuKey(LogicalKeyboardKey.select), isFalse);
    });
  });

  group('tvGridColumns', () {
    test('49in 1080p/4K set gets 6 columns', () {
      expect(tvGridColumns(1920), 6);
      expect(tvGridColumns(1700), 6);
    });

    test('720p set gets 5 columns', () {
      expect(tvGridColumns(1699), 5);
      expect(tvGridColumns(1280), 5);
      expect(tvGridColumns(1150), 5);
    });

    test('small widths get 4 columns', () {
      expect(tvGridColumns(1149), 4);
      expect(tvGridColumns(800), 4);
    });
  });

  group('TvDetect', () {
    tearDown(() => TvDetect.testOverride = null);

    test('test override forces the result without a channel', () async {
      TvDetect.testOverride = true;
      expect(await TvDetect.isTelevision(), isTrue);
      TvDetect.testOverride = false;
      expect(await TvDetect.isTelevision(), isFalse);
    });
  });

  group('TvFocusItem', () {
    testWidgets('shows the accent border when focused', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TvFocusItem(
              autofocus: true,
              child: Text('item'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final container = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      final decoration = container.decoration as BoxDecoration;
      expect(decoration.border?.top.color, NetColors.accent);
    });

    testWidgets('OK key activates onTap', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TvFocusItem(
              autofocus: true,
              onTap: () => tapped = true,
              child: const Text('item'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('D-pad LEFT fires onLeftEdge when provided', (tester) async {
      var leftEdge = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TvFocusItem(
              autofocus: true,
              onLeftEdge: () => leftEdge = true,
              child: const Text('item'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(leftEdge, isTrue);
    });

    testWidgets('D-pad LEFT without onLeftEdge does nothing', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TvFocusItem(
              autofocus: true,
              child: Text('item'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      // No crash, no action — the event simply bubbles up.
      expect(find.text('item'), findsOneWidget);
    });
  });

  group('TvPosterCard', () {
    testWidgets('renders name, rating and year', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TvPosterCard(
              name: 'فيلم تجريبي',
              posterUrl: '',
              panelRating: 7.8,
              year: 2020,
              width: 176,
              onTap: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('فيلم تجريبي'), findsOneWidget);
      expect(find.text('★ 7.8 • 2020'), findsOneWidget);
    });
  });

  group('TvSidebar', () {
    testWidgets('renders the 9 items in the phone drawer order',
        (tester) async {
      // TV-sized surface so all 8 rows lay out (a ListView only
      // builds visible rows at the default 800x600 test size).
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TvSidebar(
              activeIndex: 0,
              onNavigate: (_) {},
              onOpenContinue: () {},
              onOpenDownloads: () {},
              onOpenSettings: () {},
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      const order = [
        'الرئيسية',
        'القنوات',
        'الأفلام',
        'المسلسلات',
        'بحث شامل',
        'المفضلة',
        'أكمل المشاهدة',
        'التحميلات',
        'الإعدادات',
      ];
      for (final label in order) {
        expect(find.text(label), findsOneWidget);
      }
      // Order check: each label sits below the previous one.
      var previousTop = -1.0;
      for (final label in order) {
        final top = tester.getTopLeft(find.text(label)).dy;
        expect(top, greaterThan(previousTop));
        previousTop = top;
      }
    });

    testWidgets('tapping an item navigates to its tab', (tester) async {
      int? navigated;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TvSidebar(
              activeIndex: 0,
              onNavigate: (i) => navigated = i,
              onOpenContinue: () {},
              onOpenDownloads: () {},
              onOpenSettings: () {},
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('الأفلام'));
      await tester.pump();
      expect(navigated, 2);
    });
  });
}
