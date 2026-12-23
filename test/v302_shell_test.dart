import 'dart:math';

import 'package:aras_iptv/filters.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/random_pick.dart';
import 'package:aras_iptv/screens/home_screen.dart';
import 'package:aras_iptv/widgets/channel_panel.dart';
import 'package:aras_iptv/widgets/v3_widgets.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// v3.0.2 shell tests — items 1, 3, 5. All local fixtures, NO
/// live-network calls, NO FFI: the widget tests use the M3U path
/// ([LazyLibrary] built in memory — the Xtream/DB path is the same
/// widgets, and FFI work inside a testWidgets (FakeAsync) zone
/// hangs, per the v3.0.1 Fix 3d note).
///
/// - Item 1: every tab's search-results scrollable pads by
///   MediaQuery viewInsets.bottom (keyboard overlay, shell resize
///   disabled), so the last row scrolls above the open keyboard.
/// - Item 3: the SAME MorphButton (gear → hamburger, 0.45 s) sits
///   beside the search box on Search / Movies / Series / Channels,
///   with the shell's tap targets (gear → Settings, hamburger →
///   drawer).
/// - Item 5: the pure random picker (different titles, genre
///   filter, recent-id exclusion) + the "ملل" button on Home /
///   Movies / Series / Channels + the genre-sheet flow.
void main() {
  // --- Fixture library (M3U path, in memory) ----------------------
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
  const breakingBad = SeriesItem(
    name: 'Breaking Bad (2008)',
    group: 'مسلسلات دراما',
    logo: '',
    seriesId: '301',
    episodes: [],
    rating: 9.5,
    added: 1500000000,
    categoryId: '30',
  );
  const mbc1 = Channel(
    name: 'MBC 1 HD',
    group: 'قنوات عربية',
    logo: '',
    url: 'http://test:8080/demo/demo/101.ts',
    streamId: 101,
    categoryId: '10',
  );
  const mbc2 = Channel(
    name: 'MBC 2',
    group: 'قنوات عربية',
    logo: '',
    url: 'http://test:8080/demo/demo/102.ts',
    streamId: 102,
    categoryId: '10',
  );

  LazyLibrary fixtureLibrary() {
    final lib = LazyLibrary(
      service: XtreamService(
        client: MockClient((_) async => http.Response('[]', 200)),
      ),
      source: const M3uAccount(url: 'http://test/playlist.m3u'),
    );
    lib.liveCategories = [
      LazyCategory(
        kind: CategoryKind.live,
        category: const XtreamCategory(id: '10', name: 'قنوات عربية'),
        state: CategoryLoadState.loaded,
        channels: [mbc1, mbc2],
      ),
    ];
    lib.vodCategories = [
      LazyCategory(
        kind: CategoryKind.vod,
        category: const XtreamCategory(id: '20', name: 'أفلام أكشن'),
        state: CategoryLoadState.loaded,
        movies: [inception, oldFilm],
      ),
    ];
    lib.seriesCategories = [
      LazyCategory(
        kind: CategoryKind.series,
        category: const XtreamCategory(id: '30', name: 'مسلسلات دراما'),
        state: CategoryLoadState.loaded,
        series: [breakingBad],
      ),
    ];
    lib.listsLoaded = true;
    return lib;
  }

  /// Pumps [child] with a 300 px keyboard open (viewInsets.bottom)
  /// and the shell's 96 px bottom-nav clearance, then settles the
  /// tabs' async in-memory loads (bounded pumps, no FFI). The
  /// Scaffold mirrors the real shell (resize disabled, so the
  /// keyboard overlays instead of resizing the body) and provides
  /// the Material ancestor the search TextField requires.
  Future<void> pumpTab(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          resizeToAvoidBottomInset: false,
          body: MediaQuery(
            data: const MediaQueryData(
              size: Size(800, 600),
              viewInsets: EdgeInsets.only(bottom: 300),
            ),
            child: child,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
  }

  /// The bottom padding the v3.0.1 fix-5 rule produces with a
  /// 300 px keyboard open: 96 (nav clearance) + 0 (test safe-area)
  /// + 300 (viewInsets.bottom).
  const keyboardBottomPad = 96.0 + 300.0;

  EdgeInsets resolvePadding(EdgeInsetsGeometry? padding) =>
      padding?.resolve(TextDirection.ltr) ?? EdgeInsets.zero;

  // --- Item 5: pure random picker ----------------------------------
  group('pickRandom (v3.0.2 item 5)', () {
    test('returns different titles across calls (truly random)', () {
      final seen = <int>{};
      final rng = Random(7);
      for (var i = 0; i < 30; i++) {
        seen.add(pickRandom([1, 2, 3, 4, 5], idOf: (v) => v, random: rng)!);
      }
      expect(seen.length, greaterThan(1));
      expect(seen, everyElement(isIn([1, 2, 3, 4, 5])));
    });

    test('excludes recent ids, returns null when all are excluded', () {
      expect(
        pickRandom([1, 2, 3], idOf: (v) => v, recentIds: {1, 2}),
        3,
      );
      expect(
        pickRandom([1, 2, 3], idOf: (v) => v, recentIds: {1, 2, 3}),
        isNull,
      );
      expect(pickRandom(<int>[], idOf: (v) => v), isNull);
    });

    test('pickRandomSession never repeats until the pool is exhausted',
        () {
      final recent = <Object>{};
      final rng = Random(11);
      final picked = <int>{};
      for (var i = 0; i < 3; i++) {
        picked.add(pickRandomSession(
          [1, 2, 3],
          idOf: (v) => v,
          recentIds: recent,
          random: rng,
        )!);
      }
      expect(picked, {1, 2, 3});
      expect(recent, {1, 2, 3});
      // Pool exhausted: the set resets and the next pick is valid.
      final again = pickRandomSession(
        [1, 2, 3],
        idOf: (v) => v,
        recentIds: recent,
        random: rng,
      );
      expect(again, isIn([1, 2, 3]));
      expect(recent.length, 1);
    });

    test('moviesOfGenre respects the English genre filter', () {
      const drama = Movie(
        name: 'Drama Film (2020)',
        group: 'مسلسلات دراما',
        logo: '',
        url: '',
        rating: 8,
        added: 0,
        streamId: 1,
        categoryId: '30',
      );
      const unclassified = Movie(
        name: 'Weird Film (2020)',
        group: 'قنوات عربية',
        logo: '',
        url: '',
        rating: 8,
        added: 0,
        streamId: 2,
        categoryId: '10',
      );
      expect(moviesOfGenre([inception, oldFilm, drama], 'Action'),
          [inception, oldFilm]);
      expect(moviesOfGenre([inception, oldFilm, drama], 'Drama'), [drama]);
      // Unclassified groups never match any chip.
      expect(moviesOfGenre([unclassified], 'Action'), isEmpty);
      expect(moviesOfGenre([unclassified], 'Drama'), isEmpty);
    });

    test('seriesOfGenre respects the English genre filter', () {
      expect(seriesOfGenre([breakingBad], 'Drama'), [breakingBad]);
      expect(seriesOfGenre([breakingBad], 'Action'), isEmpty);
    });

    test('movie/series/channel keys prefer the panel id', () {
      expect(movieKey(inception), 201);
      expect(seriesKey(breakingBad), '301');
      expect(channelKey(mbc1), 101);
      const noId = Movie(
        name: 'No Id (2020)',
        group: 'أفلام أكشن',
        logo: '',
        url: '',
        rating: 0,
        added: 0,
        streamId: 0,
        categoryId: '',
      );
      expect(movieKey(noId), 'No Id (2020)');
    });
  });

  group('randomSheetGenres (v3.0.2 item 5)', () {
    test('22 English genres (23-chip list minus All), no All', () {
      expect(imdbGenres.length, 23); // 'All' + 22 genres
      expect(randomSheetGenres.length, 22);
      expect(randomSheetGenres, isNot(contains('All')));
      expect(randomSheetGenres, containsAll(['Action', 'Drama', 'Sci-Fi']));
      // English only — no Arabic letters anywhere.
      expect(
        randomSheetGenres.join().contains(RegExp(r'[\u0600-\u06FF]')),
        isFalse,
      );
    });
  });

  // --- Item 1: keyboard padding on every tab -----------------------
  group('keyboard viewInsets padding (v3.0.3 item 1)', () {
    testWidgets('Home search list clears the 300 px keyboard',
        (tester) async {
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        HomeTab(
          library: lib,
          onNavigate: (_) {},
          onPlay: (_) {},
          onOpenSeries: (_) {},
          onOpenMovie: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
          onOpenContinue: () {},
        ),
      );
      // The bottom spacer sliver: 96 + safe-area + viewInsets.
      // It is built lazily at the very end of the scroll view, so
      // scroll to the bottom first (cache extent would not reach
      // it past the hero + rails on a 600 px viewport).
      await tester.drag(
        find.byType(CustomScrollView),
        const Offset(0, -3000),
      );
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == keyboardBottomPad,
        ),
        findsOneWidget,
      );
    });

    testWidgets('Search results list clears the 300 px keyboard',
        (tester) async {
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        SearchTab(
          library: lib,
          onOpenMovie: (_) {},
          onOpenSeries: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      // v3.0.3 — the ListView no longer carries the keyboard inset;
      // the trailing V3KeyboardBottomSpacer owns it (the results
      // list is the last ListView in the tab).
      await tester.drag(
        find.byType(ListView).last,
        const Offset(0, -3000),
      );
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == keyboardBottomPad,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate((w) =>
            w is ListView &&
            resolvePadding(w.padding).bottom == keyboardBottomPad),
        findsNothing,
      );
    });

    testWidgets('Movies grid clears the 300 px keyboard',
        (tester) async {
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        MoviesTab(
          library: lib,
          onOpenMovie: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      // v3.0.3 — the GridView no longer carries the keyboard inset;
      // the trailing spacer cell owns it.
      await tester.drag(
        find.byType(GridView),
        const Offset(0, -3000),
      );
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == keyboardBottomPad,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate((w) =>
            w is GridView &&
            resolvePadding(w.padding).bottom == keyboardBottomPad),
        findsNothing,
      );
    });

    testWidgets('Series grid clears the 300 px keyboard',
        (tester) async {
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        SeriesTab(
          library: lib,
          onOpenSeries: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      // v3.0.3 — same as Movies: trailing spacer cell owns the
      // keyboard clearance, the GridView does not.
      await tester.drag(
        find.byType(GridView),
        const Offset(0, -3000),
      );
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == keyboardBottomPad,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate((w) =>
            w is GridView &&
            resolvePadding(w.padding).bottom == keyboardBottomPad),
        findsNothing,
      );
    });

    testWidgets('Channels group list clears the 300 px keyboard',
        (tester) async {
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        LiveTab(
          library: lib,
          onPlay: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      // v3.0.3 — the group ListView no longer carries the keyboard
      // inset; the trailing spacer item owns it.
      await tester.drag(
        find.byType(ListView),
        const Offset(0, -3000),
      );
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == keyboardBottomPad,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate((w) =>
            w is ListView &&
            resolvePadding(w.padding).bottom == keyboardBottomPad),
        findsNothing,
      );
    });
  });

  // --- Item 3: morph button on all search tabs ---------------------
  group('morph button on all search tabs (v3.0.2 item 3)', () {
    testWidgets('Search tab: morph present, gear tap opens Settings',
        (tester) async {
      var tapped = false;
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        SearchTab(
          library: lib,
          onOpenMovie: (_) {},
          onOpenSeries: (_) {},
          morphHamburger: false,
          onMorphTap: () => tapped = true,
        ),
      );
      expect(find.byType(MorphButton), findsOneWidget);
      await tester.tap(find.byType(MorphButton));
      expect(tapped, isTrue);
    });

    testWidgets('Movies tab: morph present in hamburger state',
        (tester) async {
      var tapped = false;
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        MoviesTab(
          library: lib,
          onOpenMovie: (_) {},
          morphHamburger: true,
          onMorphTap: () => tapped = true,
        ),
      );
      expect(find.byType(MorphButton), findsOneWidget);
      await tester.tap(find.byType(MorphButton));
      expect(tapped, isTrue);
    });

    testWidgets('Series tab: morph present, gear tap opens Settings',
        (tester) async {
      var tapped = false;
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        SeriesTab(
          library: lib,
          onOpenSeries: (_) {},
          morphHamburger: false,
          onMorphTap: () => tapped = true,
        ),
      );
      expect(find.byType(MorphButton), findsOneWidget);
      await tester.tap(find.byType(MorphButton));
      expect(tapped, isTrue);
    });

    testWidgets('Channels tab: morph present in hamburger state',
        (tester) async {
      var tapped = false;
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        LiveTab(
          library: lib,
          onPlay: (_) {},
          morphHamburger: true,
          onMorphTap: () => tapped = true,
        ),
      );
      expect(find.byType(MorphButton), findsOneWidget);
      await tester.tap(find.byType(MorphButton));
      expect(tapped, isTrue);
    });

    testWidgets('Home tab: morph present (unchanged)', (tester) async {
      var tapped = false;
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        HomeTab(
          library: lib,
          onNavigate: (_) {},
          onPlay: (_) {},
          onOpenSeries: (_) {},
          onOpenMovie: (_) {},
          morphHamburger: false,
          onMorphTap: () => tapped = true,
          onOpenContinue: () {},
        ),
      );
      expect(find.byType(MorphButton), findsOneWidget);
      await tester.tap(find.byType(MorphButton));
      expect(tapped, isTrue);
    });
  });

  // --- Item 5: "ملل" button + genre sheet --------------------------
  group('"ملل" button (v3.0.2 item 5)', () {
    testWidgets('present on Home, Movies, Series, Channels',
        (tester) async {
      final lib = fixtureLibrary();
      Future<void> pump(Widget tab) async {
        await pumpTab(tester, tab);
        expect(find.text('ملل'), findsOneWidget);
        expect(find.byType(V3RandomButton), findsOneWidget);
      }

      await pump(HomeTab(
        library: lib,
        onNavigate: (_) {},
        onPlay: (_) {},
        onOpenSeries: (_) {},
        onOpenMovie: (_) {},
        morphHamburger: false,
        onMorphTap: () {},
        onOpenContinue: () {},
      ));
      await pump(MoviesTab(
        library: lib,
        onOpenMovie: (_) {},
        morphHamburger: false,
        onMorphTap: () {},
      ));
      await pump(SeriesTab(
        library: lib,
        onOpenSeries: (_) {},
        morphHamburger: false,
        onMorphTap: () {},
      ));
      await pump(LiveTab(
        library: lib,
        onPlay: (_) {},
        morphHamburger: false,
        onMorphTap: () {},
      ));
    });

    testWidgets('NOT on the Search tab (morph only)', (tester) async {
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        SearchTab(
          library: lib,
          onOpenMovie: (_) {},
          onOpenSeries: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      expect(find.text('ملل'), findsNothing);
      expect(find.byType(MorphButton), findsOneWidget);
    });

    testWidgets('genre sheet: pick a genre, "فاجئني" pops it',
        (tester) async {
      String? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () async {
                  picked = await showRandomGenreSheet(context);
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Action'), findsOneWidget);
      expect(find.text('فاجئني'), findsOneWidget);
      // Disabled until a genre is picked.
      final surprise = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('فاجئني'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(surprise.onPressed, isNull);
      await tester.tap(find.text('Action'));
      await tester.pump();
      // The sheet scrolls on short viewports — bring the button
      // into view before tapping it.
      // The sheet scrolls on short viewports — bring the button
      // into view inside the SHEET's scroll view (the tab behind
      // it has its own scrollable, so name it explicitly).
      await tester.scrollUntilVisible(
        find.text('فاجئني'),
        200,
        scrollable: find.descendant(
          of: find.byType(RandomGenreSheet),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('فاجئني'));
      await tester.pumpAndSettle();
      expect(picked, 'Action');
    });

    testWidgets('Movies "ملل" opens a random Action movie',
        (tester) async {
      Movie? opened;
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        MoviesTab(
          library: lib,
          onOpenMovie: (m) => opened = m,
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      await tester.tap(find.text('ملل'));
      await tester.pumpAndSettle();
      // The tab's own genre ChipsRow also has an 'Action' chip —
      // tap the one inside the sheet.
      await tester.tap(
        find.descendant(
          of: find.byType(RandomGenreSheet),
          matching: find.text('Action'),
        ),
      );
      await tester.pump();
      // The sheet scrolls on short viewports — bring the button
      // into view inside the SHEET's scroll view (the tab behind
      // it has its own scrollable, so name it explicitly).
      await tester.scrollUntilVisible(
        find.text('فاجئني'),
        200,
        scrollable: find.descendant(
          of: find.byType(RandomGenreSheet),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('فاجئني'));
      await tester.pumpAndSettle();
      expect(opened, isNotNull);
      expect(opened!.group, 'أفلام أكشن');
      expect(opened!.name, isIn(['Inception (2010)', 'Old Film (1999)']));
    });

    testWidgets('Series "ملل" opens a random Drama series',
        (tester) async {
      SeriesItem? opened;
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        SeriesTab(
          library: lib,
          onOpenSeries: (s) => opened = s,
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      await tester.tap(find.text('ملل'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(RandomGenreSheet),
          matching: find.text('Drama'),
        ),
      );
      await tester.pump();
      // The sheet scrolls on short viewports — bring the button
      // into view inside the SHEET's scroll view (the tab behind
      // it has its own scrollable, so name it explicitly).
      await tester.scrollUntilVisible(
        find.text('فاجئني'),
        200,
        scrollable: find.descendant(
          of: find.byType(RandomGenreSheet),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('فاجئني'));
      await tester.pumpAndSettle();
      expect(opened, breakingBad);
    });

    testWidgets('Home "ملل" opens a random Action movie',
        (tester) async {
      Movie? opened;
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        HomeTab(
          library: lib,
          onNavigate: (_) {},
          onPlay: (_) {},
          onOpenSeries: (_) {},
          onOpenMovie: (m) => opened = m,
          morphHamburger: false,
          onMorphTap: () {},
          onOpenContinue: () {},
        ),
      );
      await tester.tap(find.text('ملل'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(RandomGenreSheet),
          matching: find.text('Action'),
        ),
      );
      await tester.pump();
      // The sheet scrolls on short viewports — bring the button
      // into view inside the SHEET's scroll view (the tab behind
      // it has its own scrollable, so name it explicitly).
      await tester.scrollUntilVisible(
        find.text('فاجئني'),
        200,
        scrollable: find.descendant(
          of: find.byType(RandomGenreSheet),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('فاجئني'));
      await tester.pumpAndSettle();
      expect(opened, isNotNull);
      expect(opened!.name, isIn(['Inception (2010)', 'Old Film (1999)']));
    });

    // v3.0.2 item 4e — Channels "ملل" opens a random channel in
    // the EPG panel (same as tapping its row), NOT the full player.
    testWidgets('Channels "ملل" opens a random channel in the EPG panel',
        (tester) async {
      PlayableItem? played;
      final lib = fixtureLibrary();
      await pumpTab(
        tester,
        LiveTab(
          library: lib,
          onPlay: (item) => played = item,
          morphHamburger: false,
          onMorphTap: () {},
          videoBuilder: (channel, _) => Container(
            alignment: Alignment.center,
            child: Text('VIDEO:${channel.name}'),
          ),
        ),
      );
      await tester.tap(find.text('ملل'));
      await tester.pumpAndSettle();
      expect(played, isNull);
      expect(find.byType(ChannelEpgPanel), findsOneWidget);
      expect(find.textContaining('VIDEO:MBC'), findsOneWidget);
    });
  });
}
