import 'dart:convert';
import 'dart:io';

import 'package:aras_iptv/curated.dart';
import 'package:aras_iptv/db.dart';
import 'package:aras_iptv/db_library.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/sync_engine.dart';
import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v2.0 tests — XCIPTV system, our code. All local fixtures + a
/// real SQLite database (FFI), NO live-server calls:
/// - sync burst: exactly 6 parallel requests, 50 s timeout, 0
///   retries; a failed list is not retried and keeps its old data;
///   resume-after-kill fetches only the missing lists
/// - per-list atomic insert (replaceList rolls back on failure)
/// - poster URL pass-through (panel cover URLs stored verbatim)
/// - rails from the DB: newest by RELEASE YEAR, trending/top-rated
///   by rating, hero = highest rated
/// - EPG 12-hour gate + xmltv parsing
/// - release-year parsing + playback URL forms (TS→HLS switch
///   target present for live, never for M3U items)
/// - v2.0.1: concurrent refreshLists runs only one burst
/// - v2.0.2: sequential saves + inline fallback when the isolate
///   save fails; a fetch failure is not an insert failure
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  const account = XtreamAccount(
    server: 'http://test:8080',
    username: 'demo',
    password: 'demo',
  );

  const liveCategoriesJson = '''
[{"category_id":"10","category_name":"قنوات عربية"}]''';
  const vodCategoriesJson = '''
[{"category_id":"20","category_name":"أفلام أكشن"}]''';
  const seriesCategoriesJson = '''
[{"category_id":"30","category_name":"مسلسلات دراما"}]''';
  const liveStreamsJson = '''
[
  {"stream_id":101,"name":"MBC 1 HD","stream_icon":"http://x/logo1.png","category_id":"10"},
  {"stream_id":102,"name":"MBC 2","stream_icon":"http://x/logo2.png","category_id":"10"}
]''';
  const vodStreamsJson = '''
[
  {"stream_id":201,"name":"Inception (2010)","cover":"https://tmdb.imgpictur.link/images/aaa.jpg","rating":"8.8","added":"1700000000","category_id":"20","container_extension":"mkv"},
  {"stream_id":202,"name":"Old Film (1999)","cover":"https://tmdb.imgpictur.link/images/bbb.jpg","rating":7.5,"added":"1600000000","category_id":"20","container_extension":"mp4"}
]''';
  const seriesJson = '''
[
  {"series_id":301,"name":"Breaking Bad (2008)","cover":"https://tmdb.imgpictur.link/images/ccc.jpg","rating":"9.5","added":"1500000000","category_id":"30"}
]''';
  const xmltvFixture = '''
<tv>
  <channel id="c1"><display-name>Channel One</display-name></channel>
  <programme start="20261027003000 +0300" stop="20261027010000 +0300" channel="c1">
    <title>News</title><desc>Daily news</desc>
  </programme>
</tv>''';

  /// Mock panel: routes by the `action` query param, records every
  /// request. [failActions] return HTTP 500 (the flood-block shape);
  /// [unauthorizedActions] return HTTP 401 with [unauthorizedBody]
  /// (default: a body that parses as `user_info.auth == 0`).
  /// Bodies are sent as UTF-8 BYTES: `http.Response(String, …)`
  /// defaults to Latin-1 and throws on Arabic — the real panel
  /// sends UTF-8 bytes, which is what the app decodes.
  MockClient mockPanel({
    Set<String> failActions = const {},
    Set<String> unauthorizedActions = const {},
    String unauthorizedBody = '{"user_info":{"auth":0}}',
    required List<http.Request> seen,
  }) {
    return MockClient((http.Request req) async {
      seen.add(req);
      final action = req.url.queryParameters['action'] ?? '';
      if (action == 'xmltv.php' || req.url.path.endsWith('xmltv.php')) {
        return http.Response.bytes(utf8.encode(xmltvFixture), 200);
      }
      if (unauthorizedActions.contains(action)) {
        return http.Response.bytes(utf8.encode(unauthorizedBody), 401);
      }
      if (failActions.contains(action)) {
        return http.Response('', 500);
      }
      final body = switch (action) {
        'get_live_categories' => liveCategoriesJson,
        'get_vod_categories' => vodCategoriesJson,
        'get_series_categories' => seriesCategoriesJson,
        'get_live_streams' => liveStreamsJson,
        'get_vod_streams' => vodStreamsJson,
        'get_series' => seriesJson,
        _ => '[]',
      };
      return http.Response.bytes(utf8.encode(body), 200);
    });
  }

  late Directory tmp;
  late AppDatabase db;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('aras_v20_');
    db = await AppDatabase.openAt(
      p.join(tmp.path, 'test.db'),
      factory: databaseFactoryFfi,
    );
  });

  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  SyncEngine engineFor(MockClient client) => SyncEngine(
        account: account,
        db: db,
        client: client,
        useIsolates: false, // parse+insert inline (FFI) in tests
        useFfi: true,
        dbPath: p.join(tmp.path, 'test.db'),
      );

  group('sync burst (v2.0)', () {
    test('fires exactly 6 requests, one per list, no retries', () async {
      final seen = <http.Request>[];
      final engine = engineFor(mockPanel(seen: seen));
      final report = await engine.sync();

      expect(seen, hasLength(6));
      final actions = seen
          .map((r) => r.url.queryParameters['action'])
          .toSet();
      expect(actions, {
        'get_live_categories',
        'get_vod_categories',
        'get_series_categories',
        'get_live_streams',
        'get_vod_streams',
        'get_series',
      });
      expect(report.allComplete, isTrue);
      expect(report.failed, isEmpty);
      expect(report.counts[SyncLists.liveStreams], 2);
      expect(report.counts[SyncLists.vodStreams], 2);
      expect(report.counts[SyncLists.series], 1);

      // Data landed in the DB and is queryable per category.
      expect((await db.categories('live')).map((c) => c.name),
          ['قنوات عربية']);
      expect((await db.liveInCategory('10')).map((c) => c.name),
          ['MBC 1 HD', 'MBC 2']);
      expect((await db.vodsInCategory('20')).map((m) => m.name),
          ['Inception (2010)', 'Old Film (1999)']);
      expect((await db.seriesInCategory('30')).map((s) => s.name),
          ['Breaking Bad (2008)']);
    });

    test('a failing list is not retried and keeps its old data', () async {
      // Seed one live channel so "keeps old data" is observable.
      // replaceList marks the list complete, so clear just the
      // marker afterwards: the rows stay, the list is incomplete
      // (as after an interrupted sync), and the next run retries it.
      await db.replaceList(SyncLists.liveStreams, [
        liveRow(const Channel(
          name: 'Seed Channel',
          group: 'قنوات عربية',
          logo: '',
          url: 'http://test:8080/demo/demo/999',
          streamId: 999,
          categoryId: '10',
        )),
      ]);
      await db.setSyncValue(SyncLists.liveStreams, '');
      final seen = <http.Request>[];
      final engine = engineFor(mockPanel(
        seen: seen,
        failActions: {'get_live_streams'},
      ));
      final report = await engine.sync();

      // Exactly ONE request for the failing list — 0 retries.
      expect(
        seen.where((r) =>
            r.url.queryParameters['action'] == 'get_live_streams'),
        hasLength(1),
      );
      expect(report.failed, [SyncLists.liveStreams]);
      expect(report.allComplete, isFalse);
      // Old data survived; the other lists still landed.
      expect((await db.liveInCategory('10')).map((c) => c.name),
          ['Seed Channel']);
      expect(await db.itemCount('vods'), 2);
    });

    test('resume: second sync fetches only the missing lists', () async {
      final seen1 = <http.Request>[];
      final engine1 = engineFor(mockPanel(
        seen: seen1,
        failActions: {'get_live_streams', 'get_series'},
      ));
      final report1 = await engine1.sync();
      expect(report1.failed.toSet(),
          {SyncLists.liveStreams, SyncLists.series});
      expect(await db.itemCount('vods'), 2); // landed in run 1

      final seen2 = <http.Request>[];
      final engine2 = engineFor(mockPanel(seen: seen2));
      final report2 = await engine2.sync();
      // Only the two missing lists were fetched — nothing restarts
      // from 0, nothing already complete is re-downloaded.
      expect(seen2, hasLength(2));
      expect(
        seen2.map((r) => r.url.queryParameters['action']).toSet(),
        {'get_live_streams', 'get_series'},
      );
      expect(report2.allComplete, isTrue);
      expect(await db.itemCount('live_streams'), 2);
      expect(await db.itemCount('vods'), 2); // untouched by run 2
      expect(await db.itemCount('series'), 1);
    });

    test('401 with auth=0 is reported as credentials failure', () async {
      final seen = <http.Request>[];
      final engine = engineFor(mockPanel(
        seen: seen,
        unauthorizedActions: {
          'get_live_categories',
          'get_vod_categories',
          'get_series_categories',
          'get_live_streams',
          'get_vod_streams',
          'get_series',
        },
      ));
      final report = await engine.sync();

      // Still exactly 6 requests — no retries — but the report
      // says the failure is credentials, so the UI offers re-login
      // instead of a pointless retry.
      expect(seen, hasLength(6));
      expect(report.failed, hasLength(6));
      expect(report.authFailed, isTrue);
      expect(report.allComplete, isFalse);
    });

    test('401 with a non-auth body is a server failure, not credentials',
        () async {
      final seen = <http.Request>[];
      final engine = engineFor(mockPanel(
        seen: seen,
        unauthorizedActions: {'get_live_streams'},
        unauthorizedBody: '{}',
      ));
      final report = await engine.sync();

      expect(report.failed, [SyncLists.liveStreams]);
      expect(report.authFailed, isFalse);
    });

    test('listsNeedingSync is pure', () {
      expect(listsNeedingSync({}), SyncLists.all);
      expect(
        listsNeedingSync({
          SyncLists.liveCategories,
          SyncLists.vodCategories,
          SyncLists.seriesCategories,
          SyncLists.vodStreams,
        }),
        [SyncLists.liveStreams, SyncLists.series],
      );
      expect(listsNeedingSync(SyncLists.all.toSet(), force: true),
          SyncLists.all);
    });
  });

  group('DB rows (v2.0)', () {
    test('row mappers keep panel cover URLs verbatim + ids', () {
      const movie = Movie(
        name: 'Inception (2010)',
        group: 'أفلام أكشن',
        logo: 'https://tmdb.imgpictur.link/images/aaa.jpg',
        url: 'http://test:8080/demo/demo/movie/201.mkv',
        rating: 8.8,
        added: 1700000000,
        streamId: 201,
        categoryId: '20',
      );
      // Poster pass-through: the panel's CDN URL is stored as-is —
      // the image pipeline loads it directly, never rewritten.
      expect(vodRow(movie)['cover'],
          'https://tmdb.imgpictur.link/images/aaa.jpg');
      expect(vodRow(movie)['stream_id'], 201);
      expect(vodRow(movie)['year'], 2010);

      const channel = Channel(
        name: 'MBC 1 HD',
        group: 'قنوات عربية',
        logo: 'http://x/logo1.png',
        url: 'http://test:8080/demo/demo/101',
        streamId: 101,
        categoryId: '10',
      );
      expect(liveRow(channel)['cover'], 'http://x/logo1.png');
      expect(liveRow(channel)['stream_id'], 101);
    });

    test('replaceList is atomic: a failed replace keeps old rows', () async {
      final good = [
        liveRow(const Channel(
          name: 'A',
          group: 'g',
          logo: '',
          url: 'http://x/1',
          streamId: 1,
          categoryId: '10',
        )),
        liveRow(const Channel(
          name: 'B',
          group: 'g',
          logo: '',
          url: 'http://x/2',
          streamId: 2,
          categoryId: '10',
        )),
      ];
      await db.replaceList(SyncLists.liveStreams, good);
      expect(await db.itemCount('live_streams'), 2);

      // A row violating NOT NULL must roll the whole transaction
      // back — delete + insert are one unit.
      final bad = [
        {
          'stream_id': 3,
          'name': null, // NOT NULL violation
          'cover': '',
          'epg_channel_id': '',
          'added': 0,
          'category_id': '10',
          'url': 'http://x/3',
        },
      ];
      await expectLater(
        () => db.replaceList(SyncLists.liveStreams, bad),
        throwsA(anything),
      );
      expect((await db.liveInCategory('10')).map((c) => c.name),
          ['A', 'B']);

      // A good replace swaps the whole list.
      await db.replaceList(SyncLists.liveStreams, [good.first]);
      expect((await db.liveInCategory('10')).map((c) => c.name), ['A']);
    });

    test('rails from DB: newest by release year, hero = top rated',
        () async {
      final rows = [
        vodRow(const Movie(
          name: 'Inception (2010)',
          group: 'g',
          logo: 'http://x/a.jpg',
          url: 'http://x/201.mkv',
          rating: 8.8,
          added: 1700000000,
          streamId: 201,
          categoryId: '20',
        )),
        vodRow(const Movie(
          name: 'Old Film (1999)',
          group: 'g',
          logo: 'http://x/b.jpg',
          url: 'http://x/202.mp4',
          rating: 7.5,
          added: 1600000000,
          streamId: 202,
          categoryId: '20',
        )),
        // Newer by YEAR (2024) but OLDER by server `added` — this
        // is the case that distinguishes the v2.0 year sort from
        // the v1.8 added sort.
        vodRow(const Movie(
          name: 'New Hit (2024)',
          group: 'g',
          logo: 'http://x/c.jpg',
          url: 'http://x/203.mp4',
          rating: 9.0,
          added: 1500000000,
          streamId: 203,
          categoryId: '20',
        )),
      ];
      await db.replaceList(SyncLists.vodStreams, rows);

      final newest = await db.newest();
      expect(
        newest.map((e) => e.name),
        ['New Hit (2024)', 'Inception (2010)', 'Old Film (1999)'],
      );
      final trending = await db.trending();
      expect(trending.first.name, 'New Hit (2024)');
      final hero = await db.hero();
      expect(hero?.name, 'New Hit (2024)');
      expect(hero?.rating, 9.0);
    });

    test('search is a DB query (case-insensitive)', () async {
      final rows = [
        vodRow(const Movie(
          name: 'Inception (2010)',
          group: 'g',
          logo: '',
          url: 'http://x/201.mkv',
          rating: 8.8,
          added: 1700000000,
          streamId: 201,
          categoryId: '20',
        )),
      ];
      await db.replaceList(SyncLists.vodStreams, rows);
      expect((await db.searchVods('inception')).map((m) => m.name),
          ['Inception (2010)']);
      expect(await db.searchVods('zzz'), isEmpty);
    });
  });

  group('EPG (v2.0)', () {
    test('12-hour gate is pure', () {
      const now = 1780000000000;
      expect(shouldDownloadEpg(0, now), isTrue);
      expect(shouldDownloadEpg(now - 11 * 3600 * 1000, now), isFalse);
      expect(shouldDownloadEpg(now - 12 * 3600 * 1000, now), isTrue);
      expect(shouldDownloadEpg(now - 13 * 3600 * 1000, now), isTrue);
    });

    test('xmltvEpoch parses offsets', () {
      // 00:30 at +03:00 == 21:30 UTC on 26 Oct 2026.
      expect(
        xmltvEpoch('20261027003000 +0300'),
        DateTime.utc(2026, 10, 26, 21, 30).millisecondsSinceEpoch ~/ 1000,
      );
      expect(
        xmltvEpoch('20261027003000'),
        DateTime.utc(2026, 10, 27, 0, 30).millisecondsSinceEpoch ~/ 1000,
      );
      expect(xmltvEpoch('garbage'), 0);
    });

    test('syncEpg downloads once per 12h and stores programmes', () async {
      final seen = <http.Request>[];
      final engine = engineFor(mockPanel(seen: seen));
      // The mock routes xmltv.php by path, not action.
      final ok = await engine.syncEpg();
      expect(ok, isTrue);
      expect(seen, hasLength(1));
      final programmes = await db.epgForChannel('c1', 0, 9999999999);
      expect(programmes, hasLength(1));
      expect(programmes.first['title'], 'News');

      // Second call inside 12 h: no network at all.
      expect(await engine.syncEpg(), isFalse);
      expect(seen, hasLength(1));
    });
  });

  group('release year (v2.0)', () {
    test('releaseYearFromTitle', () {
      expect(releaseYearFromTitle('Inception (2010)'), 2010);
      expect(releaseYearFromTitle('Show (1999) Remastered'), 1999);
      expect(releaseYearFromTitle('Movie 2024'), 2024);
      expect(releaseYearFromTitle('No Year Here'), 0);
      expect(releaseYearFromTitle('Channel 1234'), 0); // not 19xx/20xx
      expect(releaseYearFromTitle('Film 2099'), 2099);
    });

    test('sortByYear: year desc, added tie-break, unknown sinks',
        () {
      final a = const CuratedEntry.movie(Movie(
          name: 'A (2024)', group: 'g', logo: '', url: 'http://x/a',
          rating: 8, added: 1000));
      final b = const CuratedEntry.movie(Movie(
          name: 'B (2010)', group: 'g', logo: '', url: 'http://x/b',
          rating: 8, added: 9999));
      final c = const CuratedEntry.movie(Movie(
          name: 'C', group: 'g', logo: '', url: 'http://x/c',
          rating: 9, added: 99999));
      expect(
        sortByYear([b, c, a]).map((e) => e.name),
        ['A (2024)', 'B (2010)', 'C'],
      );
    });
  });

  group('playback URL forms (v2.0)', () {
    test('live auto gives bare/.ts/.m3u8 — the TS→HLS switch target',
        () {
      final item = const PlayableItem(
        name: 'MBC 1 HD',
        url: 'http://test:8080/demo/demo/101',
        kind: PlayableKind.live,
      );
      final urls = playbackUrls(item, StreamFormat.auto);
      expect(urls, [
        'http://test:8080/demo/demo/101',
        'http://test:8080/demo/demo/101.ts',
        'http://test:8080/demo/demo/101.m3u8',
      ]);
      // The player's one type-switch reuses this .m3u8 entry.
      expect(urls.last, endsWith('.m3u8'));
    });

    test('M3U items never get variants (no switch possible)', () {
      final item = const PlayableItem(
        name: 'MBC 1 HD',
        url: 'http://test:8080/demo/demo/101',
        kind: PlayableKind.live,
      );
      expect(
        playbackUrls(item, StreamFormat.auto, allowVariants: false),
        ['http://test:8080/demo/demo/101'],
      );
    });

    test('m3u8 format prefers the HLS variant first', () {
      final item = const PlayableItem(
        name: 'MBC 1 HD',
        url: 'http://test:8080/demo/demo/101',
        kind: PlayableKind.live,
      );
      expect(
        playbackUrls(item, StreamFormat.m3u8).first,
        'http://test:8080/demo/demo/101.m3u8',
      );
    });
  });

  group('sync guard (v2.0.1)', () {
    test('two concurrent refreshLists run only one burst', () async {
      // Regression test for the v2.0 first-run failure (2026-10-27):
      // the startup fired the account-info + the 6-request burst at
      // the same instant (7 concurrent) and the panel's flood
      // protection blocked everything. The burst itself must never
      // double-fire — a second concurrent sync is dropped.
      final seen = <http.Request>[];
      final client = mockPanel(seen: seen);
      final lib = DbLibrary(
        account: account,
        service: XtreamService(client: client),
      );
      lib.db = db;
      lib.engine = engineFor(client);
      await Future.wait([lib.refreshLists(), lib.refreshLists()]);
      expect(seen.length, 6);
      expect(lib.syncFailedLists, isEmpty);
      expect(lib.syncing, isFalse);
    });
  });

  group('sequential save + inline fallback (v2.0.2)', () {
    test('sync with real isolates lands all 6 lists', () async {
      // v2.0.2 (PCAP3, 2026-10-27): on the phone every parallel
      // isolate save failed while the network was perfect. Saves
      // are sequential now, and a failed isolate save retries
      // inline — either way all 6 lists must land.
      final seen = <http.Request>[];
      final client = mockPanel(seen: seen);
      final engine = SyncEngine(
        account: account,
        db: db,
        client: client,
        useIsolates: true,
        useFfi: true,
        dbPath: p.join(tmp.path, 'test.db'),
      );
      final report = await engine.sync();
      expect(report.allComplete, isTrue);
      expect(report.doneLists, 6);
      expect(report.insertFailed, isFalse);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a fetch failure is not an insert failure', () async {
      final seen = <http.Request>[];
      final client = mockPanel(seen: seen, failActions: {'get_series'});
      final engine = engineFor(client);
      final report = await engine.sync();
      expect(report.failed, ['series']);
      expect(report.insertFailed, isFalse);
      expect(report.doneLists, 5);
    });
  });
}
