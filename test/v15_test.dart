import 'dart:convert';
import 'dart:io';

import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// v1.5 tests — lazy loading architecture. All local fixtures, NO
/// live-server calls:
/// - 5-section grouping rules (user's request: only 5 groups)
/// - startup makes at most 4 small requests (3 lists + account info;
///   the library itself makes exactly 3, never a stream request)
/// - a category's streams load only when opened (1 request), then
///   from disk cache (0 requests)
/// - partial-M3U parsing (truncated playlist yields the complete
///   entries before the cut)
/// - old-cache migration (v1.3 playlist_v3.json loads and maps onto
///   real category ids)
/// - PlaylistData.isPartial round-trip
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const account = XtreamAccount(
    server: 'http://test:8080',
    username: 'demo',
    password: 'demo',
  );

  group('5-section grouping (LiveSection)', () {
    test('exactly 5 sections with distinct labels', () {
      expect(LiveSection.values, hasLength(5));
      final labels =
          LiveSection.values.map(liveSectionLabel).toList();
      expect(labels.toSet(), hasLength(5));
      expect(labels, contains('رياضة'));
      expect(labels, contains('أفلام'));
      expect(labels, contains('أخبار'));
      expect(labels, contains('أطفال'));
      expect(labels, contains('عربية وأخرى'));
    });

    test('sports names land in رياضة', () {
      expect(classifyLiveCategory('beIN Sports HD'), LiveSection.sports);
      expect(classifyLiveCategory('قنوات رياضية'), LiveSection.sports);
      expect(classifyLiveCategory('SPORTS | NBA'), LiveSection.sports);
      expect(classifyLiveCategory('دوري أبطال أوروبا'), LiveSection.sports);
      expect(classifyLiveCategory('كرة القدم'), LiveSection.sports);
    });

    test('movie names land in أفلام', () {
      expect(classifyLiveCategory('أفلام عربية'), LiveSection.movies);
      expect(classifyLiveCategory('OSN Movies'), LiveSection.movies);
      expect(classifyLiveCategory('سينما'), LiveSection.movies);
      expect(classifyLiveCategory('Cinema HD'), LiveSection.movies);
    });

    test('news names land in أخبار (both alef spellings)', () {
      expect(classifyLiveCategory('Al Jazeera News'), LiveSection.news);
      expect(classifyLiveCategory('قنوات إخبارية'), LiveSection.news);
      expect(classifyLiveCategory('قنوات اخبارية'), LiveSection.news);
      expect(classifyLiveCategory('أخبار عاجلة'), LiveSection.news);
    });

    test('kids names land in أطفال', () {
      expect(classifyLiveCategory('Kids | MBC3'), LiveSection.kids);
      expect(classifyLiveCategory('قنوات أطفال'), LiveSection.kids);
      expect(classifyLiveCategory('كرتون'), LiveSection.kids);
      expect(classifyLiveCategory('Cartoon Network'), LiveSection.kids);
    });

    test('country and generic names land in عربية وأخرى', () {
      expect(classifyLiveCategory('سوريا'), LiveSection.other);
      expect(classifyLiveCategory('MBC 1'), LiveSection.other);
      expect(classifyLiveCategory('قنوات عربية'), LiveSection.other);
      expect(classifyLiveCategory('لبنان'), LiveSection.other);
      expect(classifyLiveCategory('Documentary'), LiveSection.other);
      expect(classifyLiveCategory(''), LiveSection.other);
    });
  });

  group('partial-M3U parsing (v1.5 stall handling)', () {
    const full = '''
#EXTM3U
#EXTINF:-1 tvg-name="MBC 1" group-title="قنوات عربية",MBC 1
http://s/1/2/111
#EXTINF:-1 tvg-name="MBC 2" group-title="قنوات عربية",MBC 2
http://s/1/2/112
#EXTINF:-1 tvg-name="MBC 3" group-title="قنوات عربية",MBC 3
http://s/1/2/113
''';

    test('a playlist cut mid-entry keeps the complete entries', () {
      // Cut inside the third entry's URL line.
      final cut = full.substring(0, full.indexOf('http://s/1/2/113') + 10);
      final data = parsePartialM3u(cut);
      expect(data.channels.map((c) => c.name), ['MBC 1', 'MBC 2']);
    });

    test('a playlist cut between entries parses fully', () {
      final cut = full.substring(0, full.indexOf('#EXTINF:-1 tvg-name="MBC 3"'));
      final data = parsePartialM3u(cut);
      expect(data.channels, hasLength(2));
    });

    test('a playlist cut inside the first entry yields zero channels', () {
      final cut = full.substring(0, full.indexOf('http://s/1/2/111') + 5);
      final data = parsePartialM3u(cut);
      expect(data.channels, isEmpty);
    });
  });

  group('PlaylistData.isPartial round-trip', () {
    test('isPartial survives JSON', () {
      const data = PlaylistData(
        channels: [],
        groups: [],
        movies: [],
        movieGroups: [],
        series: [],
        seriesGroups: [],
        isPartial: true,
      );
      final back = PlaylistData.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(data.toJson()))),
      );
      expect(back.isPartial, isTrue);
      expect(data.copyWith(isPartial: false).isPartial, isFalse);
    });
  });

  group('legacy cache mapping (mapItemsToCategories)', () {
    final cats = [
      const XtreamCategory(id: '10', name: 'قنوات عربية'),
      const XtreamCategory(id: '20', name: 'رياضة'),
    ];

    test('items map to real ids by group name', () {
      final channels = [
        const Channel(name: 'MBC 1', group: 'قنوات عربية', logo: '', url: 'u1'),
        const Channel(name: 'MBC 2', group: 'قنوات عربية', logo: '', url: 'u2'),
        const Channel(name: 'beIN 1', group: 'رياضة', logo: '', url: 'u3'),
      ];
      final mapped = mapItemsToCategories(channels, (c) => c.group, cats);
      expect(mapped['10'], hasLength(2));
      expect(mapped['20'], hasLength(1));
      expect(mapped.keys, isNot(contains('legacy:قنوات عربية')));
    });

    test('unmatched groups become legacy keys, never dropped', () {
      final channels = [
        const Channel(name: 'X', group: 'مجموعة غريبة', logo: '', url: 'u1'),
      ];
      final mapped = mapItemsToCategories(channels, (c) => c.group, cats);
      expect(mapped['legacy:مجموعة غريبة'], hasLength(1));
    });

    test('empty input maps to an empty map', () {
      expect(
        mapItemsToCategories<Channel>([], (c) => c.group, cats),
        isEmpty,
      );
    });
  });

  group('lazy library with mocked HTTP + mocked docs dir', () {
    late Directory tempDir;
    late List<String> seenUrls;
    late MockClient client;

    const liveCatsJson = '''
[{"category_id":"10","category_name":"قنوات عربية"},
 {"category_id":"20","category_name":"beIN Sports"}]''';
    const vodCatsJson = '''
[{"category_id":"30","category_name":"أفلام عربية"}]''';
    const seriesCatsJson = '''
[{"category_id":"40","category_name":"مسلسلات عربية"}]''';
    const liveStreamsJson = '''
[{"stream_id":"111","name":"MBC 1","stream_icon":"","category_id":"10"},
 {"stream_id":"112","name":"MBC 2","stream_icon":"","category_id":"10"}]''';
    const vodStreamsJson = '''
[{"stream_id":"201","name":"فيلم 1","stream_icon":"","category_id":"30","container_extension":"mp4"}]''';
    const seriesListJson = '''
[{"series_id":"301","name":"مسلسل 1","cover":"","category_id":"40"}]''';

    MockClient buildClient({bool failLiveStreams = false}) {
      return MockClient((request) async {
        final url = request.url.toString();
        seenUrls.add(url);
        if (url.contains('action=get_live_categories')) {
          return http.Response.bytes(utf8.encode(liveCatsJson), 200);
        }
        if (url.contains('action=get_vod_categories')) {
          return http.Response.bytes(utf8.encode(vodCatsJson), 200);
        }
        if (url.contains('action=get_series_categories')) {
          return http.Response.bytes(utf8.encode(seriesCatsJson), 200);
        }
        if (url.contains('action=get_live_streams')) {
          if (failLiveStreams) return http.Response('', 404);
          return http.Response.bytes(utf8.encode(liveStreamsJson), 200);
        }
        if (url.contains('action=get_vod_streams')) {
          return http.Response.bytes(utf8.encode(vodStreamsJson), 200);
        }
        if (url.contains('action=get_series&category_id')) {
          return http.Response.bytes(utf8.encode(seriesListJson), 200);
        }
        return http.Response('', 404);
      });
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('aras_iptv_v15_');
      seenUrls = [];
      client = buildClient();
      TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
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
      TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    LazyLibrary newLibrary() => LazyLibrary(
          service: XtreamService(client: client),
          source: account,
        );

    test('startup makes exactly 3 requests and no stream request', () async {
      final library = newLibrary();
      await library.initialize();

      expect(seenUrls, hasLength(3));
      expect(
        seenUrls.where((u) => u.contains('get_live_categories')),
        hasLength(1),
      );
      expect(
        seenUrls.where((u) => u.contains('get_vod_categories')),
        hasLength(1),
      );
      expect(
        seenUrls.where((u) => u.contains('get_series_categories')),
        hasLength(1),
      );
      expect(
        seenUrls.where((u) => u.contains('get_live_streams')),
        isEmpty,
      );
      expect(
        seenUrls.where((u) => u.contains('get_vod_streams')),
        isEmpty,
      );
      expect(
        seenUrls.where((u) => u.contains('action=get_series&category_id')),
        isEmpty,
      );
      expect(library.liveCategories, hasLength(2));
      expect(library.vodCategories, hasLength(1));
      expect(library.seriesCategories, hasLength(1));
      expect(library.totalChannels, 0); // nothing loaded yet
    });

    test('opening a category costs exactly 1 request, reopening 0',
        () async {
      final library = newLibrary();
      await library.initialize();
      seenUrls.clear();

      final cat = library.liveCategories.firstWhere(
        (c) => c.category.id == '10',
      );
      await library.loadCategory(cat);
      expect(cat.state, CategoryLoadState.loaded);
      expect(cat.channels, hasLength(2));
      expect(cat.channels.first.name, 'MBC 1');
      expect(seenUrls, hasLength(1));
      expect(seenUrls.first, contains('action=get_live_streams'));
      expect(seenUrls.first, contains('category_id=10'));

      // Re-opening: in-memory, no request.
      seenUrls.clear();
      await library.loadCategory(cat);
      expect(seenUrls, isEmpty);
    });

    test('a failed category is marked failed, never a global failure',
        () async {
      client = buildClient(failLiveStreams: true);
      final library = newLibrary();
      await library.initialize();
      final cat = library.liveCategories.firstWhere(
        (c) => c.category.id == '10',
      );
      await library.loadCategory(cat);
      expect(cat.state, CategoryLoadState.failed);
      expect(cat.channels, isEmpty);
      // The other categories are untouched and still openable.
      expect(library.vodCategories.first.state, CategoryLoadState.notLoaded);
      // The failed fetch made exactly ONE attempt (v1.6: no retries
      // inside the fetch — the category screen offers a manual
      // retry instead of hammering).
      expect(
        seenUrls.where((u) => u.contains('action=get_live_streams')),
        hasLength(1),
      );
    });

    test('per-category disk cache: second library loads with 0 requests',
        () async {
      final first = newLibrary();
      await first.initialize();
      final cat = first.liveCategories.firstWhere(
        (c) => c.category.id == '10',
      );
      await first.loadCategory(cat);
      expect(cat.channels, hasLength(2));

      // Fresh library, same docs dir: lists come from disk (0
      // requests) and the category comes from its disk cache.
      seenUrls.clear();
      final second = newLibrary();
      await second.initialize();
      expect(seenUrls, isEmpty);
      final cat2 = second.liveCategories.firstWhere(
        (c) => c.category.id == '10',
      );
      await second.loadCategory(cat2);
      expect(cat2.state, CategoryLoadState.loaded);
      expect(cat2.channels, hasLength(2));
      expect(seenUrls, isEmpty);
    });

    test('category-lists disk cache round-trips and never expires (v1.7)',
        () async {
      final service = XtreamService(client: client);
      const lists = CategoryLists(
        live: [XtreamCategory(id: '10', name: 'قنوات عربية')],
        vod: [],
        series: [],
      );
      await service.saveCategoryLists(account, lists);
      final loaded = await service.loadCachedCategoryLists(account);
      expect(loaded, isNotNull);
      expect(loaded!.live.first.name, 'قنوات عربية');

      // Age the file 30 days: v1.7 removed the 12h TTL, so the
      // cache is still used — lists stay until a manual refresh.
      final file = File(
        '${tempDir.path}/playlist_v3_${cacheSuffix(account.cacheKey)}_categories.json',
      );
      await file.setLastModified(
        DateTime.now().subtract(const Duration(days: 30)),
      );
      final aged = await service.loadCachedCategoryLists(account);
      expect(aged, isNotNull);
      expect(aged!.live.first.name, 'قنوات عربية');
    });

    test('v1.3 partial cache migrates onto real category ids', () async {
      // Seed a v1.3-style cache file (playlist_v3.json, no
      // loaded/failed keys, 814-style partial: channels only).
      final legacy = PlaylistData(
        channels: const [
          Channel(name: 'MBC 1', group: 'قنوات عربية', logo: '', url: 'u1'),
          Channel(name: 'MBC 2', group: 'قنوات عربية', logo: '', url: 'u2'),
          Channel(name: 'X', group: 'مجموعة غريبة', logo: '', url: 'u3'),
        ],
        groups: const ['قنوات عربية', 'مجموعة غريبة'],
        movies: const [],
        movieGroups: const [],
        series: const [],
        seriesGroups: const [],
      );
      final file = File('${tempDir.path}/playlist_v3.json');
      await file.writeAsString(jsonEncode(legacy.toJson()));

      final library = newLibrary();
      await library.initialize();

      // Channels mapped onto the real category id 10 (loaded, no
      // stream request); the unmatched group became a legacy category.
      final arabic = library.liveCategories.firstWhere(
        (c) => c.category.id == '10',
      );
      expect(arabic.state, CategoryLoadState.loaded);
      expect(arabic.channels, hasLength(2));
      final strange = library.liveCategories.firstWhere(
        (c) => c.category.id == 'legacy:مجموعة غريبة',
      );
      expect(strange.isLegacy, isTrue);
      expect(strange.channels, hasLength(1));
      expect(library.totalChannels, 3);
      expect(
        seenUrls.where((u) => u.contains('get_live_streams')),
        isEmpty,
      );
    });

    test('load-all-for-search loads pending categories one by one',
        () async {
      final library = newLibrary();
      await library.initialize();
      seenUrls.clear();
      await library.loadAllForSearch();
      // 4 categories (2 live + 1 vod + 1 series), one request each.
      // The mock returns the same 2 channels for both live categories.
      expect(library.loadedCategoryCount, 4);
      expect(library.totalChannels, 4);
      expect(library.totalMovies, 1);
      expect(library.totalSeries, 1);
      expect(
        seenUrls.where((u) => u.contains('get_live_streams')),
        hasLength(2),
      );
      expect(
        seenUrls.where((u) => u.contains('get_vod_streams')),
        hasLength(1),
      );
      expect(
        seenUrls.where((u) => u.contains('action=get_series&category_id')),
        hasLength(1),
      );
    });

    test('load-all-for-search stops when asked', () async {
      final library = newLibrary();
      await library.initialize();
      final future = library.loadAllForSearch();
      // First category loads immediately; the next ones wait 2s each.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      library.stopLoadAll();
      await future;
      expect(library.loadingAll, isFalse);
      expect(library.loadedCategoryCount, 1);
    });

    test('search covers only loaded categories', () async {      final library = newLibrary();
      await library.initialize();
      expect(library.searchLive('MBC'), isEmpty);
      final cat = library.liveCategories.firstWhere(
        (c) => c.category.id == '10',
      );
      await library.loadCategory(cat);
      expect(library.searchLive('MBC'), hasLength(2));
      expect(library.searchLive('mbc 1'), hasLength(1));
      expect(library.searchLive('غير موجود'), isEmpty);
    });
  });
}
