import 'dart:convert';

import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/storage.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// v1.4 tests — all local fixtures, NO live-server calls:
/// error mapping (404/timeout != credentials), account-info parsing,
/// M3U/EPG link building, multi-account storage round-trip, playback
/// URL variant order, per-account cache suffixes, sequential loader
/// progress, and pre-v1.4 cache section-state compatibility.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('error mapping — only a 401 body with auth=0 is bad credentials', () {
    test('HTTP 404 (flood block) is ServerBusy, not credentials', () {
      final e = classifyFetchError(statusCode: 404);
      expect(e, isA<ServerBusyException>());
      expect(e, isNot(isA<InvalidCredentials>()));
    });

    test('HTTP 403 and 5xx are ServerBusy, not credentials', () {
      expect(classifyFetchError(statusCode: 403), isA<ServerBusyException>());
      expect(classifyFetchError(statusCode: 500), isA<ServerBusyException>());
      expect(classifyFetchError(statusCode: 502), isA<ServerBusyException>());
    });

    test('timeout and empty body are ServerBusy, not credentials', () {
      expect(
        classifyFetchError(timedOut: true),
        isA<ServerBusyException>(),
      );
      expect(
        classifyFetchError(emptyBody: true),
        isA<ServerBusyException>(),
      );
    });

    test('HTTP 401 alone is NOT credentials — only a 401 body with auth=0 is', () {
      // v1.6: the panel answers 401 on stream URLs while the single
      // slot is busy, and on API calls during a flood block. A bare
      // status code must never log the user out.
      expect(classifyFetchError(statusCode: 401), isA<ServerBusyException>());
      expect(
        classifyFetchError(statusCode: 401),
        isNot(isA<InvalidCredentials>()),
      );
    });

    test('ServerBusy message tells the user to wait 60 seconds', () {
      const e = ServerBusyException();
      expect(e.message, contains('استنى 60 ثانية'));
    });
  });

  group('AccountInfo parsing', () {
    Map<String, dynamic> fixture({
      Object? expDate = '2027-07-05 10:00:00',
      Object? auth = 1,
      Object? status = 'Active',
      Object? maxCons = 1,
      Object? activeCons = 0,
    }) =>
        {
          'user_info': {
            'username': 'demo_user',
            'password': 'x',
            'auth': auth,
            'status': status,
            'exp_date': expDate,
            'max_connections': maxCons,
            'active_cons': activeCons,
          },
          'server_info': {
            'url': 'http://ipsat.co:2082',
            'allowed_output_formats': ['m3u8', 'ts', 'rtmp'],
          },
        };

    test('exp_date string parses to a DateTime', () {
      final info = AccountInfo.fromJson(fixture());
      expect(info.expiry, DateTime(2027, 7, 5, 10, 0, 0));
      expect(info.username, 'demo_user');
      expect(info.status, 'Active');
      expect(info.auth, isTrue);
      expect(info.maxConnections, 1);
      expect(info.activeConnections, 0);
      expect(info.allowedFormats, ['m3u8', 'ts', 'rtmp']);
      expect(info.serverUrl, 'http://ipsat.co:2082');
      expect(info.isValid, isTrue);
    });

    test('exp_date as epoch int parses to a DateTime', () {
      final epoch = DateTime(2027, 7, 5, 10).millisecondsSinceEpoch ~/ 1000;
      final info = AccountInfo.fromJson(fixture(expDate: epoch));
      expect(info.expiry, DateTime(2027, 7, 5, 10));
    });

    test('missing exp_date means never expires', () {
      final info = AccountInfo.fromJson(fixture(expDate: null));
      expect(info.expiry, isNull);
      expect(info.isValid, isTrue);
    });

    test('auth=0 or non-Active status is invalid', () {
      expect(
        AccountInfo.fromJson(fixture(auth: 0)).isValid,
        isFalse,
      );
      expect(
        AccountInfo.fromJson(fixture(status: 'Expired')).isValid,
        isFalse,
      );
    });

    test('string numbers parse (max_connections "2")', () {
      final info = AccountInfo.fromJson(
        fixture(maxCons: '2', activeCons: '1'),
      );
      expect(info.maxConnections, 2);
      expect(info.activeConnections, 1);
    });
  });

  group('M3U / EPG link builders (converter)', () {
    test('buildM3uLink matches the verified server formula', () {
      expect(
        buildM3uLink(
          server: 'http://ipsat.co:2082',
          username: 'user',
          password: 'pass',
        ),
        'http://ipsat.co:2082/get.php?username=user&password=pass&type=m3u_plus&output=ts',
      );
    });

    test('buildEpgLink matches the verified server formula', () {
      expect(
        buildEpgLink(
          server: 'http://ipsat.co:2082',
          username: 'user',
          password: 'pass',
        ),
        'http://ipsat.co:2082/xmltv.php?username=user&password=pass',
      );
    });
  });

  group('SavedAccount / AppSettings JSON round-trip', () {
    test('Xtream account survives JSON', () {
      const a = SavedAccount(
        kind: 'xtream',
        server: 'http://s:8080',
        username: 'u1',
        password: 'p1',
      );
      final back = SavedAccount.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(a.toJson()))),
      );
      expect(back.kind, 'xtream');
      expect(back.server, 'http://s:8080');
      expect(back.username, 'u1');
      expect(back.password, 'p1');
      expect(back.identityKey, 'xtream|http://s:8080|u1');
      expect(back.toSource(), isA<XtreamAccount>());
    });

    test('M3U account survives JSON', () {
      final a = SavedAccount.m3u('http://s/get.php?username=u&password=p');
      final back = SavedAccount.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(a.toJson()))),
      );
      expect(back.kind, 'm3u');
      expect(back.m3uUrl, 'http://s/get.php?username=u&password=p');
      expect(back.identityKey, 'm3u|http://s/get.php?username=u&password=p');
      expect(back.toSource(), isA<M3uAccount>());
    });

    test('AppSettings round-trips and defaults are sane', () {
      const defaults = AppSettings();
      expect(defaults.streamFormat, StreamFormat.auto);

      const custom = AppSettings(
        streamFormat: StreamFormat.ts,
      );
      final back = AppSettings.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(custom.toJson()))),
      );
      expect(back.streamFormat, StreamFormat.ts);
      expect(back.copyWith(streamFormat: StreamFormat.m3u8).streamFormat,
          StreamFormat.m3u8);
    });

    test('AppSettings.fromJson tolerates corrupt values', () {
      final back = AppSettings.fromJson({'streamFormat': 'bogus'});
      expect(back.streamFormat, StreamFormat.auto);
    });

    test('AppSettings.fromJson ignores the removed autoRefresh key', () {
      // v1.6 removed the auto-refresh setting (refresh is manual
      // only now); old stored JSON carrying the key still parses.
      final back = AppSettings.fromJson({
        'streamFormat': 'm3u8',
        'autoRefresh': false,
      });
      expect(back.streamFormat, StreamFormat.m3u8);
    });
  });

  group('playbackUrls variant order', () {
    const item = PlayableItem(
      kind: PlayableKind.live,
      name: 'MBC 1 HD',
      url: 'http://ipsat.co:2082/user/pass/111',
    );

    test('auto tries the plain URL first, then .ts, then .m3u8', () {
      expect(
        playbackUrls(item, StreamFormat.auto),
        [
          'http://ipsat.co:2082/user/pass/111',
          'http://ipsat.co:2082/user/pass/111.ts',
          'http://ipsat.co:2082/user/pass/111.m3u8',
        ],
      );
    });

    test('ts preference puts .ts first', () {
      final urls = playbackUrls(item, StreamFormat.ts);
      expect(urls.first, 'http://ipsat.co:2082/user/pass/111.ts');
      expect(urls, hasLength(3));
    });

    test('m3u8 preference puts .m3u8 first', () {
      final urls = playbackUrls(item, StreamFormat.m3u8);
      expect(urls.first, 'http://ipsat.co:2082/user/pass/111.m3u8');
      expect(urls, hasLength(3));
    });

    test('allowVariants=false returns only the listed URL', () {
      expect(
        playbackUrls(item, StreamFormat.ts, allowVariants: false),
        ['http://ipsat.co:2082/user/pass/111'],
      );
    });

    test('a URL already ending in .ts is de-duplicated', () {
      const tsItem = PlayableItem(
        kind: PlayableKind.live,
        name: 'X',
        url: 'http://s/u/p/111.ts',
      );
      // The plain URL IS the .ts URL here, so de-dup leaves 2 variants.
      final urls = playbackUrls(tsItem, StreamFormat.ts);
      expect(urls, [
        'http://s/u/p/111.ts',
        'http://s/u/p/111.m3u8',
      ]);
    });
  });

  group('cacheSuffix', () {
    test('deterministic, 8 hex chars, differs per account', () {
      final a = cacheSuffix('xtream|http://s1|user1');
      final b = cacheSuffix('xtream|http://s1|user1');
      final c = cacheSuffix('xtream|http://s1|user2');
      expect(a, b);
      expect(a, isNot(c));
      expect(a.length, 8);
      expect(RegExp(r'^[0-9a-f]{8}$').hasMatch(a), isTrue);
    });
  });

  group('fetchPerCategory sequential progress (v1.4)', () {
    test('ticks are forward-only and a skip ticks exactly once', () async {
      var done = 0;
      final seen = <int>[];
      final results = await fetchPerCategory<int>(
        ids: ['a', 'b', 'c', 'd'],
        fetchOne: (id) async {
          if (id == 'b') throw Exception('flood block');
          return [id.codeUnitAt(0)];
        },
        onCategoryDone: () {
          done++;
          seen.add(done);
        },
        interRequestDelay: Duration.zero,
      );
      expect(results, [97, 99, 100]); // a, c, d — b skipped
      expect(done, 4);
      expect(seen, [1, 2, 3, 4]); // strictly increasing, one tick each
    });

    test('requests run one at a time, in order', () async {
      final order = <String>[];
      var concurrent = 0;
      var maxConcurrent = 0;
      await fetchPerCategory<int>(
        ids: ['1', '2', '3'],
        fetchOne: (id) async {
          concurrent++;
          if (concurrent > maxConcurrent) maxConcurrent = concurrent;
          order.add(id);
          await Future<void>.delayed(const Duration(milliseconds: 5));
          concurrent--;
          return [1];
        },
        onCategoryDone: () {},
        interRequestDelay: Duration.zero,
      );
      expect(order, ['1', '2', '3']);
      expect(maxConcurrent, 1); // never parallel
    });
  });

  group('PlaylistData pre-v1.4 cache compatibility', () {
    test('v1.3 partial cache (814/0/0) flags empty sections failed', () {
      final data = PlaylistData.fromJson({
        'channels': [
          {'name': 'MBC 1', 'group': 'عربي', 'logo': '', 'url': 'http://x/1'},
        ],
        'movies': [],
        'series': [],
      });
      expect(data.loadedSections, {'live'});
      expect(data.failedSections, {'movies', 'series'});
    });

    test('v1.4 cache keeps its stored section state', () {
      final data = PlaylistData.fromJson({
        'channels': [],
        'movies': [],
        'series': [],
        'loaded': ['live', 'movies', 'series'],
        'failed': [],
      });
      expect(data.loadedSections, {'live', 'movies', 'series'});
      expect(data.failedSections, isEmpty);
    });
  });

  group('multi-account storage round-trip (mocked secure storage)', () {
    const channelName = 'plugins.it_nomads.com/flutter_secure_storage';
    final store = <String, String>{};
    late MethodChannel channel;

    setUpAll(() {
      channel = const MethodChannel(channelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map?;
        switch (call.method) {
          case 'read':
            return store[args?['key'] as String?];
          case 'write':
            store[args?['key'] as String? ?? ''] =
                args?['value'] as String? ?? '';
            return null;
          case 'delete':
            store.remove(args?['key'] as String?);
            return null;
          case 'deleteAll':
            store.clear();
            return null;
          case 'readAll':
            return Map<String, String>.from(store);
          case 'containsKey':
            return store.containsKey(args?['key'] as String?);
          default:
            return null;
        }
      });
    });

    tearDownAll(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    setUp(() => store.clear());

    test('save two accounts, loadAll returns both, switch active', () async {
      const a1 = XtreamAccount(
        server: 'http://s1:8080',
        username: 'u1',
        password: 'p1',
      );
      const a2 = XtreamAccount(
        server: 'http://s2:8080',
        username: 'u2',
        password: 'p2',
      );
      await CredStorage.saveAccount(SavedAccount.xtream(a1));
      await CredStorage.saveAccount(SavedAccount.xtream(a2));
      // The second save becomes active.
      expect((await CredStorage.loadActive())?.label, contains('u2'));
      final all = await CredStorage.loadAll();
      expect(all, hasLength(2));
      expect(all.map((a) => a.username), ['u1', 'u2']);

      await CredStorage.setActive(0);
      expect((await CredStorage.loadActive())?.label, contains('u1'));

      // Re-saving the same identity updates in place, no duplicate.
      await CredStorage.saveAccount(
        const SavedAccount(
          kind: 'xtream',
          server: 'http://s1:8080',
          username: 'u1',
          password: 'newpass',
        ),
      );
      final after = await CredStorage.loadAll();
      expect(after, hasLength(2));
      expect(after.first.password, 'newpass');
    });

    test('removeAccount keeps the active index valid', () async {
      await CredStorage.saveAccount(
        const SavedAccount(
          kind: 'xtream',
          server: 'http://s1',
          username: 'u1',
          password: 'p1',
        ),
      );
      await CredStorage.saveAccount(
        const SavedAccount(
          kind: 'xtream',
          server: 'http://s2',
          username: 'u2',
          password: 'p2',
        ),
      );
      await CredStorage.saveAccount(
        SavedAccount.m3u('http://s3/list.m3u'),
      );
      expect((await CredStorage.loadAll()).length, 3);
      await CredStorage.removeAccount(1);
      final remaining = await CredStorage.loadAll();
      expect(remaining.map((a) => a.label), hasLength(2));
      // Active was the M3U account (index 2); after removing index 1
      // it shifts to 1 and stays the active one.
      expect(await CredStorage.loadActive(), isA<M3uAccount>());
    });

    test('legacy single-account keys migrate into the list', () async {
      store['xt_server'] = 'http://legacy:8080';
      store['xt_username'] = 'olduser';
      store['xt_password'] = 'oldpass';
      final all = await CredStorage.loadAll();
      expect(all, hasLength(1));
      expect(all.first.username, 'olduser');
      // Legacy keys are deleted after migration.
      expect(store.containsKey('xt_server'), isFalse);
      expect(store.containsKey('xt_username'), isFalse);
      expect(store.containsKey('xt_password'), isFalse);
    });

    test('SettingsStore round-trips through secure storage', () async {
      await SettingsStore.save(
        const AppSettings(streamFormat: StreamFormat.m3u8),
      );
      final loaded = await SettingsStore.load();
      expect(loaded.streamFormat, StreamFormat.m3u8);
    });
  });
}
