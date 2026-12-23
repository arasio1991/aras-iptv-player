import 'dart:convert';

import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Tests for the v1.3 per-category JSON loader: URL construction,
/// JSON parsing (incl. Arabic names), and the skip-a-failed-category
/// behavior of fetchPerCategory.
void main() {
  const account = XtreamAccount(
    server: 'http://ipsat.co:2082',
    username: 'user',
    password: 'pass',
  );

  group('stream URL construction (verified against the server)', () {
    test('live URL has no extension and no /live/ segment', () {
      expect(
        account.liveStreamUrl(12345),
        'http://ipsat.co:2082/user/pass/12345',
      );
      expect(
        account.liveStreamUrl('12345'),
        'http://ipsat.co:2082/user/pass/12345',
      );
    });

    test('movie URL uses /movie/ + container extension', () {
      expect(
        account.movieStreamUrl(1001, 'mkv'),
        'http://ipsat.co:2082/movie/user/pass/1001.mkv',
      );
      expect(
        account.movieStreamUrl(1002, 'mp4'),
        'http://ipsat.co:2082/movie/user/pass/1002.mp4',
      );
    });

    test('episode URL uses /series/ + container extension', () {
      expect(
        account.seriesStreamUrl(3001, 'mp4'),
        'http://ipsat.co:2082/series/user/pass/3001.mp4',
      );
    });
  });

  group('parseCategories', () {
    test('parses ids and Arabic names, tolerates int ids', () {
      const json = [
        {'category_id': '130', 'category_name': 'قنوات عربية', 'parent_id': 0},
        {'category_id': 131, 'category_name': 'قنوات إخبارية', 'parent_id': 0},
        {'category_id': '', 'category_name': 'بلا معرّف', 'parent_id': 0},
        {'category_id': '132', 'category_name': '', 'parent_id': 0},
        {'category_id': '133', 'parent_id': 0},
      ];
      final cats = parseCategories(json);
      expect(cats, hasLength(2));
      expect(cats[0].id, '130');
      expect(cats[0].name, 'قنوات عربية');
      expect(cats[1].id, '131');
      expect(cats[1].name, 'قنوات إخبارية');
    });

    test('non-list JSON yields no categories', () {
      expect(parseCategories({'error': 'x'}), isEmpty);
      expect(parseCategories(null), isEmpty);
    });
  });

  group('parseLiveStreams (one category of get_live_streams)', () {
    const json = [
      {
        'num': 1,
        'name': 'MBC 1 HD',
        'stream_type': 'live',
        'stream_id': 111,
        'stream_icon': 'http://x/logo.png',
        'category_id': '130',
      },
      {
        'num': 2,
        'name': 'قناة العربية',
        'stream_type': 'live',
        'stream_id': '222',
        'stream_icon': '',
        'category_id': 130,
      },
      {
        'num': 3,
        'name': '',
        'stream_type': 'live',
        'stream_id': 333,
        'stream_icon': '',
        'category_id': '130',
      },
    ];

    test('Arabic names survive, category id maps to group name', () {
      final channels =
          parseLiveStreams(json, account, {'130': 'قنوات عربية'});
      expect(channels, hasLength(2));
      expect(channels[0].name, 'MBC 1 HD');
      expect(channels[0].url, 'http://ipsat.co:2082/user/pass/111');
      expect(channels[0].logo, 'http://x/logo.png');
      expect(channels[1].name, 'قناة العربية');
      expect(channels[1].group, 'قنوات عربية');
      expect(channels[1].url, 'http://ipsat.co:2082/user/pass/222');
    });

    test('unknown category falls back to أخرى', () {
      final channels = parseLiveStreams(json, account, {});
      expect(channels[0].group, 'أخرى');
    });
  });

  group('parseVodStreams', () {
    test('movie URLs use the container extension', () {
      const json = [
        {
          'num': 1,
          'name': 'Movie One',
          'stream_type': 'movie',
          'stream_id': 1001,
          'stream_icon': 'http://x/m.png',
          'category_id': '5',
          'container_extension': 'mkv',
        },
        {
          'num': 2,
          'name': 'Movie Two',
          'stream_type': 'movie',
          'stream_id': 1002,
          'stream_icon': '',
          'category_id': '5',
        },
      ];
      final movies =
          parseVodStreams(json, account, {'5': 'أفلام أجنبية'});
      expect(movies, hasLength(2));
      expect(movies[0].url, 'http://ipsat.co:2082/movie/user/pass/1001.mkv');
      expect(movies[0].group, 'أفلام أجنبية');
      // Missing container_extension defaults to mp4.
      expect(movies[1].url, 'http://ipsat.co:2082/movie/user/pass/1002.mp4');
    });
  });

  group('parseSeriesList + parseSeriesEpisodes', () {
    test('series list keeps id, empty episodes, cover as logo', () {
      const json = [
        {
          'num': 1,
          'name': 'Show One',
          'series_id': 2001,
          'cover': 'http://x/c.png',
          'category_id': '10',
        },
      ];
      final list = parseSeriesList(json, account, {'10': 'مسلسلات عربية'});
      expect(list, hasLength(1));
      expect(list[0].seriesId, '2001');
      expect(list[0].episodes, isEmpty);
      expect(list[0].logo, 'http://x/c.png');
      expect(list[0].group, 'مسلسلات عربية');
    });

    test('series info episodes map to seasons and URLs', () {
      const info = {
        'seasons': [
          {'season_number': 1},
          {'season_number': 2},
        ],
        'info': {'name': 'Show One'},
        'episodes': {
          '1': [
            {
              'id': 3001,
              'episode_num': 1,
              'title': 'Pilot',
              'container_extension': 'mp4',
              'season': 1,
            },
            {
              'id': 3002,
              'episode_num': 2,
              'title': '',
              'container_extension': 'mkv',
              'season': 1,
            },
          ],
          '2': [
            {
              'id': 3003,
              'episode_num': 1,
              'title': 'S2E1',
              'container_extension': 'mp4',
              'season': 2,
            },
          ],
        },
      };
      final eps = parseSeriesEpisodes(info, account);
      expect(eps, hasLength(3));
      expect(eps[0].name, 'Pilot');
      expect(eps[0].url, 'http://ipsat.co:2082/series/user/pass/3001.mp4');
      expect(eps[0].season, 1);
      expect(eps[0].episode, 1);
      // Empty title falls back to "الحلقة N".
      expect(eps[1].name, 'الحلقة 2');
      expect(eps[1].url, 'http://ipsat.co:2082/series/user/pass/3002.mkv');
      expect(eps[2].season, 2);
      expect(eps[2].episode, 1);
    });

    test('missing episodes map yields no episodes', () {
      expect(parseSeriesEpisodes({'info': {}}, account), isEmpty);
      expect(parseSeriesEpisodes([], account), isEmpty);
    });
  });

  group('fetchPerCategory skips failed categories', () {
    test('a failing category contributes nothing, progress still ticks', () async {
      var ticks = 0;
      final results = await fetchPerCategory<int>(
        ids: ['a', 'b', 'c'],
        fetchOne: (id) async {
          if (id == 'b') throw Exception('boom');
          return [1, 2];
        },
        onCategoryDone: () => ticks++,
      );
      expect(results, [1, 2, 1, 2]);
      expect(ticks, 3);
    });

    test('sequential loading ticks once per category, in order', () async {
      final order = <String>[];
      var ticks = 0;
      final results = await fetchPerCategory<int>(
        ids: ['1', '2', '3', '4', '5', '6', '7'],
        fetchOne: (id) async {
          order.add(id);
          return [int.parse(id)];
        },
        onCategoryDone: () => ticks++,
        interRequestDelay: Duration.zero,
      );
      expect(results, [1, 2, 3, 4, 5, 6, 7]);
      expect(ticks, 7);
      // v1.4: strictly sequential — categories are fetched in id order,
      // never in parallel batches.
      expect(order, ['1', '2', '3', '4', '5', '6', '7']);
    });

    test('all categories failing yields an empty list', () async {
      var ticks = 0;
      final results = await fetchPerCategory<int>(
        ids: ['a', 'b'],
        fetchOne: (_) async => throw Exception('boom'),
        onCategoryDone: () => ticks++,
      );
      expect(results, isEmpty);
      expect(ticks, 2);
    });
  });

  group('PlaylistData JSON cache round-trip (v1.3)', () {
    test('channels, movies and series with ids survive', () {
      final data = PlaylistData(
        channels: const [
          Channel(
            name: 'MBC 1 HD',
            group: 'قنوات عربية',
            logo: 'http://x/logo.png',
            url: 'http://ipsat.co:2082/user/pass/111',
          ),
        ],
        groups: const ['قنوات عربية'],
        movies: const [
          Movie(
            name: 'Movie One',
            group: 'أفلام أجنبية',
            logo: '',
            url: 'http://ipsat.co:2082/movie/user/pass/1001.mkv',
          ),
        ],
        movieGroups: const ['أفلام أجنبية'],
        series: const [
          SeriesItem(
            name: 'Show One',
            group: 'مسلسلات عربية',
            logo: 'http://x/c.png',
            seriesId: '2001',
            episodes: [],
          ),
          SeriesItem(
            name: 'Show Two',
            group: 'مسلسلات عربية',
            logo: '',
            episodes: [
              Episode(
                name: 'الحلقة 1',
                season: 1,
                episode: 1,
                logo: '',
                url: 'http://ipsat.co:2082/series/user/pass/3001.mp4',
              ),
            ],
          ),
        ],
        seriesGroups: const ['مسلسلات عربية'],
      );
      final restored = PlaylistData.fromJson(
        jsonDecode(jsonEncode(data.toJson())) as Map<String, dynamic>,
      );
      expect(restored.channels, hasLength(1));
      expect(restored.channels.first.name, 'MBC 1 HD');
      expect(restored.channels.first.url,
          'http://ipsat.co:2082/user/pass/111');
      expect(restored.groups, ['قنوات عربية']);
      expect(restored.movies.first.url,
          'http://ipsat.co:2082/movie/user/pass/1001.mkv');
      expect(restored.series, hasLength(2));
      expect(restored.series[0].seriesId, '2001');
      expect(restored.series[0].episodes, isEmpty);
      expect(restored.series[1].episodes, hasLength(1));
      expect(restored.series[1].episodes.first.url,
          'http://ipsat.co:2082/series/user/pass/3001.mp4');
      expect(restored.seriesGroups, ['مسلسلات عربية']);
      expect(restored.isStale, isFalse);
    });

    test('mistyped cache fields yield empty data (caller rejects it)', () {
      final restored = PlaylistData.fromJson(
        jsonDecode('{"channels": "nope"}') as Map<String, dynamic>,
      );
      expect(restored.channels, isEmpty);
      expect(restored.movies, isEmpty);
      expect(restored.series, isEmpty);
    });
  });
}
