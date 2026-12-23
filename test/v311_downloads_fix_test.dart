/// v3.1.1 downloads fix: structured errors + guarded service start.
///
/// Covers the contract the on-device v3.1.0 failure was missing:
/// enqueue returns the real native error (not a generic null),
/// a rejected service start is reported via [EnqueueResult]
/// instead of failing the add, and a failed queue load is
/// distinguishable from an empty queue.
library;

import 'package:aras_iptv/download_channel.dart';
import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/screens/downloads_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('aras.downloads');

void _mockHandler(Future<dynamic> Function(MethodCall call) handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, handler);
}

void _unmock() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null);
}

void main() {
  group('EnqueueResult', () {
    test('parses id + serviceStarted from the native map', () {
      final ok = EnqueueResult.fromMap({
        'id': 'abc',
        'serviceStarted': true,
      });
      expect(ok.added, isTrue);
      expect(ok.id, 'abc');
      expect(ok.serviceStarted, isTrue);
      expect(ok.error, isNull);

      final held = EnqueueResult.fromMap({
        'id': 'def',
        'serviceStarted': false,
      });
      expect(held.added, isTrue);
      expect(held.serviceStarted, isFalse);
    });

    test('missing serviceStarted defaults to true', () {
      final res = EnqueueResult.fromMap({'id': 'x'});
      expect(res.serviceStarted, isTrue);
    });
  });

  group('DownloadChannel.enqueue error surfacing', () {
    tearDown(_unmock);

    test('native map success passes through', () async {
      _mockHandler((call) async {
        expect(call.method, 'enqueue');
        return {'id': 'q1', 'serviceStarted': true};
      });
      final res = await DownloadChannel.enqueue(
        mediaKey: 'movie:1',
        kind: 'movie',
        title: 'T',
        fileName: 'T 2020.mp4',
        url: 'http://example.com/f.mp4',
      );
      expect(res.added, isTrue);
      expect(res.id, 'q1');
      expect(res.serviceStarted, isTrue);
      expect(res.error, isNull);
    });

    test('serviceStarted false is reported, add still succeeds', () async {
      _mockHandler((call) async {
        return {'id': 'q2', 'serviceStarted': false};
      });
      final res = await DownloadChannel.enqueue(
        mediaKey: 'movie:2',
        kind: 'movie',
        title: 'T',
        fileName: 'T 2020.mp4',
        url: 'http://example.com/f.mp4',
      );
      expect(res.added, isTrue);
      expect(res.serviceStarted, isFalse);
      expect(res.error, isNull);
    });

    test('PlatformException becomes a readable error, not a null', () async {
      _mockHandler((call) async {
        throw PlatformException(
          code: 'NATIVE_ERROR',
          message: 'SQLiteException: no such table',
        );
      });
      final res = await DownloadChannel.enqueue(
        mediaKey: 'movie:3',
        kind: 'movie',
        title: 'T',
        fileName: 'T 2020.mp4',
        url: 'http://example.com/f.mp4',
      );
      expect(res.added, isFalse);
      expect(res.error, contains('NATIVE_ERROR'));
      expect(res.error, contains('no such table'));
    });

    test('bare String reply stays back-compatible', () async {
      _mockHandler((call) async => 'legacy-id');
      final res = await DownloadChannel.enqueue(
        mediaKey: 'movie:4',
        kind: 'movie',
        title: 'T',
        fileName: 'T 2020.mp4',
        url: 'http://example.com/f.mp4',
      );
      expect(res.added, isTrue);
      expect(res.id, 'legacy-id');
      expect(res.serviceStarted, isTrue);
    });
  });

  group('DownloadChannel.queueWithError', () {
    tearDown(_unmock);

    test('success parses rows with null error', () async {
      _mockHandler((call) async {
        expect(call.method, 'queue');
        return [
          {
            'id': 'r1',
            'mediaKey': 'movie:9',
            'kind': 'movie',
            'title': 'Row',
            'fileName': 'Row 2020.mp4',
            'status': 'queued',
            'reason': '',
            'downloaded': 0,
            'total': 0,
            'enqueuedAt': 0,
            'localUri': '',
            'seriesTitle': '',
            'season': 0,
            'episode': 0,
          },
        ];
      });
      final res = await DownloadChannel.queueWithError();
      expect(res.error, isNull);
      expect(res.items, hasLength(1));
      expect(res.items.first.id, 'r1');
    });

    test('throwing load reports error instead of fake empty', () async {
      _mockHandler((call) async {
        throw PlatformException(
          code: 'NATIVE_ERROR',
          message: 'DB locked',
        );
      });
      final res = await DownloadChannel.queueWithError();
      expect(res.items, isEmpty);
      expect(res.error, isNotNull);
      expect(res.error, contains('DB locked'));
      // Back-compat: queue() still degrades to [] for old callers.
      final items = await DownloadChannel.queue();
      expect(items, isEmpty);
    });
  });

  group('DownloadsScreen load-error state', () {
    tearDown(_unmock);

    testWidgets(
      'failed queue load shows the error card, not the empty state',
      (tester) async {
        _mockHandler((call) async {
          switch (call.method) {
            case 'restore':
              return null;
            case 'queue':
              throw PlatformException(
                code: 'NATIVE_ERROR',
                message: 'SQLiteException: boom',
              );
            case 'settings':
              return {
                'wifiOnly': true,
                'folderLabel': 'Downloads/ArasIPTV',
                'folderCustom': false,
                'networkState': 'wifi',
              };
            case 'batteryOptimized':
              return true;
            default:
              return null;
          }
        });
        // DownloadNoticeStore.dismissed reads FlutterSecureStorage,
        // whose channel is 'plugins.it_nomads.com/flutter_secure_storage'
        // (v11). An unmocked channel HANGS the screen's refresh in
        // tests (on a real device it resolves), so mock it to
        // "not dismissed" here.
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => null,
        );
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
            const MethodChannel(
              'plugins.it_nomads.com/flutter_secure_storage',
            ),
            null,
          );
        });
        await tester.pumpWidget(
          const MaterialApp(
            home: DownloadsScreen(
              source: M3uAccount(url: 'https://example.com/p.m3u'),
              format: StreamFormat.auto,
            ),
          ),
        );
        // Flush the initState refresh (no pumpAndSettle: the 2 s
        // poll timer is periodic and would never settle).
        await tester.pump();
        await tester.pump();
        expect(
          find.text('تعذّر تحميل قائمة التحميلات'),
          findsOneWidget,
        );
        expect(find.textContaining('boom'), findsOneWidget);
        expect(find.textContaining('ما في تحميلات بعد'), findsNothing);
        // Dispose to cancel the poll timer.
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
