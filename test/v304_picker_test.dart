import 'package:aras_iptv/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// v3.0.4 theme colour picker tests — the picker widget only.
///
/// The full SettingsScreen is NOT pumped here: it needs a real
/// account list, account-info loading and secure storage
/// (OmdbKeyStore in initState), which is far heavier than the
/// picker logic — the wiring (`current` read from
/// `settings.accentColor`, tap → `copyWith(accentColor:)` →
/// `onSettingsChanged`) is verified by inspection of
/// settings_screen.dart instead. The picker itself is a pure
/// stateless widget, so it pumps with no fixtures.
void main() {
  group('accentColorOptions (v3.0.4)', () {
    test('exactly the 10 agreed colours, orange first (the default)', () {
      expect(accentColorOptions.length, 10);
      expect(accentColorOptions.first.label, 'برتقالي');
      expect(accentColorOptions.first.value, 0xFFFF7A00);
      expect(
        accentColorOptions.map((o) => o.label).toList(),
        [
          'برتقالي',
          'أحمر',
          'وردي',
          'بنفسجي',
          'أزرق',
          'سماوي',
          'أخضر',
          'تركوازي',
          'ليموني',
          'أصفر',
        ],
      );
      expect(
        accentColorOptions.map((o) => o.value).toList(),
        [
          0xFFFF7A00,
          0xFFFF3B30,
          0xFFFF2E88,
          0xFF7C4DFF,
          0xFF2E7DFF,
          0xFF00B8D9,
          0xFF00C853,
          0xFF00BFA5,
          0xFFAEEA00,
          0xFFFFD600,
        ],
      );
    });

    test('labels and values are unique, all fully opaque', () {
      final labels = accentColorOptions.map((o) => o.label);
      expect(labels.toSet().length, 10);
      final values = accentColorOptions.map((o) => o.value);
      expect(values.toSet().length, 10);
      for (final value in values) {
        expect(value & 0xFF000000, 0xFF000000);
      }
    });
  });

  group('AccentColorPicker widget (v3.0.4)', () {
    Future<void> pumpPicker(
      WidgetTester tester, {
      required int current,
      required ValueChanged<int> onSelected,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccentColorPicker(
              current: current,
              onSelected: onSelected,
            ),
          ),
        ),
      );
    }

    testWidgets('shows all 10 labels and marks only the active one',
        (tester) async {
      await pumpPicker(
        tester,
        current: 0xFFFF7A00,
        onSelected: (_) {},
      );
      for (final option in accentColorOptions) {
        expect(find.text(option.label), findsOneWidget);
      }
      // Exactly one check mark — on the active (orange) swatch.
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    });

    testWidgets('tapping a swatch reports its ARGB value', (tester) async {
      int? selected;
      await pumpPicker(
        tester,
        current: 0xFFFF7A00,
        onSelected: (value) => selected = value,
      );
      await tester.tap(find.text('أحمر'));
      expect(selected, 0xFFFF3B30);
    });

    testWidgets('tapping the already-active swatch still reports it',
        (tester) async {
      int? selected;
      await pumpPicker(
        tester,
        current: 0xFF00C853,
        onSelected: (value) => selected = value,
      );
      await tester.tap(find.text('أخضر'));
      expect(selected, 0xFF00C853);
    });
  });
}
