import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aras_iptv/db.dart';
import 'package:aras_iptv/db_library.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/screens/home_screen.dart';
import 'package:aras_iptv/sync_engine.dart';
import 'package:aras_iptv/widgets/channel_panel.dart';
import 'package:aras_iptv/widgets/epg_box.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v3.0.2 channel-EPG-panel tests (item 4). Local fixtures only, no
/// live panel requests, no real playback:
///
/// - (c) EPG channel-id plumbing: [Channel.epgChannelId] round-trip,
///   [parseLiveStreams] + [liveRow] flow, the pure resolver
///   [resolveEpgChannelId] (stored-id / name-fallback / no-match),
///   and [AppDatabase.resolveEpgChannelIdFor] against a real FFI
///   SQLite database (including [liveInCategory]/[searchLive]
///   returning the stored id).
/// - Mini-player pure helpers: [isTsStyleStreamUrl],
///   [MiniPlayerSession] (one TS→HLS switch) and
///   [switchMiniPlayerStream] (stop-before-open order). The real
///   [ChannelMiniPlayer] cannot be pumped in `flutter test` on this
///   host: constructing media_kit's Player needs native libmpv
///   (same wall as the full player — see test/v302_player_test.dart).
/// - [ChannelEpgPanel] widget tests with a fake video surface +
///   fake EPG query: now/next from fixtures, missing-EPG line,
///   close button, switching channels.
/// - [LiveTab] widget tests (M3U fixture library, same pattern as
///   test/v302_shell_test.dart): play icons removed from channel
///   rows, tap opens the panel, tapping another channel switches
///   it, close button, "ملل" opens the panel, fullscreen hands the
///   channel + resolved id to the shell, leaving the tab closes
///   the panel.
/// - Category-screen channel taps (item 4 gap fix): [DbCategoryScreen]
///   (Xtream) and [CategoryScreen] (M3U) hand the channel + resolved
///   EPG id to `onPlayChannel` — the seam the shell wires to
///   `PlayerScreen` via `_openChannelFullscreen` — instead of the
///   bare `onPlay` path that left the in-player EPG button with no
///   data. The real [DbLibrary.resolvePanelEpgId] is covered against
///   FFI SQLite below; the widget tests use a stub library because
///   FFI work inside a testWidgets (FakeAsync) zone hangs (see the
///   v3.0.1 Fix 3d note in test/v302_shell_test.dart). A full
///   [PlayerScreen] pump is impossible on this host (native libmpv
///   missing — see test/v302_player_test.dart), so the handover
///   callback is the verified seam, same as the LiveTab fullscreen
///   test above.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const account = XtreamAccount(
    server: 'http://test:8080',
    username: 'demo',
    password: 'demo',
  );

  // --- (c) model + parse + row mapping -----------------------------
  group('Item 4c: Channel.epgChannelId plumbing', () {
    test('fromJson reads the panel epg_channel_id field', () {
      final c = Channel.fromJson({
        'name': 'MBC 1 HD',
        'group': 'قنوات عربية',
        'logo': '',
        'url': 'http://test:8080/demo/demo/101',
        'streamId': 101,
        'categoryId': '10',
        'epg_channel_id': 'mbc1.ae',
      });
      expect(c.epgChannelId, 'mbc1.ae');
    });

    test('fromJson accepts the cache epgChannelId key, defaults to empty',
        () {
      final cached = Channel.fromJson({
        'name': 'MBC 1 HD',
        'group': 'قنوات عربية',
        'logo': '',
        'url': 'http://x/101',
        'epgChannelId': 'mbc1.ae',
      });
      expect(cached.epgChannelId, 'mbc1.ae');
      final missing = Channel.fromJson({
        'name': 'MBC 1 HD',
        'group': 'قنوات عربية',
        'logo': '',
        'url': 'http://x/101',
      });
      expect(missing.epgChannelId, '');
    });

    test('toJson/fromJson round-trips the epg id', () {
      const c = Channel(
        name: 'MBC 1 HD',
        group: 'قنوات عربية',
        logo: '',
        url: 'http://x/101',
        streamId: 101,
        categoryId: '10',
        epgChannelId: 'mbc1.ae',
      );
      expect(Channel.fromJson(c.toJson()).epgChannelId, 'mbc1.ae');
    });

    test('parseLiveStreams flows epg_channel_id through', () {
      const json = '''
[{"stream_id":101,"name":"MBC 1 HD","stream_icon":"","category_id":"10","epg_channel_id":"mbc1.ae"},
 {"stream_id":102,"name":"MBC 2","stream_icon":"","category_id":"10"}]''';
      final channels =
          parseLiveStreams(jsonDecode(json), account, {'10': 'قنوات عربية'});
      expect(channels, hasLength(2));
      expect(channels[0].epgChannelId, 'mbc1.ae');
      expect(channels[1].epgChannelId, '');
    });

    test('liveRow stores the channel epg id (no hardcoded empty)', () {
      const c = Channel(
        name: 'MBC 1 HD',
        group: 'قنوات عربية',
        logo: '',
        url: 'http://x/101',
        streamId: 101,
        categoryId: '10',
        epgChannelId: 'mbc1.ae',
      );
      expect(liveRow(c)['epg_channel_id'], 'mbc1.ae');
      expect(
        liveRow(const Channel(name: 'X', group: 'g', logo: '', url: 'u'))
            ['epg_channel_id'],
        '',
      );
    });

    test('parseListRows (sync path) keeps the epg id in the DB row', () {
      const json = '''
[{"stream_id":101,"name":"MBC 1 HD","stream_icon":"","category_id":"10","epg_channel_id":"mbc1.ae"}]''';
      final rows = parseListRows(
        SyncLists.liveStreams,
        Uint8List.fromList(utf8.encode(json)),
        account,
      );
      expect(rows, hasLength(1));
      expect(rows.first['epg_channel_id'], 'mbc1.ae');
    });
  });

  // --- (c) pure resolver --------------------------------------------
  group('Item 4c: resolveEpgChannelId (pure)', () {
    const epgChannels = [
      {'channel_id': 'c1', 'display_name': 'MBC 1 HD'},
      {'channel_id': 'c2', 'display_name': 'Channel Two'},
    ];

    test('stored-id path wins, no lookup needed', () {
      expect(
        resolveEpgChannelId(
          storedId: 'mbc1.ae',
          channelName: 'MBC 1 HD',
          epgChannels: epgChannels,
        ),
        'mbc1.ae',
      );
      // Even when the stored id is NOT in epg_channels, it wins:
      // the panel's own id is authoritative.
      expect(
        resolveEpgChannelId(
          storedId: 'unknown.id',
          channelName: 'No Such Channel',
          epgChannels: epgChannels,
        ),
        'unknown.id',
      );
    });

    test('name fallback matches trimmed + case-insensitive', () {
      expect(
        resolveEpgChannelId(
          storedId: '',
          channelName: '  mbc 1 hd ',
          epgChannels: epgChannels,
        ),
        'c1',
      );
      expect(
        resolveEpgChannelId(
          storedId: '',
          channelName: 'CHANNEL TWO',
          epgChannels: epgChannels,
        ),
        'c2',
      );
    });

    test('no match returns null', () {
      expect(
        resolveEpgChannelId(
          storedId: '',
          channelName: 'No Such Channel',
          epgChannels: epgChannels,
        ),
        isNull,
      );
      expect(
        resolveEpgChannelId(
          storedId: '',
          channelName: 'No Such Channel',
          epgChannels: const [],
        ),
        isNull,
      );
    });

    test('empty channel name returns null', () {
      expect(
        resolveEpgChannelId(
          storedId: '',
          channelName: '   ',
          epgChannels: epgChannels,
        ),
        isNull,
      );
    });
  });

  // --- (c) resolver + reads against real FFI SQLite -----------------
  group('Item 4c: resolveEpgChannelIdFor (real FFI SQLite)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v302_epg_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
      await db.raw.insert(
        'categories',
        categoryRow('live', const XtreamCategory(id: '10', name: 'قنوات عربية')),
      );
      await db.raw.insert(
        'live_streams',
        liveRow(const Channel(
          name: 'MBC 1 HD',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://test:8080/demo/demo/101',
          streamId: 101,
          categoryId: '10',
          epgChannelId: '',
        )),
      );
      await db.raw.insert(
        'live_streams',
        liveRow(const Channel(
          name: 'MBC 2',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://test:8080/demo/demo/102',
          streamId: 102,
          categoryId: '10',
          epgChannelId: 'mbc2.ae',
        )),
      );
      await db.replaceEpg(
        [
          {'channel_id': 'c1', 'display_name': 'MBC 1 HD'},
          {'channel_id': 'c2', 'display_name': 'Other Channel'},
        ],
        [],
      );
    });

    tearDown(() async {
      await db.close();
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('stored-id path returns the stored id without a lookup', () async {
      expect(
        await db.resolveEpgChannelIdFor(const Channel(
          name: 'MBC 2',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://x/102',
          epgChannelId: 'mbc2.ae',
        )),
        'mbc2.ae',
      );
    });

    test('name fallback resolves the pre-sync row (stored id empty)',
        () async {
      expect(
        await db.resolveEpgChannelIdFor(const Channel(
          name: 'MBC 1 HD',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://x/101',
        )),
        'c1',
      );
    });

    test('name fallback is trimmed + case-insensitive', () async {
      expect(
        await db.resolveEpgChannelIdFor(const Channel(
          name: '  mbc 1 hd ',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://x/101',
        )),
        'c1',
      );
    });

    test('no match returns null', () async {
      expect(
        await db.resolveEpgChannelIdFor(const Channel(
          name: 'No Such Channel',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://x/999',
        )),
        isNull,
      );
    });

    test('liveInCategory returns the stored epg id', () async {
      final channels = await db.liveInCategory('10');
      expect(channels, hasLength(2));
      final mbc2 = channels.firstWhere((c) => c.name == 'MBC 2');
      expect(mbc2.epgChannelId, 'mbc2.ae');
      final mbc1 = channels.firstWhere((c) => c.name == 'MBC 1 HD');
      expect(mbc1.epgChannelId, '');
    });

    test('searchLive returns the stored epg id', () async {
      final found = await db.searchLive('MBC 2');
      expect(found, hasLength(1));
      expect(found.first.epgChannelId, 'mbc2.ae');
    });
  });

  // --- Mini-player pure helpers --------------------------------------
  group('Item 4b: mini-player session (pure, no libmpv)', () {
    test('isTsStyleStreamUrl: .ts and no-extension live URLs are TS-style',
        () {
      expect(
        isTsStyleStreamUrl(
          'http://s/u/p/101.ts',
          PlayableKind.live,
        ),
        isTrue,
      );
      expect(
        isTsStyleStreamUrl('http://s/u/p/101', PlayableKind.live),
        isTrue,
      );
      expect(
        isTsStyleStreamUrl(
          'http://s/u/p/101.m3u8',
          PlayableKind.live,
        ),
        isFalse,
      );
      expect(
        isTsStyleStreamUrl(
          'http://s/movie/u/p/201.mkv',
          PlayableKind.movie,
        ),
        isFalse,
      );
      // Query strings are ignored.
      expect(
        isTsStyleStreamUrl(
          'http://s/u/p/101.ts?token=abc',
          PlayableKind.live,
        ),
        isTrue,
      );
    });

    test('MiniPlayerSession: one TS→HLS switch, then no more', () {
      final session = MiniPlayerSession();
      session.begin(
        [
          'http://s/u/p/101',
          'http://s/u/p/101.ts',
          'http://s/u/p/101.m3u8',
        ],
        'http://s/u/p/101',
      );
      expect(session.hlsTarget(), 'http://s/u/p/101.m3u8');
      session.markSwitched('http://s/u/p/101.m3u8');
      expect(session.hlsTarget(), isNull);
    });

    test('MiniPlayerSession: already-HLS never switches', () {
      final session = MiniPlayerSession();
      session.begin(
        ['http://s/u/p/101.m3u8'],
        'http://s/u/p/101.m3u8',
      );
      expect(session.hlsTarget(), isNull);
    });

    test('MiniPlayerSession: no .m3u8 form means no switch', () {
      final session = MiniPlayerSession();
      session.begin(
        ['http://s/u/p/101', 'http://s/u/p/101.ts'],
        'http://s/u/p/101',
      );
      expect(session.hlsTarget(), isNull);
    });

    test('switchMiniPlayerStream stops the old stream before opening',
        () async {
      final order = <String>[];
      await switchMiniPlayerStream(
        stop: () async => order.add('stop'),
        open: () async => order.add('open'),
      );
      expect(order, ['stop', 'open']);
    });
  });

  // --- ChannelEpgPanel widget (fake video + fake EPG) ---------------
  group('Item 4b: ChannelEpgPanel widget', () {
    final now = DateTime(2026, 10, 28, 12, 0);
    int at(int hour, [int minute = 0]) =>
        DateTime(2026, 10, 28, hour, minute).millisecondsSinceEpoch ~/
        1000;

    Map<String, Object?> row(String title, int start, int stop) => {
          'id': title.hashCode,
          'channel_id': 'c1',
          'start': start,
          'stop': stop,
          'title': title,
          'description': '',
        };

    const mbc1 = Channel(
      name: 'MBC 1 HD',
      group: 'قنوات عربية',
      logo: '',
      url: 'http://test:8080/demo/demo/101',
      streamId: 101,
      categoryId: '10',
      epgChannelId: 'c1',
    );
    const mbc2 = Channel(
      name: 'MBC 2',
      group: 'قنوات عربية',
      logo: '',
      url: 'http://test:8080/demo/demo/102',
      streamId: 102,
      categoryId: '10',
      epgChannelId: 'c2',
    );

    Widget wrap(ChannelEpgPanel panel) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 600,
              child: panel,
            ),
          ),
        );

    Widget fakeVideo(Channel channel) => Container(
          color: Colors.black,
          alignment: Alignment.center,
          child: Text('VIDEO:${channel.name}'),
        );

    testWidgets('shows mini player + now/next from fixtures',
        (tester) async {
      await tester.pumpWidget(wrap(ChannelEpgPanel(
        channel: mbc1,
        epgChannelId: 'c1',
        queryProgrammes: (_, _, _) async => [
          row('الأخبار', at(11), at(12, 30)),
          row('مسلسل الظل', at(12, 30), at(13)),
          row('فيلم المساء', at(13), at(14)),
        ],
        video: fakeVideo(mbc1),
        onClose: () {},
        now: () => now,
      )));
      await tester.pumpAndSettle();
      expect(find.text('VIDEO:MBC 1 HD'), findsOneWidget);
      expect(find.text('الأخبار'), findsOneWidget);
      expect(find.text('مسلسل الظل'), findsOneWidget);
      expect(find.text('الآن'), findsOneWidget);
      expect(find.text(noEpgMessage), findsNothing);
    });

    testWidgets('missing EPG shows the exact no-data line, video stays',
        (tester) async {
      await tester.pumpWidget(wrap(ChannelEpgPanel(
        channel: mbc1,
        epgChannelId: '',
        queryProgrammes: (_, _, _) async => const [],
        video: fakeVideo(mbc1),
        onClose: () {},
        now: () => now,
      )));
      await tester.pumpAndSettle();
      expect(find.text(noEpgMessage), findsOneWidget);
      expect(find.text('VIDEO:MBC 1 HD'), findsOneWidget);
    });

    testWidgets('close button fires onClose', (tester) async {
      var closed = false;
      await tester.pumpWidget(wrap(ChannelEpgPanel(
        channel: mbc1,
        epgChannelId: 'c1',
        queryProgrammes: (_, _, _) async => const [],
        video: fakeVideo(mbc1),
        onClose: () => closed = true,
        now: () => now,
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close_rounded));
      expect(closed, isTrue);
    });

    testWidgets('switching channels reloads the EPG box', (tester) async {
      Future<List<Map<String, Object?>>> query(
        String id,
        int _,
        int _,
      ) async =>
          id == 'c1'
              ? [row('الأخبار', at(11), at(12, 30))]
              : [row('فيلم أجنبي', at(11), at(12, 30))];
      await tester.pumpWidget(wrap(ChannelEpgPanel(
        channel: mbc1,
        epgChannelId: 'c1',
        queryProgrammes: query,
        video: fakeVideo(mbc1),
        onClose: () {},
        now: () => now,
      )));
      await tester.pumpAndSettle();
      expect(find.text('الأخبار'), findsOneWidget);
      await tester.pumpWidget(wrap(ChannelEpgPanel(
        channel: mbc2,
        epgChannelId: 'c2',
        queryProgrammes: query,
        video: fakeVideo(mbc2),
        onClose: () {},
        now: () => now,
      )));
      await tester.pumpAndSettle();
      expect(find.text('فيلم أجنبي'), findsOneWidget);
      expect(find.text('الأخبار'), findsNothing);
      expect(find.text('VIDEO:MBC 2'), findsOneWidget);
    });
  });

  // --- LiveTab widget (M3U fixture library, no FFI) -----------------
  group('Item 4: LiveTab panel behaviour', () {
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
      lib.listsLoaded = true;
      return lib;
    }

    /// Fake video surface for the panel: shows the channel name and
    /// a fullscreen button wired to the panel's fullscreen callback.
    Widget fakeVideo(Channel channel, VoidCallback onFullscreen) =>
        Container(
          color: Colors.black,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text('VIDEO:${channel.name}'),
              IconButton(
                icon: const Icon(Icons.fullscreen_rounded),
                tooltip: 'ملء الشاشة',
                onPressed: onFullscreen,
              ),
            ],
          ),
        );

    Future<void> pumpTab(WidgetTester tester, Widget child) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            resizeToAvoidBottomInset: false,
            body: MediaQuery(
              data: const MediaQueryData(size: Size(800, 600)),
              child: child,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
    }

    LiveTab liveTab({
      void Function(Channel, String)? onFullscreen,
      Widget Function(Channel, VoidCallback)? videoBuilder,
      bool visible = true,
    }) =>
        LiveTab(
          library: fixtureLibrary(),
          onPlay: (_) {},
          morphHamburger: false,
          onMorphTap: () {},
          onOpenChannelFullscreen: onFullscreen,
          videoBuilder: videoBuilder ?? fakeVideo,
          visible: visible,
        );

    /// Searches "MBC" in the tab search box (M3U path, in-memory).
    Future<void> searchMbc(WidgetTester tester) async {
      await tester.enterText(find.byType(TextField), 'MBC');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }

    testWidgets('no play icons on any channel row', (tester) async {
      await pumpTab(tester, liveTab());
      await searchMbc(tester);
      expect(find.text('MBC 1 HD'), findsOneWidget);
      expect(find.text('MBC 2'), findsOneWidget);
      expect(find.byIcon(Icons.play_circle_fill_rounded), findsNothing);
    });

    testWidgets('first tap opens the panel with mini player + no-data EPG',
        (tester) async {
      await pumpTab(tester, liveTab());
      await searchMbc(tester);
      await tester.tap(find.text('MBC 1 HD'));
      await tester.pumpAndSettle();
      expect(find.byType(ChannelEpgPanel), findsOneWidget);
      expect(find.text('VIDEO:MBC 1 HD'), findsOneWidget);
      // M3U has no EPG database: the exact no-data line, and the
      // panel still opens.
      expect(find.text(noEpgMessage), findsOneWidget);
      // The channel list stays visible around the panel.
      expect(find.text('MBC 2'), findsOneWidget);
    });

    testWidgets('tapping another channel switches the panel content',
        (tester) async {
      await pumpTab(tester, liveTab());
      await searchMbc(tester);
      await tester.tap(find.text('MBC 1 HD'));
      await tester.pumpAndSettle();
      expect(find.text('VIDEO:MBC 1 HD'), findsOneWidget);
      // The panel covers the left half: tap the VISIBLE right part
      // of the MBC 2 row to switch.
      final center = tester.getCenter(find.text('MBC 2'));
      await tester.tapAt(Offset(700, center.dy));
      await tester.pumpAndSettle();
      expect(find.text('VIDEO:MBC 2'), findsOneWidget);
      expect(find.text('VIDEO:MBC 1 HD'), findsNothing);
      expect(find.byType(ChannelEpgPanel), findsOneWidget);
    });

    testWidgets('close button hides the panel', (tester) async {
      await pumpTab(tester, liveTab());
      await searchMbc(tester);
      await tester.tap(find.text('MBC 1 HD'));
      await tester.pumpAndSettle();
      expect(find.byType(ChannelEpgPanel), findsOneWidget);
      // The search box also shows a clear (X) once text is entered,
      // so scope the close tap to the panel itself.
      await tester.tap(
        find.descendant(
          of: find.byType(ChannelEpgPanel),
          matching: find.byIcon(Icons.close_rounded),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ChannelEpgPanel), findsNothing);
    });

    testWidgets('"ملل" opens a random channel in the panel, not the player',
        (tester) async {
      var played = false;
      await pumpTab(
        tester,
        LiveTab(
          library: fixtureLibrary(),
          onPlay: (_) => played = true,
          morphHamburger: false,
          onMorphTap: () {},
          videoBuilder: fakeVideo,
        ),
      );
      await tester.tap(find.text('ملل'));
      await tester.pumpAndSettle();
      expect(played, isFalse);
      expect(find.byType(ChannelEpgPanel), findsOneWidget);
      expect(
        find.textContaining('VIDEO:MBC'),
        findsOneWidget,
      );
    });

    testWidgets('fullscreen closes the panel and hands over channel + id',
        (tester) async {
      Channel? seenChannel;
      String? seenId;
      await pumpTab(
        tester,
        liveTab(
          onFullscreen: (channel, epgId) {
            seenChannel = channel;
            seenId = epgId;
          },
        ),
      );
      await searchMbc(tester);
      await tester.tap(find.text('MBC 1 HD'));
      await tester.pumpAndSettle();
      expect(find.byType(ChannelEpgPanel), findsOneWidget);
      await tester.tap(find.byTooltip('ملء الشاشة'));
      await tester.pump();
      await tester.pump();
      expect(seenChannel?.name, 'MBC 1 HD');
      // M3U fixture channels carry no EPG id.
      expect(seenId, '');
      expect(find.byType(ChannelEpgPanel), findsNothing);
    });

    testWidgets('leaving the tab closes the panel', (tester) async {
      await pumpTab(tester, liveTab(visible: true));
      await searchMbc(tester);
      await tester.tap(find.text('MBC 1 HD'));
      await tester.pumpAndSettle();
      expect(find.byType(ChannelEpgPanel), findsOneWidget);
      await pumpTab(tester, liveTab(visible: false));
      expect(find.byType(ChannelEpgPanel), findsNothing);
    });
  });

  // --- Category-screen channel taps (item 4 gap fix) ---------------
  group('Item 4: category-screen channel tap hands over EPG params', () {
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

    Future<void> pumpScreen(WidgetTester tester, Widget child) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            resizeToAvoidBottomInset: false,
            body: MediaQuery(
              data: const MediaQueryData(size: Size(800, 600)),
              child: child,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('DbCategoryScreen tap: channel + resolved id via onPlayChannel',
        (tester) async {
      Channel? seenChannel;
      String? seenId;
      var played = false;
      await pumpScreen(
        tester,
        DbCategoryScreen(
          dbLibrary: _FakeDbLibrary(
            channels: [mbc1, mbc2],
            // Simulates the name fallback: MBC 1 HD has no stored
            // id, the DB resolves it to 'c1'.
            epgIds: const {'MBC 1 HD': 'c1'},
          ),
          category: const XtreamCategory(id: '10', name: 'قنوات عربية'),
          kind: CategoryKind.live,
          onPlay: (_) => played = true,
          onPlayChannel: (channel, epgId) {
            seenChannel = channel;
            seenId = epgId;
          },
          onOpenSeries: (_) {},
        ),
      );
      expect(find.text('MBC 1 HD'), findsOneWidget);
      await tester.tap(find.text('MBC 1 HD'));
      await tester.pumpAndSettle();
      // The tap hands the channel + resolved EPG id to the shell's
      // _openChannelFullscreen (which pushes PlayerScreen with
      // epgChannelId + dbEpgQuery) — NOT the bare onPlay path.
      expect(seenChannel?.name, 'MBC 1 HD');
      expect(seenChannel?.url, mbc1.url);
      expect(seenId, 'c1');
      expect(played, isFalse);
    });

    testWidgets('DbCategoryScreen tap: stored id wins over the fallback',
        (tester) async {
      String? seenId;
      await pumpScreen(
        tester,
        DbCategoryScreen(
          dbLibrary: _FakeDbLibrary(
            channels: [mbc2],
            epgIds: const {'MBC 2': 'mbc2.ae'},
          ),
          category: const XtreamCategory(id: '10', name: 'قنوات عربية'),
          kind: CategoryKind.live,
          onPlay: (_) {},
          onPlayChannel: (_, epgId) => seenId = epgId,
          onOpenSeries: (_) {},
        ),
      );
      await tester.tap(find.text('MBC 2'));
      await tester.pumpAndSettle();
      expect(seenId, 'mbc2.ae');
    });

    testWidgets('DbCategoryScreen without onPlayChannel falls back to onPlay',
        (tester) async {
      PlayableItem? played;
      await pumpScreen(
        tester,
        DbCategoryScreen(
          dbLibrary: _FakeDbLibrary(channels: [mbc1], epgIds: const {}),
          category: const XtreamCategory(id: '10', name: 'قنوات عربية'),
          kind: CategoryKind.live,
          onPlay: (item) => played = item,
          onOpenSeries: (_) {},
        ),
      );
      await tester.tap(find.text('MBC 1 HD'));
      await tester.pumpAndSettle();
      expect(played?.url, mbc1.url);
    });

    testWidgets('CategoryScreen (M3U) tap: channel + stored id as-is',
        (tester) async {
      Channel? seenChannel;
      String? seenId;
      var played = false;
      final lib = LazyLibrary(
        service: XtreamService(
          client: MockClient((_) async => http.Response('[]', 200)),
        ),
        source: const M3uAccount(url: 'http://test/playlist.m3u'),
      );
      final cat = LazyCategory(
        kind: CategoryKind.live,
        category: const XtreamCategory(id: '10', name: 'قنوات عربية'),
        state: CategoryLoadState.loaded,
        channels: [mbc1, mbc2],
      );
      await pumpScreen(
        tester,
        CategoryScreen(
          library: lib,
          category: cat,
          onPlay: (_) => played = true,
          onPlayChannel: (channel, epgId) {
            seenChannel = channel;
            seenId = epgId;
          },
          onOpenSeries: (_) {},
        ),
      );
      expect(find.text('MBC 1 HD'), findsOneWidget);
      await tester.tap(find.text('MBC 1 HD'));
      await tester.pumpAndSettle();
      // M3U has no EPG database: the stored id ('') is handed over
      // as-is, so the shell turns it into a null epgChannelId and
      // a null epgQuery — same as the Channels tab.
      expect(seenChannel?.name, 'MBC 1 HD');
      expect(seenId, '');
      expect(played, isFalse);
    });

    testWidgets('CategoryScreen without onPlayChannel falls back to onPlay',
        (tester) async {
      PlayableItem? played;
      final lib = LazyLibrary(
        service: XtreamService(
          client: MockClient((_) async => http.Response('[]', 200)),
        ),
        source: const M3uAccount(url: 'http://test/playlist.m3u'),
      );
      final cat = LazyCategory(
        kind: CategoryKind.live,
        category: const XtreamCategory(id: '10', name: 'قنوات عربية'),
        state: CategoryLoadState.loaded,
        channels: [mbc1],
      );
      await pumpScreen(
        tester,
        CategoryScreen(
          library: lib,
          category: cat,
          onPlay: (item) => played = item,
          onOpenSeries: (_) {},
        ),
      );
      await tester.tap(find.text('MBC 1 HD'));
      await tester.pumpAndSettle();
      expect(played?.url, mbc1.url);
    });
  });

  // --- DbLibrary.resolvePanelEpgId (real FFI SQLite) ---------------
  group('Item 4: DbLibrary.resolvePanelEpgId (real FFI SQLite)', () {
    late Directory tmp;
    late AppDatabase db;
    late DbLibrary lib;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v302_epg_lib_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
      await db.raw.insert(
        'categories',
        categoryRow(
            'live', const XtreamCategory(id: '10', name: 'قنوات عربية')),
      );
      await db.raw.insert(
        'live_streams',
        liveRow(const Channel(
          name: 'MBC 1 HD',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://test:8080/demo/demo/101',
          streamId: 101,
          categoryId: '10',
          epgChannelId: '',
        )),
      );
      await db.raw.insert(
        'live_streams',
        liveRow(const Channel(
          name: 'MBC 2',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://test:8080/demo/demo/102',
          streamId: 102,
          categoryId: '10',
          epgChannelId: 'mbc2.ae',
        )),
      );
      await db.replaceEpg(
        [
          {'channel_id': 'c1', 'display_name': 'MBC 1 HD'},
          {'channel_id': 'c2', 'display_name': 'Other Channel'},
        ],
        [],
      );
      lib = DbLibrary(
        account: account,
        service: XtreamService(
          client: MockClient((_) async => http.Response('[]', 200)),
        ),
      );
      lib.db = db;
    });

    tearDown(() async {
      await db.close();
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('stored-id path returns the stored id', () async {
      expect(
        await lib.resolvePanelEpgId(const Channel(
          name: 'MBC 2',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://x/102',
          epgChannelId: 'mbc2.ae',
        )),
        'mbc2.ae',
      );
    });

    test('name fallback resolves the pre-sync row (stored id empty)',
        () async {
      expect(
        await lib.resolvePanelEpgId(const Channel(
          name: 'MBC 1 HD',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://x/101',
        )),
        'c1',
      );
    });

    test('no match returns empty (never throws, never blocks playback)',
        () async {
      expect(
        await lib.resolvePanelEpgId(const Channel(
          name: 'No Such Channel',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://x/999',
        )),
        '',
      );
    });
  });
}

/// Stand-in for [DbLibrary] in the category-screen widget tests:
/// FFI work inside a testWidgets (FakeAsync) zone hangs (see the
/// v3.0.1 Fix 3d note in test/v302_shell_test.dart), so the DB reads
/// and the EPG-id resolution are stubbed here; the real
/// [DbLibrary.resolvePanelEpgId] is covered against FFI SQLite in
/// the group above.
class _FakeDbLibrary extends DbLibrary {
  final List<Channel> channels;
  final Map<String, String> epgIds;

  _FakeDbLibrary({required this.channels, required this.epgIds})
      : super(
          account: const XtreamAccount(
            server: 'http://test:8080',
            username: 'demo',
            password: 'demo',
          ),
          service: XtreamService(
            client: MockClient((_) async => http.Response('[]', 200)),
          ),
        );

  @override
  Future<List<Channel>> liveInCategory(String categoryId) async =>
      channels;

  @override
  Future<String> resolvePanelEpgId(Channel channel) async =>
      epgIds[channel.name] ?? '';
}
