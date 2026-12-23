import 'dart:convert';
import 'dart:io';

import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// v3.0.4 M3U-path tests. All local fixtures, NO live-server calls:
/// - refreshLists() on an M3U source actually re-downloads (BUG 1)
/// - a stale (>24h) M3U JSON cache triggers a re-download, a fresh
///   one does not, and a failed re-download keeps the stale cache
///   (BUG 2)
/// - parseM3u classifies generic (non-Xtream) M3U entries by
///   group-title + extension, and entries with #EXTVLCOPT/#EXTGRP
///   lines between #EXTINF and the URL are kept (BUG 3)
/// - Xtream-shaped URLs still classify exactly as before
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const m3uSource = M3uAccount(url: 'https://example.com/list.m3u');

  const fixtureM3u = '''
#EXTM3U
#EXTINF:-1 tvg-name="MBC 1 HD" tvg-logo="" group-title="قنوات عربية",MBC 1 HD
http://server/123/456/789
#EXTINF:-1 tvg-name="Movie One" tvg-logo="" group-title="أفلام أجنبية",Movie One
http://server/123/456/movie/1001.mp4
#EXTINF:-1 tvg-name="Breaking Bad S02E03" tvg-logo="" group-title="Series EN",Breaking Bad S02E03
http://server/123/456/series/2004.mp4
''';

  group('refreshLists() on an M3U source (BUG 1)', () {
    test('re-downloads with forceRefresh and imports the data', () async {
      final fake = FakeM3uService(parseM3u(fixtureM3u));
      final library = LazyLibrary(service: fake, source: m3uSource);

      final ok = await library.refreshLists();

      expect(ok, isTrue);
      expect(fake.fetchCount, 1);
      expect(fake.lastForceRefresh, isTrue);
      expect(library.totalChannels, 1);
      expect(library.totalMovies, 1);
      expect(library.totalSeries, 1);
      expect(library.listsFailed, isFalse);
    });

    test('returns false on failure and keeps the old (empty) state', () async {
      final fake = FakeM3uService(parseM3u(fixtureM3u))..fail = true;
      final library = LazyLibrary(service: fake, source: m3uSource);

      final ok = await library.refreshLists();

      expect(ok, isFalse);
      expect(fake.fetchCount, 1);
      expect(library.hasAnyData, isFalse);
    });

    test('Xtream refresh still returns true (path untouched)', () async {
      const account = XtreamAccount(
        server: 'http://test:8080',
        username: 'demo',
        password: 'demo',
      );
      final client = MockClient((request) async {
        if (request.url.toString().contains('get_live_categories')) {
          return http.Response.bytes(
            utf8.encode('[{"category_id":"10","category_name":"قنوات عربية"}]'),
            200,
          );
        }
        if (request.url.toString().contains('get_vod_categories')) {
          return http.Response.bytes(
            utf8.encode('[{"category_id":"30","category_name":"أفلام عربية"}]'),
            200,
          );
        }
        if (request.url.toString().contains('get_series_categories')) {
          return http.Response.bytes(
            utf8.encode(
              '[{"category_id":"40","category_name":"مسلسلات عربية"}]',
            ),
            200,
          );
        }
        return http.Response('', 404);
      });
      final tempDir = await Directory.systemTemp.createTemp('aras_iptv_v304_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async {
              if (call.method == 'getApplicationDocumentsDirectory') {
                return tempDir.path;
              }
              return null;
            },
          );
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              null,
            );
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final library = LazyLibrary(
        service: XtreamService(client: client),
        source: account,
      );
      expect(await library.refreshLists(), isTrue);
      expect(library.listsLoaded, isTrue);
      expect(library.liveCategories, hasLength(1));
    });
  });

  group('M3U JSON cache staleness, 24h (BUG 2)', () {
    late Directory tempDir;
    late int requestCount;
    late bool failDownload;
    late XtreamService service;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('aras_iptv_v304_');
      requestCount = 0;
      failDownload = false;
      service = XtreamService(
        client: MockClient((request) async {
          requestCount++;
          if (failDownload) return http.Response('', 500);
          return http.Response.bytes(utf8.encode(fixtureM3u), 200);
        }),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async {
              if (call.method == 'getApplicationDocumentsDirectory') {
                return tempDir.path;
              }
              return null;
            },
          );
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    Future<File> jsonCacheFile() async {
      final name = 'playlist_v3_${cacheSuffix(m3uSource.cacheKey)}.json';
      return File('${tempDir.path}/$name');
    }

    Future<File> m3uCacheFile() async {
      final name = 'playlist_v2_${cacheSuffix(m3uSource.cacheKey)}.m3u';
      return File('${tempDir.path}/$name');
    }

    Future<void> seedCache() async {
      final data = await service.fetchPlaylist(m3uSource, forceRefresh: true);
      expect(requestCount, 1);
      expect(data.channels, hasLength(1));
      expect(await jsonCacheFile().then((f) => f.exists()), isTrue);
    }

    test('fresh cache is returned with no new request', () async {
      await seedCache();
      final data = await service.fetchPlaylist(m3uSource);
      expect(requestCount, 1, reason: 'fresh cache must not re-download');
      expect(data.channels, hasLength(1));
      expect(data.movies, hasLength(1));
    });

    test('stale (>24h) cache triggers a re-download', () async {
      await seedCache();
      final file = await jsonCacheFile();
      await file.setLastModified(
        DateTime.now().subtract(const Duration(hours: 25)),
      );

      final data = await service.fetchPlaylist(m3uSource);

      expect(requestCount, 2, reason: 'stale cache must re-download');
      expect(data.channels, hasLength(1));
      // A successful re-download refreshes the cache mtime, so the
      // next load is fresh again (no download loop).
      final again = await service.fetchPlaylist(m3uSource);
      expect(requestCount, 2);
      expect(again.channels, hasLength(1));
    });

    test('stale cache + failed re-download keeps the stale list', () async {
      await seedCache();
      // Remove the raw .m3u file so the only fallback is the stale
      // JSON cache itself.
      final m3uFile = await m3uCacheFile();
      if (await m3uFile.exists()) await m3uFile.delete();
      final file = await jsonCacheFile();
      await file.setLastModified(
        DateTime.now().subtract(const Duration(hours: 25)),
      );
      failDownload = true;

      final data = await service.fetchPlaylist(m3uSource);

      expect(requestCount, 2, reason: 'stale cache attempted a download');
      expect(data.channels, hasLength(1));
      expect(data.movies, hasLength(1));
      expect(data.isStale, isTrue);
    });

    test('initialize() re-downloads when the cache is stale', () async {
      await seedCache();
      final file = await jsonCacheFile();
      await file.setLastModified(
        DateTime.now().subtract(const Duration(hours: 25)),
      );

      final library = LazyLibrary(service: service, source: m3uSource);
      await library.initialize();

      expect(requestCount, 2);
      expect(library.totalChannels, 1);
      expect(library.listsFailed, isFalse);
    });
  });

  group('parseM3u generic (non-Xtream) M3U (BUG 3)', () {
    const genericM3u = '''
#EXTM3U
#EXTINF:-1 tvg-name="Big Movie" tvg-logo="" group-title="Movies",Big Movie
#EXTVLCOPT:network-caching=1000
#EXTGRP:Movies
http://cdn.example.com/vod/12345.mp4
#EXTINF:-1 tvg-name="Cool Show S01E02" tvg-logo="" group-title="TV Series",Cool Show S01E02
#EXTVLCOPT:network-caching=1000
http://cdn.example.com/vod/67890.mp4
#EXTINF:-1 tvg-name="News 24" tvg-logo="" group-title="News",News 24
http://cdn.example.com/live/news24.m3u8
#EXTINF:-1 tvg-name="Query Movie" tvg-logo="" group-title="General",Query Movie
http://cdn.example.com/play?file=film.mp4&token=abc
#EXTINF:-1 tvg-name="Mkv Movie" tvg-logo="" group-title="General",Mkv Movie
http://cdn.example.com/vod/99999.mkv
''';

    test('VOD .mp4/.mkv + query-string URLs become movies, not channels', () {
      final data = parseM3u(genericM3u);

      expect(
        data.movies.map((m) => m.name),
        containsAll(['Big Movie', 'Query Movie', 'Mkv Movie']),
      );
      expect(data.movies, hasLength(3));
      expect(data.channels, hasLength(1));
      expect(data.channels.first.name, 'News 24');
    });

    test('S01E02 name + VOD URL becomes a series episode', () {
      final data = parseM3u(genericM3u);

      expect(data.series, hasLength(1));
      final show = data.series.first;
      expect(show.name, 'Cool Show');
      expect(show.episodes, hasLength(1));
      expect(show.episodes.first.season, 1);
      expect(show.episodes.first.episode, 2);
    });

    test('entries with #EXTVLCOPT/#EXTGRP lines are kept, not dropped', () {
      final data = parseM3u(genericM3u);

      expect(data.movies.map((m) => m.name), contains('Big Movie'));
      expect(data.series.map((s) => s.name), contains('Cool Show'));
      expect(data.movies.first.group, 'Movies');
    });

    test('an entry with no URL is dropped without stealing the next URL', () {
      const m3u = '''
#EXTM3U
#EXTINF:-1 tvg-name="No URL" tvg-logo="" group-title="News",No URL
#EXTINF:-1 tvg-name="Next Channel" tvg-logo="" group-title="News",Next Channel
http://cdn.example.com/live/next.m3u8
''';
      final data = parseM3u(m3u);

      expect(data.channels, hasLength(1));
      expect(data.channels.first.name, 'Next Channel');
      expect(data.channels.first.url, 'http://cdn.example.com/live/next.m3u8');
    });
  });

  group('parseM3u Xtream-shaped URLs (regression)', () {
    const xtreamM3u = '''
#EXTM3U
#EXTINF:-1 tvg-name="Movie One" tvg-logo="" group-title="أفلام أجنبية",Movie One
http://server/123/456/movie/1001.mp4
#EXTINF:-1 tvg-name="مسلسل الحشاشين S01 E01" tvg-logo="" group-title="مسلسلات عربية",مسلسل الحشاشين S01 E01
http://server/123/456/series/2001.mp4
#EXTINF:-1 tvg-name="MBC 1 HD" tvg-logo="" group-title="قنوات عربية",MBC 1 HD
http://server/123/456/789
#EXTINF:-1 tvg-name="Weird S01E01" tvg-logo="" group-title="أفلام",Weird S01E01
http://server/123/456/movie/3001.mp4
''';

    test('/movie/ and /series/ URLs classify exactly as before', () {
      final data = parseM3u(xtreamM3u);

      expect(data.movies, hasLength(2));
      expect(
        data.movies.map((m) => m.name),
        containsAll(['Movie One', 'Weird S01E01']),
      );
      expect(data.series, hasLength(1));
      expect(data.series.first.name, 'مسلسل الحشاشين');
      expect(data.channels, hasLength(1));
      expect(data.channels.first.name, 'MBC 1 HD');
    });
  });
}

/// Fake service for the refreshLists() tests: counts fetchPlaylist
/// calls and returns a canned PlaylistData instead of hitting the
/// network.
class FakeM3uService extends XtreamService {
  int fetchCount = 0;
  bool? lastForceRefresh;
  PlaylistData dataToReturn;
  bool fail = false;

  FakeM3uService(this.dataToReturn);

  @override
  Future<PlaylistData> fetchPlaylist(
    PlaylistSource source, {
    bool forceRefresh = false,
    void Function(LoadProgress)? onProgress,
  }) async {
    fetchCount++;
    lastForceRefresh = forceRefresh;
    if (fail) throw const ServerBusyException('boom');
    return dataToReturn;
  }
}
