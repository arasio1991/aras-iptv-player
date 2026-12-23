import 'dart:io';

import 'package:aras_iptv/db.dart';
import 'package:aras_iptv/screens/player_screen.dart';
import 'package:aras_iptv/widgets/epg_box.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v3.0.2 player tests — items 2 + 4c. Local fixtures only, no
/// live panel requests, no real playback:
///
/// - Item 2: [portraitControlsBottomLift] — the portrait bottom
///   lift for media_kit's seek bar + bottom button bar. The full
///   [PlayerScreen] cannot be pumped in `flutter test` on this
///   host: constructing media_kit's [Player] needs native libmpv
///   (`MediaKit.ensureInitialized` throws "Cannot find libmpv"),
///   which is not installed here. So the lift itself is covered by
///   unit tests, and the EPG button by a widget test on the
///   extracted [PlayerEpgButton] (the exact widget the player
///   places in its top bar).
/// - Item 4c: [resolveEpgNowNext] (pure now/next), [EpgBox] with a
///   fake query (now/next shown, missing-EPG line, failed-query
///   line), [PlayerEpgButton] presence + tap, and the [dbEpgQuery]
///   adapter against a real FFI SQLite database.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('Item 2: portraitControlsBottomLift', () {
    test('portrait with a 24px nav inset lifts 34px (> 0)', () {
      expect(
        portraitControlsBottomLift(
          isFullscreen: false,
          systemBottomInset: 24,
        ),
        34,
      );
    });

    test('portrait with no inset still lifts by the 10px margin', () {
      expect(
        portraitControlsBottomLift(
          isFullscreen: false,
          systemBottomInset: 0,
        ),
        10,
      );
    });

    test('portrait lift is always > 0', () {
      for (final inset in [0.0, 16.0, 24.0, 48.0]) {
        expect(
          portraitControlsBottomLift(
            isFullscreen: false,
            systemBottomInset: inset,
          ),
          greaterThan(0),
        );
      }
    });

    test('fullscreen (landscape) lift is exactly 0 — unchanged', () {
      expect(
        portraitControlsBottomLift(
          isFullscreen: true,
          systemBottomInset: 24,
        ),
        0,
      );
      expect(
        portraitControlsBottomLift(
          isFullscreen: true,
          systemBottomInset: 0,
        ),
        0,
      );
    });
  });

  group('Item 4c: resolveEpgNowNext (pure)', () {
    // Fixed "now": 2026-10-28 12:00 local.
    final now = DateTime(2026, 10, 28, 12, 0);
    final nowSec = now.millisecondsSinceEpoch ~/ 1000;
    int at(int hour, [int minute = 0]) =>
        DateTime(2026, 10, 28, hour, minute).millisecondsSinceEpoch ~/
        1000;

    EpgProgramme prog(String title, int start, int stop) =>
        EpgProgramme(channelId: 'c1', start: start, stop: stop, title: title);

    final programmes = [
      prog('الأخبار', at(11), at(12, 30)),
      prog('مسلسل الظل', at(12, 30), at(13)),
      prog('فيلم المساء', at(13), at(14)),
      prog('برنامج رياضي', at(14), at(15)),
    ];

    test('now inside a programme: current + next + upcoming', () {
      final r = resolveEpgNowNext(programmes, nowSec);
      expect(r.current?.title, 'الأخبار');
      expect(r.next?.title, 'مسلسل الظل');
      expect(
        r.upcoming.map((p) => p.title),
        ['فيلم المساء', 'برنامج رياضي'],
      );
      expect(r.isEmpty, isFalse);
    });

    test('now before all programmes: no current, next is first', () {
      final r = resolveEpgNowNext(programmes, at(10));
      expect(r.current, isNull);
      expect(r.next?.title, 'الأخبار');
      expect(r.upcoming.map((p) => p.title),
          ['مسلسل الظل', 'فيلم المساء', 'برنامج رياضي']);
    });

    test('now in a gap: no current, next is the next to start', () {
      final gap = [
        prog('صباحي', at(8), at(9)),
        prog('مسائي', at(18), at(19)),
      ];
      final r = resolveEpgNowNext(gap, at(12));
      expect(r.current, isNull);
      expect(r.next?.title, 'مسائي');
      expect(r.upcoming, isEmpty);
    });

    test('now after all programmes: everything null/empty', () {
      final r = resolveEpgNowNext(programmes, at(20));
      expect(r.current, isNull);
      expect(r.next, isNull);
      expect(r.upcoming, isEmpty);
      expect(r.isEmpty, isTrue);
    });

    test('empty list: everything null/empty', () {
      final r = resolveEpgNowNext(const [], nowSec);
      expect(r.isEmpty, isTrue);
    });

    test('EpgProgramme.fromRow reads DB rows', () {
      final p = EpgProgramme.fromRow({
        'id': 7,
        'channel_id': 'c1',
        'start': at(11),
        'stop': at(12, 30),
        'title': 'الأخبار',
        'description': 'نشرة الأخبار',
      });
      expect(p.channelId, 'c1');
      expect(p.start, at(11));
      expect(p.stop, at(12, 30));
      expect(p.title, 'الأخبار');
      expect(p.description, 'نشرة الأخبار');
    });
  });

  group('Item 4c: EpgBox widget (fake query)', () {
    final now = DateTime(2026, 10, 28, 12, 0);
    int at(int hour, [int minute = 0]) =>
        DateTime(2026, 10, 28, hour, minute).millisecondsSinceEpoch ~/
        1000;

    Map<String, Object?> row(
      String title,
      int start,
      int stop, [
      String description = '',
    ]) =>
        {
          'id': title.hashCode,
          'channel_id': 'c1',
          'start': start,
          'stop': stop,
          'title': title,
          'description': description,
        };

    final fixtureRows = [
      row('الأخبار', at(11), at(12, 30), 'نشرة الأخبار'),
      row('مسلسل الظل', at(12, 30), at(13)),
      row('فيلم المساء', at(13), at(14)),
      row('برنامج رياضي', at(14), at(15)),
    ];

    Widget wrap(EpgBox box) => MaterialApp(
          home: Scaffold(
            body: SizedBox(height: 600, child: box),
          ),
        );

    testWidgets('shows now playing + next + upcoming from fixtures',
        (tester) async {
      await tester.pumpWidget(wrap(EpgBox(
        channelId: 'c1',
        channelName: 'MBC 1',
        queryProgrammes: (_, _, _) async => fixtureRows,
        now: () => now,
      )));
      await tester.pumpAndSettle();
      expect(find.text('الأخبار'), findsOneWidget);
      expect(find.text('نشرة الأخبار'), findsOneWidget);
      expect(find.text('مسلسل الظل'), findsOneWidget);
      expect(find.text('فيلم المساء'), findsOneWidget);
      expect(find.text('الآن'), findsOneWidget);
      expect(find.text('التالي'), findsOneWidget);
      expect(find.text(noEpgMessage), findsNothing);
    });

    testWidgets('missing EPG shows the exact no-data line',
        (tester) async {
      await tester.pumpWidget(wrap(EpgBox(
        channelId: 'c1',
        queryProgrammes: (_, _, _) async => const [],
        now: () => now,
      )));
      await tester.pumpAndSettle();
      expect(find.text(noEpgMessage), findsOneWidget);
    });

    testWidgets('failed query also shows the no-data line, never blocks',
        (tester) async {
      await tester.pumpWidget(wrap(EpgBox(
        channelId: 'c1',
        queryProgrammes: (_, _, _) async =>
            throw StateError('db closed'),
        now: () => now,
      )));
      await tester.pumpAndSettle();
      expect(find.text(noEpgMessage), findsOneWidget);
    });

    testWidgets('query window covers the current programme',
        (tester) async {
      var seenFrom = 0;
      var seenTo = 0;
      await tester.pumpWidget(wrap(EpgBox(
        channelId: 'c1',
        queryProgrammes: (_, from, to) async {
          seenFrom = from;
          seenTo = to;
          return fixtureRows;
        },
        now: () => now,
      )));
      await tester.pumpAndSettle();
      final nowSec = now.millisecondsSinceEpoch ~/ 1000;
      // The window must start before the current programme (11:00)
      // and end after the upcoming ones (15:00).
      expect(seenFrom, lessThan(at(11)));
      expect(seenTo, greaterThan(at(15)));
      expect(seenFrom, lessThanOrEqualTo(nowSec));
      expect(seenTo, greaterThan(nowSec));
    });
  });

  group('Item 4c: dbEpgQuery adapter (real FFI SQLite)', () {
    late Directory tmp;
    late AppDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('aras_v302_epg_');
      db = await AppDatabase.openAt(
        p.join(tmp.path, 'test.db'),
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('adapter returns epgForChannel rows for the window', () async {
      await db.replaceEpg(
        [
          {'channel_id': 'c1', 'display_name': 'Channel One'},
        ],
        [
          {
            'channel_id': 'c1',
            'start': 1000,
            'stop': 2000,
            'title': 'News',
            'description': 'Daily news',
          },
          {
            'channel_id': 'c1',
            'start': 2000,
            'stop': 3000,
            'title': 'Show',
            'description': '',
          },
          {
            'channel_id': 'c2',
            'start': 1000,
            'stop': 2000,
            'title': 'Other channel',
            'description': '',
          },
        ],
      );
      final query = dbEpgQuery(db);
      final rows = await query('c1', 0, 9999999999);
      expect(rows, hasLength(2));
      expect(rows.first['title'], 'News');
      expect(rows.last['title'], 'Show');
      // Window filtering: only the programme overlapping it.
      final narrow = await query('c1', 1500, 1600);
      expect(narrow, hasLength(1));
      expect(narrow.first['title'], 'News');
    });
  });

  group('Item 4c: PlayerEpgButton (player top bar)', () {
    testWidgets('present with the guide icon + tooltip, tap fires',
        (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerEpgButton(onPressed: () => tapped = true),
          ),
        ),
      );
      expect(find.byIcon(Icons.tv_rounded), findsOneWidget);
      expect(find.byTooltip('دليل البرامج'), findsOneWidget);
      await tester.tap(find.byType(PlayerEpgButton));
      expect(tapped, isTrue);
    });
  });
}
