import 'dart:convert';
import 'dart:io';

import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// v1.6 tests — "nothing plays" fixes + grid/search. All local
/// fixtures, NO live-server calls:
/// - slot helpers: busy blocks, free opens, failed check never blocks
/// - 401 mapping is body-aware (empty body = ServerBusy, auth=0 =
///   credentials)
/// - no retry hammering: 1 attempt per fetch, startup ≤3 list
///   requests even when they fail, no background refresh
/// - grid toggle state, category-name search
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const account = XtreamAccount(
    server: 'http://test:8080',
    username: 'demo',
    password: 'demo',
  );

  String accountJson({int active = 0, int max = 1, int auth = 1}) =>
      jsonEncode({
        'user_info': {
          'username': 'demo',
          'status': 'Active',
          'auth': auth,
          'exp_date': 1814751078,
          'max_connections': max,
          'active_cons': active,
        },
        'server_info': {
          'url': 'http://test:8080',
          'allowed_output_formats': ['m3u8', 'ts'],
        },
      });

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

  group('slot helpers (v1.6)', () {
    test('isSlotBusy is true when active >= max', () async {
      final service = XtreamService(
        client: MockClient((_) async =>
            http.Response.bytes(utf8.encode(accountJson(active: 1)), 200)),
      );
      expect(await service.isSlotBusy(account), isTrue);
    });

    test('isSlotBusy is false when the slot is free', () async {
      final service = XtreamService(
        client: MockClient((_) async =>
            http.Response.bytes(utf8.encode(accountJson(active: 0)), 200)),
      );
      expect(await service.isSlotBusy(account), isFalse);
    });

    test('isSlotBusy is false when the check itself fails', () async {
      // A failed check must never block playback.
      final service = XtreamService(
        client: MockClient((_) async => http.Response('', 500)),
      );
      expect(await service.isSlotBusy(account), isFalse);
    });

    test('waitForFreeSlot returns true once the slot frees', () async {
      var calls = 0;
      final service = XtreamService(
        client: MockClient((_) async {
          // Busy twice, then free.
          final active = calls < 2 ? 1 : 0;
          calls++;
          return http.Response.bytes(
            utf8.encode(accountJson(active: active)),
            200,
          );
        }),
      );
      final free = await service.waitForFreeSlot(
        account,
        interval: const Duration(milliseconds: 10),
        maxPolls: 5,
      );
      expect(free, isTrue);
      expect(calls, 3);
    });

    test('waitForFreeSlot gives up after maxPolls when still busy',
        () async {
      var calls = 0;
      final service = XtreamService(
        client: MockClient((_) async {
          calls++;
          return http.Response.bytes(
            utf8.encode(accountJson(active: 1)),
            200,
          );
        }),
      );
      final free = await service.waitForFreeSlot(
        account,
        interval: const Duration(milliseconds: 10),
        maxPolls: 3,
      );
      expect(free, isFalse);
      expect(calls, 3);
    });

    test('waitForFreeSlot fires onBusy on every busy check', () async {
      var busyCount = 0;
      final service = XtreamService(
        client: MockClient((_) async => http.Response.bytes(
            utf8.encode(accountJson(active: 1)), 200)),
      );
      final free = await service.waitForFreeSlot(
        account,
        interval: const Duration(milliseconds: 10),
        maxPolls: 2,
        onBusy: () => busyCount++,
      );
      expect(free, isFalse);
      expect(busyCount, 2);
    });
  });

  group('401 body mapping (v1.6)', () {
    test('401 with an empty body is ServerBusy, not credentials',
        () async {
      final service = XtreamService(
        client: MockClient((_) async => http.Response('', 401)),
      );
      expect(
        () => service.getAccountInfo(account),
        throwsA(isA<ServerBusyException>()),
      );
      expect(
        () => service.getAccountInfo(account),
        throwsA(isNot(isA<InvalidCredentials>())),
      );
    });

    test('401 with an auth=0 body is InvalidCredentials', () async {
      final service = XtreamService(
        client: MockClient((_) async => http.Response.bytes(
            utf8.encode(accountJson(auth: 0)), 401)),
      );
      expect(
        () => service.getAccountInfo(account),
        throwsA(isA<InvalidCredentials>()),
      );
    });

    test('401 with an auth=1 body is ServerBusy, not credentials',
        () async {
      final service = XtreamService(
        client: MockClient((_) async => http.Response.bytes(
            utf8.encode(accountJson(auth: 1)), 401)),
      );
      expect(
        () => service.getAccountInfo(account),
        throwsA(isA<ServerBusyException>()),
      );
    });

    test('401 with an unparseable body is ServerBusy', () async {
      final service = XtreamService(
        client: MockClient((_) async =>
            http.Response.bytes(utf8.encode('not json'), 401)),
      );
      expect(
        () => service.getAccountInfo(account),
        throwsA(isA<ServerBusyException>()),
      );
    });
  });

  group('no retry hammering (v1.6)', () {
    late Directory tempDir;
    late List<String> seenUrls;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('aras_iptv_v16_');
      seenUrls = [];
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

    MockClient listsClient({int listsStatus = 200, int streamsStatus = 200}) {
      return MockClient((request) async {
        final url = request.url.toString();
        seenUrls.add(url);
        if (url.contains('action=get_live_categories')) {
          return listsStatus == 200
              ? http.Response.bytes(utf8.encode(liveCatsJson), 200)
              : http.Response('', listsStatus);
        }
        if (url.contains('action=get_vod_categories')) {
          return listsStatus == 200
              ? http.Response.bytes(utf8.encode(vodCatsJson), 200)
              : http.Response('', listsStatus);
        }
        if (url.contains('action=get_series_categories')) {
          return listsStatus == 200
              ? http.Response.bytes(utf8.encode(seriesCatsJson), 200)
              : http.Response('', listsStatus);
        }
        if (url.contains('action=get_live_streams')) {
          return streamsStatus == 200
              ? http.Response.bytes(utf8.encode(liveStreamsJson), 200)
              : http.Response('', streamsStatus);
        }
        return http.Response('', 404);
      });
    }

    test('startup with failing lists makes exactly 3 requests', () async {
      // Seed a legacy cache so initialize() never reaches the M3U
      // download path (which uses its own real client).
      final legacy = PlaylistData(
        channels: const [
          Channel(name: 'MBC 1', group: 'قنوات عربية', logo: '', url: 'u1'),
        ],
        groups: const ['قنوات عربية'],
        movies: const [],
        movieGroups: const [],
        series: const [],
        seriesGroups: const [],
      );
      await File('${tempDir.path}/playlist_v3.json')
          .writeAsString(jsonEncode(legacy.toJson()));

      final library = LazyLibrary(
        service: XtreamService(client: listsClient(listsStatus: 500)),
        source: account,
      );
      await library.initialize();

      // One attempt per list — no retries against a refusing server.
      expect(seenUrls, hasLength(3));
      expect(library.listsFailed, isTrue);
      expect(library.totalChannels, 1); // legacy cache still shown
    });

    test('a failing category open makes exactly 1 request', () async {
      final library = LazyLibrary(
        service: XtreamService(
          client: listsClient(listsStatus: 200, streamsStatus: 500),
        ),
        source: account,
      );
      await library.initialize();
      seenUrls.clear();

      final cat = library.liveCategories.firstWhere(
        (c) => c.category.id == '10',
      );
      await library.loadCategory(cat);
      expect(cat.state, CategoryLoadState.failed);
      expect(
        seenUrls.where((u) => u.contains('action=get_live_streams')),
        hasLength(1),
      );
    });

    test('getAccountInfo failing with 500 makes exactly 1 request',
        () async {
      final client = MockClient((request) async {
        seenUrls.add(request.url.toString());
        return http.Response('', 500);
      });
      final service = XtreamService(client: client);
      await expectLater(
        service.getAccountInfo(account),
        throwsA(isA<ServerBusyException>()),
      );
      expect(seenUrls, hasLength(1));
    });

    test('cached lists: initialize makes 0 requests, no background refresh',
        () async {
      final service = XtreamService(client: listsClient());
      await service.saveCategoryLists(
        account,
        const CategoryLists(
          live: [XtreamCategory(id: '10', name: 'قنوات عربية')],
          vod: [],
          series: [],
        ),
      );
      final library = LazyLibrary(service: service, source: account);
      await library.initialize();
      expect(seenUrls, isEmpty);
      expect(library.listsLoaded, isTrue);
      // If any background refresh existed, it would fire here.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(seenUrls, isEmpty);
    });
  });

  group('grid toggle (v1.6)', () {
    test('ItemViewPref starts on list and flips on toggle', () {
      ItemViewPref.current = ItemView.list;
      expect(ItemViewPref.current, ItemView.list);
      ItemViewPref.toggle();
      expect(ItemViewPref.current, ItemView.grid);
      ItemViewPref.toggle();
      expect(ItemViewPref.current, ItemView.list);
      // Leave it on list so other tests are unaffected.
      ItemViewPref.current = ItemView.list;
    });
  });

  group('category-name search (v1.6)', () {
    late Directory tempDir;
    late List<String> seenUrls;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('aras_iptv_v16s_');
      seenUrls = [];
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

    Future<LazyLibrary> readyLibrary() async {
      final client = MockClient((request) async {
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
        return http.Response('', 404);
      });
      final library = LazyLibrary(
        service: XtreamService(client: client),
        source: account,
      );
      await library.initialize();
      return library;
    }

    test('searchCategories matches names, case-insensitively', () async {
      final library = await readyLibrary();
      expect(
        library.searchCategories(CategoryKind.live, 'عربية').map(
              (c) => c.category.id,
            ),
        ['10'],
      );
      expect(
        library.searchCategories(CategoryKind.live, 'sports').map(
              (c) => c.category.id,
            ),
        ['20'],
      );
      expect(
        library.searchCategories(CategoryKind.live, 'SPORTS').map(
              (c) => c.category.id,
            ),
        ['20'],
      );
      expect(
        library.searchCategories(CategoryKind.live, 'غير موجود'),
        isEmpty,
      );
      expect(library.searchCategories(CategoryKind.live, ''), isEmpty);
      expect(library.searchCategories(CategoryKind.live, '   '), isEmpty);
    });

    test('searchCategories needs no network and works unloaded', () async {
      final library = await readyLibrary();
      seenUrls.clear();
      final found = library.searchCategories(CategoryKind.live, 'beIN');
      expect(found, hasLength(1));
      expect(seenUrls, isEmpty);
      // Nothing was loaded, yet the category is findable — unlike
      // item search, which only covers loaded categories.
      expect(library.searchLive('beIN'), isEmpty);
    });
  });
}
