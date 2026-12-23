import 'package:aras_iptv/curated.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/widgets/poster.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:aras_iptv/screens/player_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// v1.8 tests — Netflix-style dark VOD home with IMDb ratings and
/// player options. All local fixtures, NO live-server calls:
/// - rails sort newest by `added` desc, trending/top-rated by
///   `rating` desc (+ `added` tie-break)
/// - genre keyword mapping (Arabic + English category names)
/// - rating shows when present, hidden when missing/0 (never
///   invented); the parser reads `rating` + `added` from the API
/// - home rails contain movies/series only — no live channels
/// - player speed list + aspect-ratio cycle exist
void main() {
  const account = XtreamAccount(
    server: 'http://test:8080',
    username: 'demo',
    password: 'demo',
  );

  Movie movie(
    String name, {
    String group = 'Movies',
    double rating = 0,
    int added = 0,
  }) =>
      Movie(
        name: name,
        group: group,
        logo: 'http://x/poster.jpg',
        url: 'http://x/$name.mp4',
        rating: rating,
        added: added,
      );

  SeriesItem series(
    String name, {
    String group = 'Series',
    double rating = 0,
    int added = 0,
  }) =>
      SeriesItem(
        name: name,
        group: group,
        logo: 'http://x/cover.jpg',
        episodes: const [],
        rating: rating,
        added: added,
      );

  group('rating display (v1.8)', () {
    test('ratingText shows one decimal when present', () {
      expect(ratingText(8.25), '8.3');
      expect(ratingText(7.0), '7.0');
    });

    test('ratingText is empty and hasRating false when missing/0', () {
      expect(ratingText(0), '');
      expect(hasRating(0), isFalse);
      expect(hasRating(7.5), isTrue);
    });

    test('Movie/SeriesItem JSON round-trips rating + added', () {
      final m = movie('A', rating: 8.4, added: 1700000000);
      final back = Movie.fromJson(m.toJson());
      expect(back.rating, 8.4);
      expect(back.added, 1700000000);
      final s = series('B', rating: 9.1, added: 1700000100);
      final backS = SeriesItem.fromJson(s.toJson());
      expect(backS.rating, 9.1);
      expect(backS.added, 1700000100);
    });

    test('old caches without rating/added default to 0', () {
      final m = Movie.fromJson({
        'name': 'Old',
        'group': 'Movies',
        'logo': '',
        'url': 'http://x/old.mp4',
      });
      expect(m.rating, 0);
      expect(m.added, 0);
    });
  });

  group('API parsing reads rating + added (v1.8)', () {
    test('parseVodStreams reads rating (string/number) + added', () {
      final items = parseVodStreams([
        {
          'stream_id': '1',
          'name': 'A',
          'category_id': '10',
          'container_extension': 'mp4',
          'stream_icon': 'http://x/a.jpg',
          'rating': '8.2',
          'added': '1700000000',
        },
        {
          'stream_id': '2',
          'name': 'B',
          'category_id': '10',
          'container_extension': 'mkv',
          'stream_icon': 'http://x/b.jpg',
          'rating': 6.5,
          'added': 1700000100,
        },
        {
          'stream_id': '3',
          'name': 'C',
          'category_id': '10',
          'container_extension': 'mp4',
          'stream_icon': 'http://x/c.jpg',
        },
      ], account, {'10': 'Movies'});
      expect(items.length, 3);
      expect(items[0].rating, 8.2);
      expect(items[0].added, 1700000000);
      expect(items[1].rating, 6.5);
      expect(items[1].added, 1700000100);
      expect(items[2].rating, 0);
      expect(items[2].added, 0);
    });

    test('parseSeriesList reads rating + added', () {
      final items = parseSeriesList([
        {
          'series_id': '9',
          'name': 'S',
          'category_id': '20',
          'cover': 'http://x/s.jpg',
          'rating': '9.0',
          'added': '1700000200',
        },
      ], account, {'20': 'Series'});
      expect(items.length, 1);
      expect(items[0].rating, 9.0);
      expect(items[0].added, 1700000200);
    });
  });

  group('curated rails sorting (v1.8)', () {
    test('newest sorts by added desc', () {
      final sorted = sortByAdded([
        CuratedEntry.movie(movie('Old', added: 100)),
        CuratedEntry.movie(movie('New', added: 300)),
        CuratedEntry.movie(movie('Mid', added: 200)),
        CuratedEntry.movie(movie('NoDate')),
      ]);
      expect(sorted.map((e) => e.name).toList(),
          ['New', 'Mid', 'Old', 'NoDate']);
    });

    test('rating sort is desc with added tie-break', () {
      final sorted = sortByRating([
        CuratedEntry.movie(movie('Low', rating: 5.0, added: 300)),
        CuratedEntry.movie(movie('High', rating: 9.0, added: 100)),
        CuratedEntry.movie(movie('TieNew', rating: 7.0, added: 300)),
        CuratedEntry.movie(movie('TieOld', rating: 7.0, added: 100)),
        CuratedEntry.movie(movie('Unrated', added: 999)),
      ]);
      expect(sorted.map((e) => e.name).toList(),
          ['High', 'TieNew', 'TieOld', 'Low', 'Unrated']);
    });

    test('rails include trending + top rated + newest in order', () {
      final rails = buildCuratedRails(
        [
          movie('A', rating: 9.0, added: 100),
          movie('B', rating: 8.0, added: 300),
          movie('C', rating: 7.0, added: 200),
        ],
        [series('S', rating: 8.5, added: 150)],
      );
      expect(rails.map((r) => r.title).toList(), [
        'الأكثر رواجاً',
        'الأعلى تقييماً',
        'الأحدث',
      ]);
      // Trending: rating desc.
      expect(rails[0].entries.map((e) => e.name).toList(),
          ['A', 'S', 'B', 'C']);
      // Newest: added desc.
      expect(rails[2].entries.map((e) => e.name).toList(),
          ['B', 'C', 'S', 'A']);
      // No "most watched" label anywhere — that would be dishonest.
      expect(
        rails.any((r) => r.title.contains('مشاهدة')),
        isFalse,
      );
    });

    test('trending/top-rated omitted when nothing has a rating', () {
      final rails = buildCuratedRails(
        [movie('A', added: 100), movie('B', added: 200)],
        [],
      );
      expect(
        rails.map((r) => r.title).toList(),
        ['الأحدث'],
      );
    });

    test('newest omitted when nothing has an added date', () {
      final rails = buildCuratedRails(
        [movie('A', rating: 8.0)],
        [],
      );
      expect(
        rails.map((r) => r.title).toList(),
        ['الأكثر رواجاً', 'الأعلى تقييماً'],
      );
    });

    test('rails are capped at 20 entries', () {
      final many = List.generate(
        30,
        (i) => movie('M$i', rating: 9.0 - i * 0.1, added: 100 + i),
      );
      final rails = buildCuratedRails(many, []);
      for (final r in rails) {
        expect(r.entries.length, lessThanOrEqualTo(20));
      }
    });

    test('empty input builds no rails', () {
      expect(buildCuratedRails([], []), isEmpty);
    });
  });

  group('home has no live channels (v1.8)', () {
    test('curated entries are movies/series only', () {
      final rails = buildCuratedRails(
        [movie('M', rating: 8.0, added: 100)],
        [series('S', rating: 7.0, added: 200)],
      );
      for (final rail in rails) {
        for (final e in rail.entries) {
          expect(e.movie != null || e.series != null, isTrue);
        }
      }
      // The builder signature itself takes only movies + series:
      // there is no way to pass a live channel in.
    });
  });

  group('genre keyword mapping (v1.8)', () {
    test('Arabic genre names', () {
      expect(classifyVodGenre('أفلام رعب'), VodGenre.horror);
      expect(classifyVodGenre('كوميدي'), VodGenre.comedy);
      expect(classifyVodGenre('دراما'), VodGenre.drama);
      expect(classifyVodGenre('أفلام جريمة'), VodGenre.crime);
      expect(classifyVodGenre('ثريلر'), VodGenre.thriller);
      expect(classifyVodGenre('أكشن'), VodGenre.action);
      expect(classifyVodGenre('رومانسي'), VodGenre.romance);
    });

    test('English genre names', () {
      expect(classifyVodGenre('Horror Movies'), VodGenre.horror);
      expect(classifyVodGenre('Comedy'), VodGenre.comedy);
      expect(classifyVodGenre('Sci-Fi'), VodGenre.scifi);
      expect(classifyVodGenre('Documentary'), VodGenre.documentary);
      expect(classifyVodGenre('Animation'), VodGenre.animation);
      expect(classifyVodGenre('Action'), VodGenre.action);
      expect(classifyVodGenre('Family'), VodGenre.family);
    });

    test('unmatched categories return null (stay in plain lists)', () {
      expect(classifyVodGenre('أفلام 2024'), isNull);
      expect(classifyVodGenre('English Movies'), isNull);
      expect(classifyVodGenre(''), isNull);
    });

    test('genre rails appear only for genres with items', () {
      final rails = buildCuratedRails(
        [
          movie('H', group: 'Horror', rating: 8.0, added: 100),
          movie('C', group: 'Comedy Films', rating: 7.0, added: 200),
          movie('X', group: 'أفلام 2024', rating: 9.0, added: 300),
        ],
        [],
      );
      final titles = rails.map((r) => r.title).toList();
      expect(titles, contains('رعب'));
      expect(titles, contains('كوميدي'));
      expect(titles, isNot(contains('دراما')));
      // The unmatched movie still appears in the curated rails.
      expect(
        rails.expand((r) => r.entries).any((e) => e.name == 'X'),
        isTrue,
      );
    });
  });

  group('player options (v1.8)', () {
    test('playback rates cover 0.5x–2x including 1x', () {
      expect(playbackRates, [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]);
    });

    test('aspect cycle goes fit → fill → stretch → fit', () {
      expect(cycleAspectFit(BoxFit.contain), BoxFit.cover);
      expect(cycleAspectFit(BoxFit.cover), BoxFit.fill);
      expect(cycleAspectFit(BoxFit.fill), BoxFit.contain);
    });

    test('aspect labels are non-empty Arabic', () {
      expect(aspectFitLabel(BoxFit.contain), 'ملاءمة');
      expect(aspectFitLabel(BoxFit.cover), 'ملء');
      expect(aspectFitLabel(BoxFit.fill), 'تمديد');
    });
  });

  group('rating badge widget (v1.8)', () {
    testWidgets('shows the rating when present', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: RatingBadge(rating: 8.2)),
        ),
      );
      expect(find.text('8.2'), findsOneWidget);
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    });

    testWidgets('shows nothing when rating is 0', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: RatingBadge(rating: 0)),
        ),
      );
      expect(find.byIcon(Icons.star_rounded), findsNothing);
      expect(find.text('0.0'), findsNothing);
    });

    testWidgets('PosterCard shows badge only with a rating',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                PosterCard(
                  name: 'With rating',
                  posterUrl: '',
                  rating: 7.5,
                  fallbackIcon: Icons.movie_rounded,
                  onTap: () {},
                ),
                PosterCard(
                  name: 'No rating',
                  posterUrl: '',
                  fallbackIcon: Icons.movie_rounded,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('7.5'), findsOneWidget);
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    });
  });
}
