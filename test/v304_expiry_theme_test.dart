import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/netflix_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

AccountInfo _infoWithExp(dynamic exp) => AccountInfo.fromJson({
  'user_info': {
    'username': 'testuser',
    'status': 'Active',
    'auth': 1,
    'exp_date': exp,
    'max_connections': 1,
    'active_cons': 0,
  },
  'server_info': {
    'url': 'http://panel.example:8080',
    'allowed_output_formats': ['m3u8', 'ts'],
  },
});

void main() {
  group('AccountInfo expiry (v3.0.4)', () {
    test('string Unix seconds "1814751078" -> 2027-07-05', () {
      // 1814751078 = 2027-07-05 01:31:18 UTC, so compare the date
      // part (the on-screen date), not midnight.
      final info = _infoWithExp('1814751078');
      expect(info.expiry, isNotNull);
      expect(info.expiry!.year, 2027);
      expect(info.expiry!.month, 7);
      expect(info.expiry!.day, 5);
      expect(info.expiry!.year, isNot(181475));
    });

    test('int Unix seconds 1814751078 -> 2027-07-05', () {
      final info = _infoWithExp(1814751078);
      expect(info.expiry, isNotNull);
      expect(info.expiry!.year, 2027);
      expect(info.expiry!.month, 7);
      expect(info.expiry!.day, 5);
    });

    test('string "0" -> null (never expires)', () {
      expect(_infoWithExp('0').expiry, isNull);
    });

    test('int 0 -> null (never expires)', () {
      expect(_infoWithExp(0).expiry, isNull);
    });

    test('ISO string still parses', () {
      final info = _infoWithExp('2027-07-05');
      expect(info.expiry, DateTime(2027, 7, 5));
    });

    test('ISO datetime string still parses', () {
      final info = _infoWithExp('2027-07-05T12:00:00');
      expect(info.expiry, DateTime(2027, 7, 5, 12));
    });

    test('bare YYYYMMDD 8-digit string falls through to tryParse', () {
      // Must NOT be read as Unix seconds (that would be 1970-08-22);
      // it falls through to tryParse, which DOES accept YYYYMMDD.
      final info = _infoWithExp('20270705');
      expect(info.expiry, DateTime(2027, 7, 5));
    });

    test('null exp_date -> null', () {
      expect(_infoWithExp(null).expiry, isNull);
    });
  });

  group('AppSettings accentColor (v3.0.4)', () {
    test('default is orange 0xFFFF7A00', () {
      expect(const AppSettings().accentColor, 0xFFFF7A00);
    });

    test('old JSON without the key falls back to orange', () {
      final settings = AppSettings.fromJson({'streamFormat': 'auto'});
      expect(settings.accentColor, 0xFFFF7A00);
    });

    test('round-trip preserves accentColor', () {
      const settings = AppSettings(accentColor: 0xFF00FF00);
      final restored = AppSettings.fromJson(settings.toJson());
      expect(restored.accentColor, 0xFF00FF00);
      expect(restored.streamFormat, StreamFormat.auto);
    });

    test('copyWith changes only accentColor', () {
      const settings = AppSettings();
      final next = settings.copyWith(accentColor: 0xFFFFD600);
      expect(next.accentColor, 0xFFFFD600);
      expect(next.streamFormat, StreamFormat.auto);
    });
  });

  group('Theme accent core (v3.0.4)', () {
    const orange = Color(0xFFFF7A00);

    setUp(() => applyAccent(0xFFFF7A00));
    tearDown(() => applyAccent(0xFFFF7A00));

    test('default accent is orange', () {
      expect(NetColors.accent, orange);
      expect(accentNotifier.value, orange);
    });

    test('applyAccent changes NetColors.accent', () {
      applyAccent(0xFF00FF00);
      expect(NetColors.accent, const Color(0xFF00FF00));
    });

    test('accentDark is darker, accentLight is lighter (orange)', () {
      final base = orange.computeLuminance();
      expect(NetColors.accentDark.computeLuminance(), lessThan(base));
      expect(NetColors.accentLight.computeLuminance(), greaterThan(base));
    });

    test('accentDark/accentLight follow a changed accent', () {
      applyAccent(0xFF0000FF); // blue
      final base = const Color(0xFF0000FF).computeLuminance();
      expect(NetColors.accentDark.computeLuminance(), lessThan(base));
      expect(NetColors.accentLight.computeLuminance(), greaterThan(base));
    });

    test('onAccent is white for orange, near-black for lime/yellow', () {
      applyAccent(0xFFFF7A00);
      expect(NetColors.onAccent, Colors.white);
      expect(onAccent, Colors.white);
      applyAccent(0xFFAEEA00); // Lime
      expect(NetColors.onAccent, const Color(0xFF1A1A1A));
      expect(onAccent, const Color(0xFF1A1A1A));
      applyAccent(0xFFFFD600); // Yellow
      expect(NetColors.onAccent, const Color(0xFF1A1A1A));
    });

    test('star gold untouched', () {
      expect(NetColors.star, const Color(0xFFFFC107));
    });
  });
}
