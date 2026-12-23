/// v3.1.0 downloads — pure-logic tests (no sqflite, no platform
/// channels): filenames, quality discovery, resume math, URL
/// guards, and sequential queue ordering.
library;

import 'package:aras_iptv/downloads.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('sanitizeFileName', () {
    test('strips illegal characters and collapses whitespace', () {
      expect(sanitizeFileName('A/B:C*D?E"F<G>H|I'), 'A B C D E F G H I');
    });

    test('strips quality tags and year markers', () {
      expect(sanitizeFileName('Dune (2021) 1080p'), 'Dune');
      expect(sanitizeFileName('Dune 2021 720p'), 'Dune');
      expect(sanitizeFileName('Movie 4K'), 'Movie');
    });

    test('empty input becomes untitled', () {
      expect(sanitizeFileName('///'), 'untitled');
      expect(sanitizeFileName('   '), 'untitled');
    });

    test('trims trailing dots and spaces', () {
      expect(sanitizeFileName('Movie... '), 'Movie');
    });
  });

  group('movieFileName / seriesFileName', () {
    test('movie: title + year + ext', () {
      expect(movieFileName('Macheal (2009)', 2009, 'mp4'), 'Macheal 2009.mp4');
      expect(movieFileName('Macheal 2009', 2009, 'mkv'), 'Macheal 2009.mkv');
    });

    test('movie: no year means title only', () {
      expect(movieFileName('Unknown Film', 0, 'mp4'), 'Unknown Film.mp4');
    });

    test('series: zero-padded SxxEyy', () {
      expect(seriesFileName('Breaking Bad', 1, 1, 'mp4'),
          'Breaking Bad S01E01.mp4');
      expect(seriesFileName('Show', 12, 3, 'mkv'), 'Show S12E03.mkv');
    });

    test('series title is sanitized', () {
      expect(seriesFileName('Show: Part (2020)', 2, 5, 'mp4'),
          'Show Part S02E05.mp4');
    });
  });

  group('extractQualityTag', () {
    test('parses p-tags case-insensitively', () {
      expect(extractQualityTag('Dune 2021 1080p'), 1080);
      expect(extractQualityTag('Dune 2021 720P'), 720);
      expect(extractQualityTag('Dune 2021 480p'), 480);
      expect(extractQualityTag('Dune 2021 360p'), 360);
    });

    test('4K maps to 2160', () {
      expect(extractQualityTag('Dune 2021 4K'), 2160);
    });

    test('untagged titles yield null', () {
      expect(extractQualityTag('Dune 2021'), null);
      expect(extractQualityTag('Dune'), null);
    });
  });

  group('normalizeTitleForGrouping', () {
    test('same film, different tags/years, groups together', () {
      expect(
        normalizeTitleForGrouping('Dune (2021) 1080p'),
        normalizeTitleForGrouping('Dune 2021 720p'),
      );
      expect(
        normalizeTitleForGrouping('Dune 2021'),
        normalizeTitleForGrouping('DUNE (2021)'),
      );
    });

    test('different films stay apart', () {
      expect(
        normalizeTitleForGrouping('Dune'),
        isNot(normalizeTitleForGrouping('Dune Part Two')),
      );
    });
  });

  group('qualityOptions — never invent a quality', () {
    test('single untagged file yields exactly one original option', () {
      final options = qualityOptions(
        currentUrl: 'http://x/movie/1.mp4',
        currentStreamId: 1,
        currentName: 'Dune 2021',
        candidates: const [],
      );
      expect(options.length, 1);
      expect(options.first.quality, null);
      expect(options.first.label, 'الجودة الأصلية');
    });

    test('single tagged file yields exactly its own quality', () {
      final options = qualityOptions(
        currentUrl: 'http://x/movie/1.mp4',
        currentStreamId: 1,
        currentName: 'Dune 2021 720p',
        candidates: const [
          (url: 'http://x/movie/1.mp4', streamId: 1, name: 'Dune 2021 720p'),
        ],
      );
      expect(options.length, 1);
      expect(options.first.quality, 720);
    });

    test('duplicate listings group: highest first, deduped', () {
      final options = qualityOptions(
        currentUrl: 'http://x/movie/2.mp4',
        currentStreamId: 2,
        currentName: 'Dune 2021 720p',
        candidates: const [
          (url: 'http://x/movie/1.mp4', streamId: 1, name: 'Dune 2021 1080p'),
          (url: 'http://x/movie/2.mp4', streamId: 2, name: 'Dune 2021 720p'),
          (url: 'http://x/movie/3.mp4', streamId: 3, name: 'Dune 2021 480p'),
          // Same quality twice: first entry wins.
          (url: 'http://x/movie/4.mp4', streamId: 4, name: 'Dune 2021 720p'),
          // A different film must not leak in.
          (url: 'http://x/movie/9.mp4', streamId: 9, name: 'Dune Part Two 1080p'),
        ],
      );
      expect(options.map((o) => o.quality).toList(), [1080, 720, 480]);
      expect(options.first.streamId, 1);
    });

    test('untagged current file joins tagged variants as original', () {
      final options = qualityOptions(
        currentUrl: 'http://x/movie/5.mp4',
        currentStreamId: 5,
        currentName: 'Dune 2021',
        candidates: const [
          (url: 'http://x/movie/1.mp4', streamId: 1, name: 'Dune 2021 1080p'),
        ],
      );
      expect(options.map((o) => o.quality).toList(), [1080, null]);
    });

    test('max 720 never shows 1080', () {
      final options = qualityOptions(
        currentUrl: 'http://x/movie/2.mp4',
        currentStreamId: 2,
        currentName: 'Film 720p',
        candidates: const [
          (url: 'http://x/movie/2.mp4', streamId: 2, name: 'Film 720p'),
          (url: 'http://x/movie/3.mp4', streamId: 3, name: 'Film 480p'),
        ],
      );
      expect(options.every((o) => (o.quality ?? 0) <= 720), true);
      expect(options.any((o) => o.quality == 1080), false);
    });
  });

  group('isDownloadableUrl', () {
    test('container files pass', () {
      expect(isDownloadableUrl('http://x/movie/1/2/3.mp4'), true);
      expect(
          isDownloadableUrl('http://x/movie/1/2/3.mkv?token=abc'), true);
    });

    test('HLS and TS are refused', () {
      expect(isDownloadableUrl('http://x/live/1.m3u8'), false);
      expect(isDownloadableUrl('http://x/live/1.ts'), false);
      expect(isDownloadableUrl(''), false);
    });
  });

  group('extensionFromUrl', () {
    test('known containers from the path', () {
      expect(extensionFromUrl('http://x/a/b.mp4'), 'mp4');
      expect(extensionFromUrl('http://x/a/b.mkv?x=1'), 'mkv');
    });

    test('unknown falls back to mp4', () {
      expect(extensionFromUrl('http://x/a/b'), 'mp4');
      expect(extensionFromUrl('http://x/a/b.xyz'), 'mp4');
    });
  });

  group('resume math', () {
    test('Range header for an offset', () {
      expect(resumeRangeHeader(1234567), 'bytes=1234567-');
      expect(resumeRangeHeader(0), 'bytes=0-');
    });

    test('Content-Range total parsing', () {
      expect(parseContentRangeTotal('bytes 100-199/12345'), 12345);
      expect(parseContentRangeTotal('bytes */12345'), 12345);
      expect(parseContentRangeTotal(null), null);
      expect(parseContentRangeTotal('bytes 0-99/*'), null);
    });
  });

  group('queue ordering', () {
    DownloadItem item(String id, DownloadStatus status, int at) =>
        DownloadItem(
          id: id,
          mediaKey: 'm:$id',
          kind: 'movie',
          title: id,
          fileName: '$id.mp4',
          status: status,
          enqueuedAtMs: at,
        );

    test('nextWaiting picks the oldest queued item only', () {
      final items = [
        item('a', DownloadStatus.downloading, 100),
        item('b', DownloadStatus.queued, 300),
        item('c', DownloadStatus.queued, 200),
        item('d', DownloadStatus.completed, 50),
        item('e', DownloadStatus.paused, 150),
      ];
      expect(nextWaiting(items)?.id, 'c');
    });

    test('no queued items means null', () {
      expect(
        nextWaiting([item('a', DownloadStatus.downloading, 1)]),
        null,
      );
    });
  });

  group('DownloadItem progress', () {
    test('known total gives 0..1, unknown gives -1', () {
      const known = DownloadItem(
        id: '1',
        mediaKey: 'm',
        kind: 'movie',
        title: 't',
        fileName: 't.mp4',
        status: DownloadStatus.downloading,
        downloaded: 50,
        total: 100,
      );
      expect(known.progress, 0.5);
      const unknown = DownloadItem(
        id: '2',
        mediaKey: 'm',
        kind: 'movie',
        title: 't',
        fileName: 't.mp4',
        status: DownloadStatus.downloading,
        downloaded: 50,
        total: 0,
      );
      expect(unknown.progress, -1);
    });
  });
}
