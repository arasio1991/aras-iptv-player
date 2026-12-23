import 'dart:convert';
import 'dart:io';

import 'package:aras_iptv/db.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/panel_detail.dart';
import 'package:aras_iptv/random_pick.dart';
import 'package:aras_iptv/ratings.dart';
import 'package:aras_iptv/screens/home_screen.dart';
import 'package:aras_iptv/screens/player_screen.dart';
import 'package:aras_iptv/widgets/poster.dart';
import 'package:aras_iptv/widgets/v3_widgets.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v3.0.3 tests — items 1, 2, 5, 6, 7, 8. All local fixtures, NO
/// live panel requests, NO real playback:
///
/// - Item 1: the keyboard inset lives ONLY in the leaf
///   [V3KeyboardBottomSpacer] — keyboard frames resize the spacer
///   without rebuilding heavy siblings.
/// - Item 2: [portraitTitleBottom] — the portrait title floats
///   above the raised seek-bar cluster (pure helper; the full
///   PlayerScreen still cannot be pumped here — no libmpv).
/// - Item 5: [pickRandomPanelTitle] rejection sampling over panel
///   genres + the "عشوائي" sheet option + genre string helpers.
/// - Item 6: [PanelDetail] parsing against the real `info`-nested
///   `get_vod_info` / `get_series_info` shapes (PCAP5/PCAP6),
///   [mergePanelOmdb], and the panel-first [RatingsService] flow
///   (panel complete → zero OMDb calls; panel gaps → OMDb fills).
/// - Item 7: the Movies/Series count line (M3U path) + the
///   `panel_details` SQLite round trip and v3 → v4 migration.
/// - Item 8: [posterDecodeSize] — decode at the displayed size.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const account = XtreamAccount(
    server: 'http://test:8080',
    username: 'demo',
    password: 'demo',
  );

  // --- Panel fixtures (modeled on PCAP5/PCAP6) --------------------
  // ipsat.co shape: numeric rating, duration_secs + duration,
  // backdrop as a LIST, movie_image + cover_big.
  const ipsatVodInfoJson = '''
{
  "info": {
    "kinopoisk_url": "https://www.kinopoisk.ru/film/123/",
    "tmdb_id": 27205,
    "name": "Inception (2010)",
    "o_name": "Inception",
    "cover_big": "http://tmdb.imgpictur.link/images/inception.jpg",
    "movie_image": "http://tmdb.imgpictur.link/images/inception.jpg",
    "releaseDate": "2010-07-16",
    "releasedate": "2010-07-16",
    "episode_run_time": "148",
    "youtube_trailer": "https://www.youtube.com/watch?v=YoHD9XEInc0",
    "director": "Christopher Nolan",
    "actors": "Leonardo DiCaprio, Joseph Gordon-Levitt",
    "cast": "Leonardo DiCaprio, Joseph Gordon-Levitt",
    "description": "A thief who steals corporate secrets through dream-sharing technology.",
    "plot": "A thief who steals corporate secrets through dream-sharing technology.",
    "age": "",
    "mpaa_rating": "PG-13",
    "rating_count": "4",
    "country": "USA",
    "genre": "Action, Adventure, Sci-Fi",
    "backdrop_path": ["http://tmdb.imgpictur.link/images/inception_bg.jpg"],
    "duration_secs": 8880,
    "duration": "02:28:00",
    "bitrate": 0,
    "rating": 8.8
  },
  "movie_data": {"stream_id": 201, "name": "Inception (2010)", "added": "1700000000", "category_id": "20", "container_extension": "mkv", "custom_sid": "", "direct_source": ""}
}''';

  // hydra.st shape: rating as a STRING, backdrop as a single
  // STRING, genre joined with " / ".
  const hydraVodInfoJson = '''
{
  "info": {
    "tmdb_id": "603",
    "name": "The Matrix (1999)",
    "cover_big": "http://blockchaincourses.net:80/images/matrix.jpg",
    "movie_image": "http://blockchaincourses.net:80/images/matrix.jpg",
    "releasedate": "1999-03-31",
    "youtube_trailer": "",
    "director": "Lana Wachowski, Lilly Wachowski",
    "cast": "Keanu Reeves, Laurence Fishburne",
    "plot": "A computer hacker learns the truth about his reality.",
    "genre": "Action / Sci-Fi",
    "backdrop": "http://blockchaincourses.net:80/images/matrix_bg.jpg",
    "duration": "02:16:00",
    "rating": "8.7"
  },
  "movie_data": {"stream_id": 202, "name": "The Matrix (1999)", "category_id": "20", "container_extension": "mp4"}
}''';

  // The empty-genre title from the evidence (one title had an empty
  // genre) + a zero panel rating: both must fall back to OMDb.
  const emptyGenreVodInfoJson = '''
{
  "info": {
    "tmdb_id": 0,
    "name": "الشياطين (1977)",
    "movie_image": "http://tmdb.imgpictur.link/images/devils.jpg",
    "releasedate": "1977-01-01",
    "director": "",
    "cast": "",
    "plot": "",
    "genre": "",
    "duration": "",
    "rating": 0
  },
  "movie_data": {"stream_id": 203, "name": "الشياطين (1977)", "category_id": "20", "container_extension": "mp4"}
}''';

  const seriesInfoJson = '''
{
  "info": {
    "name": "Breaking Bad (2008)",
    "cover": "http://tmdb.imgpictur.link/images/bb.jpg",
    "plot": "A chemistry teacher turns to cooking meth.",
    "cast": "Bryan Cranston, Aaron Paul",
    "director": "Vince Gilligan",
    "genre": "Crime, Drama, Thriller",
    "releasedate": "2008-01-20",
    "rating": 9.5,
    "youtube_trailer": "https://www.youtube.com/watch?v=HhesaQXLuRY",
    "backdrop_path": ["http://tmdb.imgpictur.link/images/bb_bg.jpg"],
    "tmdb_id": 1396
  },
  "seasons": [{"air_date": "2008-01-20", "episode_count": 7, "id": 1, "name": "Season 1", "overview": "", "season_number": 1, "cover": "", "cover_big": ""}],
  "episodes": {"1": [{"id": "1", "episode_num": 1, "title": "Pilot", "container_extension": "mp4", "info": {"movie_image": "", "plot": "", "duration_secs": 3480, "duration": "00:58:00", "rating": 8.9, "releasedate": "2008-01-20"}}]}
}''';

  // OMDb stand-in for the fallback test (the mock answers any
  // title with this body; the merge behavior is what is tested).
  const omdbFallbackJson = '''
{"Title":"الشياطين","Year":"1977","Runtime":"120 min","imdbRating":"7.1",
"Plot":"OMDb plot fills the gap.","Director":"OMDb Director",
"Actors":"OMDb Actor","Genre":"Drama","Response":"True"}''';

  MockClient mockPanel({
    required List<http.Request> seen,
    String vodInfoBody = ipsatVodInfoJson,
    String seriesInfoBody = seriesInfoJson,
  }) {
    return MockClient((http.Request req) async {
      seen.add(req);
      final action = req.url.queryParameters['action'] ?? '';
      final body = switch (action) {
        'get_vod_info' => vodInfoBody,
        'get_series_info' => seriesInfoBody,
        _ => '[]',
      };
      return http.Response.bytes(utf8.encode(body), 200);
    });
  }

  MockClient mockOmdb(List<http.Request> seen, String body) {
    return MockClient((http.Request req) async {
      seen.add(req);
      return http.Response.bytes(utf8.encode(body), 200);
    });
  }

  // --- Item 1: keyboard scoping -----------------------------------
  group('V3KeyboardBottomSpacer (v3.0.3 item 1)', () {
    testWidgets('keyboard frames resize the spacer, never the sibling',
        (tester) async {
      // The body is ONE widget instance reused across pumps: when
      // MediaQuery notifies, only its dependents rebuild — the
      // heavy sibling is not a dependent and is not a child of any
      // rebuilt widget, so its build must not run again.
      var heavyBuilds = 0;
      final heavy = Builder(
        builder: (context) {
          heavyBuilds++;
          return const Text('heavy');
        },
      );
      const spacer = V3KeyboardBottomSpacer(base: 96);
      final body = Column(children: [heavy, spacer]);

      Future<void> pumpWithInsets(double insets) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              resizeToAvoidBottomInset: false,
              body: MediaQuery(
                data: MediaQueryData(
                  size: const Size(800, 600),
                  viewInsets: EdgeInsets.only(bottom: insets),
                ),
                child: body,
              ),
            ),
          ),
        );
      }

      await pumpWithInsets(0);
      expect(heavyBuilds, 1);
      expect(
        find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == 96.0,
        ),
        findsOneWidget,
      );

      // Keyboard opens: 96 + 0 (test safe-area) + 300.
      await pumpWithInsets(300);
      expect(heavyBuilds, 1);
      expect(
        find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == 396.0,
        ),
        findsOneWidget,
      );

      // Keyboard half-way (an animation frame): still no rebuild.
      await pumpWithInsets(150);
      expect(heavyBuilds, 1);
      expect(
        find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == 246.0,
        ),
        findsOneWidget,
      );
    });
  });

  // --- Item 2: portrait title offset ------------------------------
  group('portraitTitleBottom (v3.0.3 item 2)', () {
    test('title floats above the raised seek-bar cluster', () {
      // 10 px margin + 76 px cluster + system inset.
      expect(portraitTitleBottom(systemBottomInset: 0), 86.0);
      expect(portraitTitleBottom(systemBottomInset: 20), 106.0);
      expect(portraitTitleBottom(systemBottomInset: 34), 120.0);
    });
  });

  // --- Item 6: panel detail parsing -------------------------------
  group('PanelDetail parsing (v3.0.3 item 6)', () {
    test('ipsat.co shape: every field under info', () {
      final d = PanelDetail.fromVodInfoJson(
        jsonDecode(ipsatVodInfoJson) as Map<String, dynamic>,
      );
      expect(d.genre, 'Action, Adventure, Sci-Fi');
      expect(d.plot, contains('dream-sharing'));
      expect(d.cast, contains('Leonardo DiCaprio'));
      expect(d.director, 'Christopher Nolan');
      expect(d.rating, 8.8);
      expect(d.year, 2010);
      expect(d.runtime, const Duration(seconds: 8880));
      expect(d.trailer, contains('youtube.com'));
      expect(d.poster, contains('inception.jpg'));
      expect(d.backdrop, contains('inception_bg.jpg'));
      expect(d.tmdbId, 27205);
      expect(d.hasAny, isTrue);
    });

    test('hydra.st shape: string rating, string backdrop, " / " genre',
        () {
      final d = PanelDetail.fromVodInfoJson(
        jsonDecode(hydraVodInfoJson) as Map<String, dynamic>,
      );
      expect(d.rating, 8.7);
      expect(d.genre, 'Action / Sci-Fi');
      expect(d.backdrop, contains('matrix_bg.jpg'));
      expect(d.runtime, const Duration(hours: 2, minutes: 16));
      expect(d.tmdbId, 603);
      expect(d.year, 1999);
    });

    test('empty genre + zero rating are kept as missing-data signals',
        () {
      final d = PanelDetail.fromVodInfoJson(
        jsonDecode(emptyGenreVodInfoJson) as Map<String, dynamic>,
      );
      expect(d.genre, isNull);
      expect(d.plot, isNull);
      expect(d.director, isNull);
      expect(d.cast, isNull);
      expect(d.rating, 0.0);
      expect(d.runtime, isNull);
      expect(d.year, 1977);
    });

    test('missing info object yields an empty detail', () {
      final d = PanelDetail.fromVodInfoJson({'movie_data': {}});
      expect(d.hasAny, isFalse);
      expect(d.genre, isNull);
      expect(d.rating, isNull);
      expect(PanelDetail.fromSeriesInfoJson({}).hasAny, isFalse);
    });

    test('backdrop string with a newline takes the first URL', () {
      final d = PanelDetail.fromVodInfoJson({
        'info': {
          'backdrop':
              'http://x/first.jpg\nhttp://x/second.jpg',
        },
      });
      expect(d.backdrop, 'http://x/first.jpg');
    });

    test('duration "MM:SS" parses when duration_secs is absent', () {
      final d = PanelDetail.fromVodInfoJson({
        'info': {'duration': '58:00'},
      });
      expect(d.runtime, const Duration(minutes: 58));
    });

    test('series info: genre/plot/cast from info', () {
      final d = PanelDetail.fromSeriesInfoJson(
        jsonDecode(seriesInfoJson) as Map<String, dynamic>,
      );
      expect(d.genre, 'Crime, Drama, Thriller');
      expect(d.plot, contains('chemistry teacher'));
      expect(d.director, 'Vince Gilligan');
      expect(d.rating, 9.5);
      expect(d.year, 2008);
      expect(d.tmdbId, 1396);
    });

    test('toRow/fromRow round trip preserves every field', () {
      const d = PanelDetail(
        genre: 'Action, Sci-Fi',
        plot: 'plot',
        cast: 'cast',
        director: 'director',
        rating: 8.8,
        year: 2010,
        runtime: Duration(minutes: 148),
        trailer: 'trailer',
        poster: 'poster',
        backdrop: 'backdrop',
        tmdbId: 27205,
      );
      final back = PanelDetail.fromRow(d.toRow());
      expect(back.genre, d.genre);
      expect(back.plot, d.plot);
      expect(back.cast, d.cast);
      expect(back.director, d.director);
      expect(back.rating, d.rating);
      expect(back.year, d.year);
      expect(back.runtime, d.runtime);
      expect(back.trailer, d.trailer);
      expect(back.poster, d.poster);
      expect(back.backdrop, d.backdrop);
      expect(back.tmdbId, d.tmdbId);
    });
  });

  group('mergePanelOmdb (v3.0.3 item 6)', () {
    const omdb = OmdbTitle(
      imdbRating: 8.0,
      runtime: Duration(minutes: 155),
      plot: 'OMDb plot',
      director: 'OMDb director',
      actors: 'OMDb actors',
      genre: 'OMDb genre',
    );

    test('both null -> null', () {
      expect(mergePanelOmdb(null, null), isNull);
    });

    test('panel rating > 0 wins; panel text wins; OMDb fills gaps', () {
      const panel = PanelDetail(
        genre: 'Action, Sci-Fi',
        plot: 'Panel plot',
        rating: 6.26,
      );
      final merged = mergePanelOmdb(panel, omdb)!;
      expect(merged.imdbRating, 6.26);
      expect(merged.plot, 'Panel plot');
      expect(merged.genre, 'Action, Sci-Fi');
      // Panel lacks director/actors/runtime -> OMDb fills them.
      expect(merged.director, 'OMDb director');
      expect(merged.actors, 'OMDb actors');
      expect(merged.runtime, const Duration(minutes: 155));
    });

    test('panel rating 0 falls back to OMDb', () {
      const panel = PanelDetail(rating: 0.0, plot: 'Panel plot');
      final merged = mergePanelOmdb(panel, omdb)!;
      expect(merged.imdbRating, 8.0);
      expect(merged.plot, 'Panel plot');
    });

    test('panel-only (no OMDb) keeps panel values', () {
      const panel = PanelDetail(
        genre: 'Drama',
        rating: 7.5,
        runtime: Duration(minutes: 120),
      );
      final merged = mergePanelOmdb(panel, null)!;
      expect(merged.imdbRating, 7.5);
      expect(merged.genre, 'Drama');
      expect(merged.runtime, const Duration(minutes: 120));
      expect(merged.plot, isNull);
    });
  });

  // --- Item 5: panel genre helpers + rejection sampling -----------
  group('panel genre helpers (v3.0.3 item 5)', () {
    test('splitPanelGenres splits on ", " and " / ", dedupes', () {
      expect(
        splitPanelGenres('History, Drama'),
        ['History', 'Drama'],
      );
      expect(
        splitPanelGenres('Action / Sci-Fi'),
        ['Action', 'Sci-Fi'],
      );
      expect(splitPanelGenres('Action, Action, Drama'), ['Action', 'Drama']);
      expect(splitPanelGenres(''), isEmpty);
      expect(splitPanelGenres(null), isEmpty);
      expect(splitPanelGenres('  '), isEmpty);
    });

    test('normalizePanelGenre maps panel spellings to chips', () {
      expect(normalizePanelGenre('Action'), 'Action');
      expect(normalizePanelGenre('Science Fiction'), 'Sci-Fi');
      expect(normalizePanelGenre('Sci-Fi'), 'Sci-Fi');
      expect(normalizePanelGenre('Film-Noir'), 'Film-Noir');
      expect(normalizePanelGenre('science fiction'), 'Sci-Fi');
      expect(normalizePanelGenre('Unknown Genre'), isNull);
    });

    test('panelGenreMatches matches any listed genre', () {
      expect(panelGenreMatches('History, Drama', 'Drama'), isTrue);
      expect(panelGenreMatches('Action / Sci-Fi', 'Sci-Fi'), isTrue);
      expect(panelGenreMatches('Action / Sci-Fi', 'Comedy'), isFalse);
      expect(panelGenreMatches('', 'Drama'), isFalse);
      expect(panelGenreMatches(null, 'Drama'), isFalse);
      // The panel is English even for Arabic movies.
      expect(panelGenreMatches('History, Drama', 'Drama'), isTrue);
    });
  });

  group('pickRandomPanelTitle (v3.0.3 item 5)', () {
    const a = Movie(
      name: 'A',
      group: '',
      logo: '',
      url: '',
      streamId: 1,
    );
    const b = Movie(
      name: 'B',
      group: '',
      logo: '',
      url: '',
      streamId: 2,
    );
    const c = Movie(
      name: 'C',
      group: '',
      logo: '',
      url: '',
      streamId: 3,
    );

    test('genre: first matching candidate wins', () async {
      final genres = {1: 'Action, Drama', 2: 'Comedy', 3: 'Action'};
      final pick = await pickRandomPanelTitle<Movie>(
        candidates: [a, b, c],
        idOf: (m) => m.streamId,
        genre: 'Action',
        genreOf: (m) async => genres[m.streamId],
        recentIds: <Object>{},
      );
      expect(pick, a);
    });

    test('genre: skips non-matches and missing data, then matches', () async {
      final genres = {1: 'Comedy', 2: null, 3: 'Drama'};
      var calls = 0;
      final pick = await pickRandomPanelTitle<Movie>(
        candidates: [a, b, c],
        idOf: (m) => m.streamId,
        genre: 'Drama',
        genreOf: (m) async {
          calls++;
          return genres[m.streamId];
        },
        recentIds: <Object>{},
      );
      expect(pick, c);
      expect(calls, 3);
    });

    test('genre: null after maxTries (capped, no endless loop)', () async {
      var calls = 0;
      final pick = await pickRandomPanelTitle<Movie>(
        candidates: List.generate(
          20,
          (i) => Movie(
            name: 'M$i',
            group: '',
            logo: '',
            url: '',
            streamId: 100 + i,
          ),
        ),
        idOf: (m) => m.streamId,
        genre: 'Western',
        genreOf: (m) async {
          calls++;
          return 'Comedy';
        },
        recentIds: <Object>{},
        maxTries: 8,
      );
      expect(pick, isNull);
      expect(calls, 8);
    });

    test('عشوائي: first non-excluded candidate, no genre lookup',
        () async {
      var calls = 0;
      final recent = <Object>{1};
      final pick = await pickRandomPanelTitle<Movie>(
        candidates: [a, b, c],
        idOf: (m) => m.streamId,
        genre: randomAnyGenre,
        genreOf: (m) async {
          calls++;
          return 'Action';
        },
        recentIds: recent,
      );
      expect(pick, b);
      expect(calls, 0);
      expect(recent, contains(2));
    });

    test('عشوائي: null when every candidate is already suggested',
        () async {
      final pick = await pickRandomPanelTitle<Movie>(
        candidates: [a, b],
        idOf: (m) => m.streamId,
        genre: randomAnyGenre,
        genreOf: (m) async => 'Action',
        recentIds: <Object>{1, 2},
      );
      expect(pick, isNull);
    });
  });

  group('genre sheet عشوائي option (v3.0.3 item 5)', () {
    testWidgets('"عشوائي" first, enables "فاجئني"', (tester) async {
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
      expect(find.text('عشوائي'), findsOneWidget);
      expect(find.text('Action'), findsOneWidget);
      // Disabled until something is picked.
      final surprise = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('فاجئني'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(surprise.onPressed, isNull);
      await tester.tap(find.text('عشوائي'));
      await tester.pump();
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
      expect(picked, 'عشوائي');
    });
  });

  // --- Item 8: poster decode size ---------------------------------
  group('posterDecodeSize (v3.0.3 item 8)', () {
    test('decodes at the displayed size in physical pixels', () {
      // Grid cell 110×168 logical at DPR 2 → 220×336 physical.
      expect(
        posterDecodeSize(width: 110, height: 168, devicePixelRatio: 2.0),
        (width: 220, height: 336),
      );
      expect(
        posterDecodeSize(width: 110, height: 168, devicePixelRatio: 1.0),
        (width: 110, height: 168),
      );
      expect(
        posterDecodeSize(width: 110, height: 168, devicePixelRatio: 3.0),
        (width: 330, height: 504),
      );
    });

    test('clamps to sane bounds', () {
      expect(
        posterDecodeSize(width: 0.5, height: 0.5, devicePixelRatio: 1.0),
        (width: 1, height: 1),
      );
      final huge = posterDecodeSize(
        width: 5000,
        height: 5000,
        devicePixelRatio: 3.0,
      );
      expect(huge.width, 4096);
      expect(huge.height, 4096);
    });
  });

  // --- Item 7: count line (M3U path widget test) ------------------
  group('item counts (v3.0.3 item 7)', () {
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

    testWidgets('Movies tab shows the movie count per latest sync',
        (tester) async {
      await pumpTab(
        tester,
        MoviesTab(
          library: fixtureLibrary(),
          onOpenMovie: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      expect(find.text('2 فيلم • حسب آخر تحديث'), findsOneWidget);
    });

    testWidgets('Movies tab shows the filtered count while searching',
        (tester) async {
      await pumpTab(
        tester,
        MoviesTab(
          library: fixtureLibrary(),
          onOpenMovie: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      await tester.enterText(find.byType(TextField), 'Inception');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('1 من 2 فيلم • حسب آخر تحديث'), findsOneWidget);
    });

    testWidgets('Series tab shows the series count (not episodes)',
        (tester) async {
      await pumpTab(
        tester,
        SeriesTab(
          library: fixtureLibrary(),
          onOpenSeries: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
        ),
      );
      expect(find.text('1 مسلسل • حسب آخر تحديث'), findsOneWidget);
    });
  });

  // --- Item 6: panel_details SQLite + migration + random rows -----
  group('panel_details SQLite (v3.0.3 item 6)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v303_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('save + cached round trip, kind-scoped', () async {
      const detail = PanelDetail(
        genre: 'Action, Adventure, Sci-Fi',
        plot: 'A thief...',
        cast: 'Leonardo DiCaprio',
        director: 'Christopher Nolan',
        rating: 8.8,
        year: 2010,
        runtime: Duration(minutes: 148),
        trailer: 'https://www.youtube.com/watch?v=x',
        poster: 'http://x/poster.jpg',
        backdrop: 'http://x/bg.jpg',
        tmdbId: 27205,
      );
      await db.savePanelDetail('movie', '201', detail);
      final back = await db.cachedPanelDetail('movie', '201');
      expect(back?.genre, detail.genre);
      expect(back?.plot, detail.plot);
      expect(back?.cast, detail.cast);
      expect(back?.director, detail.director);
      expect(back?.rating, detail.rating);
      expect(back?.year, detail.year);
      expect(back?.runtime, detail.runtime);
      expect(back?.trailer, detail.trailer);
      expect(back?.poster, detail.poster);
      expect(back?.backdrop, detail.backdrop);
      expect(back?.tmdbId, detail.tmdbId);
      // Unknown id and wrong kind both miss.
      expect(await db.cachedPanelDetail('movie', '999'), isNull);
      expect(await db.cachedPanelDetail('series', '201'), isNull);
    });

    test('v3 -> v4 migration adds panel_details, keeps old rows',
        () async {
      final path = p.join(tmp.path, 'v3.db');
      final v3 = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 3,
          onCreate: (sqdb, version) async {
            await sqdb.execute('''
              CREATE TABLE ratings(
                title_key TEXT PRIMARY KEY,
                rating REAL,
                runtime_ms INTEGER,
                plot TEXT,
                director TEXT,
                actors TEXT,
                genre TEXT,
                has_details INTEGER NOT NULL DEFAULT 0,
                fetched_at INTEGER NOT NULL DEFAULT 0
              )''');
            await sqdb.execute('''
              CREATE TABLE sync_state(
                key TEXT PRIMARY KEY, value TEXT NOT NULL)''');
          },
        ),
      );
      await v3.insert('ratings', {
        'title_key': 'inception|2010',
        'rating': 8.8,
        'runtime_ms': 148 * 60000,
        'fetched_at': 1780000000000,
      });
      await v3.close();

      final migrated = await AppDatabase.openAt(
        path,
        factory: databaseFactoryFfi,
      );
      addTearDown(migrated.close);
      // Old row survived the upgrade.
      expect(await migrated.cachedRating('inception|2010'), 8.8);
      // The new table exists and works.
      await migrated.savePanelDetail(
        'movie',
        '201',
        const PanelDetail(genre: 'Action'),
      );
      expect(
        (await migrated.cachedPanelDetail('movie', '201'))?.genre,
        'Action',
      );
    });

    test('randomVods / randomSeries return pre-randomized rows', () async {
      for (var i = 0; i < 10; i++) {
        await db.raw.insert('vods', {
          'stream_id': 201 + i,
          'name': 'Movie $i',
          'cover': '',
          'rating': 7.0,
          'year': 2020,
          'added': 1700000000,
          'category_id': '20',
          'container_extension': 'mp4',
          'url': '',
        });
      }
      for (var i = 0; i < 5; i++) {
        await db.raw.insert('series', {
          'series_id': 301 + i,
          'name': 'Series $i',
          'cover': '',
          'rating': 8.0,
          'year': 2020,
          'added': 1700000000,
          'category_id': '30',
        });
      }
      expect(await db.itemCount('vods'), 10);
      final vods = await db.randomVods();
      expect(vods.length, 10); // default limit 40 (v3.0.4), 10 rows
      expect(vods.map((m) => m.streamId).toSet().length, 10);
      final three = await db.randomVods(limit: 3);
      expect(three.length, 3);
      final series = await db.randomSeries();
      expect(series.length, 5);
      expect(series.map((s) => s.seriesId).toSet().length, 5);
    });
  });

  // --- Item 6: RatingsService panel-first -------------------------
  group('RatingsService panel-first detail (v3.0.3 item 6)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v303_ratings_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    RatingsService makeService({
      required List<http.Request> panelSeen,
      required List<http.Request> omdbSeen,
      String vodInfoBody = ipsatVodInfoJson,
      String seriesInfoBody = seriesInfoJson,
    }) {
      return RatingsService(
        db: db,
        client: OmdbClient(
          client: mockOmdb(omdbSeen, omdbFallbackJson),
        ),
        readStoredKey: () async => 'testkey',
        panelService: XtreamService(
          client: mockPanel(
            seen: panelSeen,
            vodInfoBody: vodInfoBody,
            seriesInfoBody: seriesInfoBody,
          ),
        ),
        panelAccount: account,
      );
    }

    test('complete panel detail: one panel call, ZERO OMDb calls',
        () async {
      final panelSeen = <http.Request>[];
      final omdbSeen = <http.Request>[];
      final service = makeService(panelSeen: panelSeen, omdbSeen: omdbSeen);
      final details = await service.detailsFor(
        title: 'Inception',
        kind: 'movie',
        itemId: '201',
      );
      expect(details?.plot, contains('dream-sharing'));
      expect(details?.imdbRating, 8.8);
      expect(details?.director, 'Christopher Nolan');
      expect(details?.genre, 'Action, Adventure, Sci-Fi');
      expect(details?.runtime, const Duration(seconds: 8880));
      expect(panelSeen.length, 1);
      expect(panelSeen.single.url.queryParameters['action'], 'get_vod_info');
      expect(panelSeen.single.url.queryParameters['vod_id'], '201');
      expect(omdbSeen, isEmpty);
      // Second call: served from the panel cache, no new request.
      await service.detailsFor(
        title: 'Inception',
        kind: 'movie',
        itemId: '201',
      );
      expect(panelSeen.length, 1);
      expect(omdbSeen, isEmpty);
    });

    test('panelGenreFor reads the panel genre (cached afterwards)',
        () async {
      final panelSeen = <http.Request>[];
      final omdbSeen = <http.Request>[];
      final service = makeService(panelSeen: panelSeen, omdbSeen: omdbSeen);
      expect(
        await service.panelGenreFor(kind: 'movie', itemId: '201'),
        'Action, Adventure, Sci-Fi',
      );
      expect(panelSeen.length, 1);
      expect(omdbSeen, isEmpty);
      expect(
        await service.panelGenreFor(kind: 'movie', itemId: '201'),
        'Action, Adventure, Sci-Fi',
      );
      expect(panelSeen.length, 1);
    });

    test('series detail comes from one get_series_info call', () async {
      final panelSeen = <http.Request>[];
      final omdbSeen = <http.Request>[];
      final service = makeService(panelSeen: panelSeen, omdbSeen: omdbSeen);
      const series = SeriesItem(
        name: 'Breaking Bad (2008)',
        group: '',
        logo: '',
        seriesId: '301',
        episodes: [],
      );
      final details = await service.detailsFor(
        title: 'Breaking Bad',
        kind: 'series',
        itemId: '301',
        seriesItem: series,
      );
      expect(details?.plot, contains('chemistry teacher'));
      expect(details?.genre, 'Crime, Drama, Thriller');
      expect(panelSeen.length, 1);
      expect(
        panelSeen.single.url.queryParameters['action'],
        'get_series_info',
      );
      expect(omdbSeen, isEmpty);
    });

    test('empty panel genre + rating 0: OMDb fills the gaps', () async {
      final panelSeen = <http.Request>[];
      final omdbSeen = <http.Request>[];
      final service = makeService(
        panelSeen: panelSeen,
        omdbSeen: omdbSeen,
        vodInfoBody: emptyGenreVodInfoJson,
      );
      final details = await service.detailsFor(
        title: 'الشياطين',
        kind: 'movie',
        itemId: '203',
      );
      expect(panelSeen.length, 1);
      expect(omdbSeen.length, 1);
      expect(details?.plot, 'OMDb plot fills the gap.');
      expect(details?.imdbRating, 7.1);
      expect(details?.genre, 'Drama');
      expect(details?.director, 'OMDb Director');
    });

    test('no panel path (M3U): OMDb-only, exactly as v3.0.2', () async {
      final omdbSeen = <http.Request>[];
      final service = RatingsService(
        db: db,
        client: OmdbClient(client: mockOmdb(omdbSeen, omdbFallbackJson)),
        readStoredKey: () async => 'testkey',
      );
      final details = await service.detailsFor(title: 'الشياطين');
      expect(details?.plot, 'OMDb plot fills the gap.');
      expect(details?.imdbRating, 7.1);
      expect(omdbSeen.length, 1);
    });
  });
}
