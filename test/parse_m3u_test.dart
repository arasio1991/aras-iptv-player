import 'dart:convert';

import 'package:aras_iptv/xtream_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Regression tests for the v1.1 encoding fix: the server sends no charset,
/// so the playlist must be decoded from raw UTF-8 bytes — decoding the same
/// bytes as Latin-1 produces mojibake ("قنوات عربية" becomes garbage).
void main() {
  group('parseM3u Arabic encoding', () {
    const m3u = '''
#EXTM3U
#EXTINF:-1 tvg-name="MBC 1 HD" tvg-logo="http://x/logo.png" group-title="قنوات عربية",MBC 1 HD
http://server/123/456/789
#EXTINF:-1 tvg-name="MBC 2 HD" tvg-logo="" group-title="قنوات عربية",MBC 2 HD
http://server/123/456/790
#EXTINF:-1 tvg-name="Al Jazeera" tvg-logo="" group-title="قنوات إخبارية",Al Jazeera
http://server/123/456/791
''';

    test('Arabic group-titles survive a UTF-8 bytes round-trip', () {
      // Simulate the fixed download path: raw bytes -> utf8.decode.
      final bytes = utf8.encode(m3u);
      final decoded = utf8.decode(bytes, allowMalformed: true);
      final data = parseM3u(decoded);

      expect(data.channels, hasLength(3));
      expect(data.groups, contains('قنوات عربية'));
      expect(data.groups, contains('قنوات إخبارية'));
      expect(data.channels.first.group, 'قنوات عربية');
      expect(data.channels.first.name, 'MBC 1 HD');
    });

    test('Latin-1 decoding would corrupt the same bytes (the old bug)', () {
      final bytes = utf8.encode(m3u);
      // What Dart's http `res.body` did before the fix: Latin-1 decode.
      final latin1Text = latin1.decode(bytes);
      final data = parseM3u(latin1Text);
      // The group is no longer the correct Arabic string.
      expect(data.groups, isNot(contains('قنوات عربية')));
    });
  });

  group('repairMojibake (v1.0.2 legacy cache, v1.2)', () {
    test('repairs Latin-1 mojibake back to Arabic', () {
      const original = 'قنوات عربية';
      // What the v1.0.2 cache contains: UTF-8 bytes read as Latin-1.
      final mojibake = latin1.decode(utf8.encode(original));
      expect(mojibake, isNot(original));
      expect(repairMojibake(mojibake), original);
    });

    test('leaves correct text unchanged', () {
      expect(repairMojibake('قنوات عربية'), 'قنوات عربية');
      expect(repairMojibake('MBC 1 HD'), 'MBC 1 HD');
    });

    test('a repaired legacy cache parses with Arabic groups', () {
      const m3u = '''
#EXTM3U
#EXTINF:-1 tvg-name="MBC 1 HD" tvg-logo="" group-title="قنوات عربية",MBC 1 HD
http://server/123/456/789
''';
      // Simulate the stored v1.0.2 cache (mojibake), then repair it.
      final stored = latin1.decode(utf8.encode(m3u));
      final data = parseM3u(repairMojibake(stored));
      expect(data.channels, hasLength(1));
      expect(data.groups, contains('قنوات عربية'));
    });
  });

  test('PlaylistData copyWith marks stale (v1.2 fallback)', () {
    const m3u = '''
#EXTM3U
#EXTINF:-1 tvg-name="MBC 1 HD" tvg-logo="" group-title="قنوات عربية",MBC 1 HD
http://server/123/456/789
''';
    final data = parseM3u(m3u);
    expect(data.isStale, isFalse);
    final stale = data.copyWith(isStale: true);
    expect(stale.isStale, isTrue);
    expect(stale.channels.length, data.channels.length);
    expect(stale.groups, data.groups);
  });

  group('parseM3u movies and series', () {
    const m3u = '''
#EXTM3U
#EXTINF:-1 tvg-name="Movie One" tvg-logo="http://x/m1.png" group-title="أفلام أجنبية",Movie One
http://server/123/456/movie/1001.mp4
#EXTINF:-1 tvg-name="مسلسل الحشاشين S01 E01" tvg-logo="http://x/s.png" group-title="مسلسلات عربية",مسلسل الحشاشين S01 E01
http://server/123/456/series/2001.mp4
#EXTINF:-1 tvg-name="مسلسل الحشاشين S01 E02" tvg-logo="http://x/s.png" group-title="مسلسلات عربية",مسلسل الحشاشين S01 E02
http://server/123/456/series/2002.mp4
#EXTINF:-1 tvg-name="مسلسل الحشاشين S02 E01" tvg-logo="http://x/s.png" group-title="مسلسلات عربية",مسلسل الحشاشين S02 E01
http://server/123/456/series/2003.mp4
#EXTINF:-1 tvg-name="Breaking Bad S02E03" tvg-logo="" group-title="Series EN",Breaking Bad S02E03
http://server/123/456/series/2004.mp4
#EXTINF:-1 tvg-name="MBC 1 HD" tvg-logo="" group-title="قنوات عربية",MBC 1 HD
http://server/123/456/789
''';

    test('movies are parsed, live channels stay separate', () {
      final data = parseM3u(utf8.decode(utf8.encode(m3u)));
      expect(data.movies, hasLength(1));
      expect(data.movies.first.name, 'Movie One');
      expect(data.movies.first.group, 'أفلام أجنبية');
      expect(data.movieGroups, contains('أفلام أجنبية'));
      expect(data.channels, hasLength(1));
      expect(data.channels.first.name, 'MBC 1 HD');
    });

    test('series are grouped by name with seasons and episodes', () {
      final data = parseM3u(utf8.decode(utf8.encode(m3u)));
      expect(data.series, hasLength(2));

      final hash = data.series.firstWhere((s) => s.name == 'مسلسل الحشاشين');
      expect(hash.episodes, hasLength(3));
      expect(hash.seasons, [1, 2]);
      expect(hash.episodesOf(1), hasLength(2));
      expect(hash.episodesOf(1).first.name, 'الحلقة 1');
      expect(hash.episodesOf(2).first.name, 'الحلقة 1');

      final bb = data.series.firstWhere((s) => s.name == 'Breaking Bad');
      expect(bb.episodes, hasLength(1));
      expect(bb.seasons, [2]);
      expect(bb.episodes.first.episode, 3);
      expect(bb.episodes.first.name, 'الحلقة 3');
    });
  });
}
