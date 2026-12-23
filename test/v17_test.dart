import 'dart:convert';
import 'dart:io';

import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/widgets/poster.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// v1.7 tests — "مستخدم ثاني عالخساب", Netflix-style home,
/// posters, and caches that NEVER expire. All local fixtures, NO
/// live-server calls:
/// - busy messages are the user's exact words
/// - a 30-day-old cache is still used (category lists, per-category
///   items, legacy JSON, M3U file) — no auto re-fetch
/// - PosterImage falls back to a static icon for an empty URL and
///   for a failing image URL (no crash, no retry loop)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const account = XtreamAccount(
    server: 'http://test:8080',
    username: 'demo',
    password: 'demo',
  );

  group('busy messages (v1.7)', () {
    test('waiting message is the user\'s exact words', () {
      expect(
        busyWaitingMessage,
        'مستخدم ثاني عالخساب — عم نستنى تفضى الخانة...',
      );
    });

    test('still-busy message is the user\'s exact words', () {
      expect(
        busyStillMessage,
        'مستخدم ثاني عالخساب — جرّب بعد شوي',
      );
    });

    test('both messages name the second user on the account', () {
      expect(busyWaitingMessage, contains('مستخدم ثاني عالخساب'));
      expect(busyStillMessage, contains('مستخدم ثاني عالخساب'));
    });
  });

  group('caches never expire (v1.7)', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('aras_iptv_v17_');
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

    Future<void> ageFile(File file, {int days = 30}) async {
      await file.setLastModified(
        DateTime.now().subtract(Duration(days: days)),
      );
    }

    test('30-day-old category lists are still used, 0 requests',
        () async {
      final seenUrls = <String>[];
      final service = XtreamService(
        client: MockClient((request) async {
          seenUrls.add(request.url.toString());
          return http.Response('', 404);
        }),
      );
      await service.saveCategoryLists(
        account,
        const CategoryLists(
          live: [XtreamCategory(id: '10', name: 'قنوات عربية')],
          vod: [XtreamCategory(id: '30', name: 'أفلام عربية')],
          series: [XtreamCategory(id: '40', name: 'مسلسلات عربية')],
        ),
      );
      final file = File(
        '${tempDir.path}/playlist_v3_${cacheSuffix(account.cacheKey)}_categories.json',
      );
      await ageFile(file);

      final loaded = await service.loadCachedCategoryLists(account);
      expect(loaded, isNotNull);
      expect(loaded!.live.map((c) => c.id), ['10']);
      expect(loaded.vod.map((c) => c.id), ['30']);
      expect(loaded.series.map((c) => c.id), ['40']);
      expect(seenUrls, isEmpty);
    });

    test('30-day-old per-category items are still used, 0 requests',
        () async {
      final service = XtreamService(
        client: MockClient((_) async => http.Response('', 404)),
      );
      await service.saveCategoryCache<Channel>(
        account,
        CategoryKind.live,
        '10',
        const [
          Channel(name: 'MBC 1', group: 'قنوات عربية', logo: '', url: 'u1'),
        ],
        (c) => c.toJson(),
      );
      final file = File(
        '${tempDir.path}/playlist_v3_${cacheSuffix(account.cacheKey)}_cat_live_10.json',
      );
      await ageFile(file);

      final items = await service.loadCategoryCache<Channel>(
        account,
        CategoryKind.live,
        '10',
        Channel.fromJson,
      );
      expect(items, isNotNull);
      expect(items!.map((c) => c.name), ['MBC 1']);
    });

    test('initialize() with 30-day-old caches makes 0 requests',
        () async {
      final seenUrls = <String>[];
      final service = XtreamService(
        client: MockClient((request) async {
          seenUrls.add(request.url.toString());
          return http.Response('', 404);
        }),
      );
      await service.saveCategoryLists(
        account,
        const CategoryLists(
          live: [XtreamCategory(id: '10', name: 'قنوات عربية')],
          vod: [],
          series: [],
        ),
      );
      await ageFile(File(
        '${tempDir.path}/playlist_v3_${cacheSuffix(account.cacheKey)}_categories.json',
      ));
      // Legacy full cache (v1.3 JSON), also 30 days old.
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
      final legacyFile = File('${tempDir.path}/playlist_v3.json');
      await legacyFile.writeAsString(jsonEncode(legacy.toJson()));
      await ageFile(legacyFile);

      final library = LazyLibrary(service: service, source: account);
      await library.initialize();
      expect(seenUrls, isEmpty);
      expect(library.listsLoaded, isTrue);
      // The old cache's channel is imported, not re-fetched.
      expect(library.totalChannels, 1);
    });

    test('30-day-old M3U file is still used, 0 requests', () async {
      const m3u = '''
#EXTM3U
#EXTINF:-1 tvg-name="MBC 1 HD" tvg-logo="" group-title="قنوات عربية",MBC 1 HD
http://server/123/456/789
''';
      final file = File(
        '${tempDir.path}/playlist_v2_${cacheSuffix(account.cacheKey)}.m3u',
      );
      await file.writeAsString(m3u);
      await ageFile(file);
      final seenUrls = <String>[];
      final service = XtreamService(
        client: MockClient((request) async {
          seenUrls.add(request.url.toString());
          return http.Response('', 404);
        }),
      );

      final data = await service.fetchPlaylist(account);
      expect(data.channels, hasLength(1));
      expect(data.channels.first.name, 'MBC 1 HD');
      expect(seenUrls, isEmpty);
    });
  });

  group('poster fallback (v1.7)', () {
    testWidgets('empty poster URL shows the static icon immediately',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PosterImage(url: '', width: 110, height: 165),
          ),
        ),
      );
      await tester.pump();
      expect(find.byIcon(Icons.movie_rounded), findsOneWidget);
      expect(find.byType(CachedNetworkImage), findsNothing);
    });

    testWidgets('failing poster URL falls back to the static icon',
        (tester) async {
      // Nothing listens on port 9: the download fails immediately
      // (connection refused) and must show the fallback, not spin
      // or crash.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PosterImage(
              url: 'http://127.0.0.1:9/poster.jpg',
              width: 110,
              height: 165,
              fallbackIcon: Icons.tv_rounded,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byIcon(Icons.tv_rounded), findsOneWidget);
    });

    testWidgets('PosterCard shows the name under the poster',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PosterCard(
              name: 'فيلم تجريبي',
              posterUrl: '',
              fallbackIcon: Icons.movie_rounded,
              onTap: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('فيلم تجريبي'), findsOneWidget);
      expect(find.byIcon(Icons.movie_rounded), findsOneWidget);
    });
  });
}
