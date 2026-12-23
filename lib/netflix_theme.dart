import 'package:flutter/material.dart';

/// Current theme accent (v3.0.4). Every screen reads the accent
/// through [NetColors.accent] / [NetColors.accentDark] /
/// [NetColors.accentLight], which all read this notifier — changing
/// it (via [applyAccent]) repaints the whole app through the
/// ValueListenableBuilder in main.dart. Default bright orange.
final ValueNotifier<Color> accentNotifier = ValueNotifier<Color>(
  const Color(0xFFFF7A00),
);

/// Applies a new accent colour (ARGB int, e.g. from settings).
void applyAccent(int argb) => accentNotifier.value = Color(argb);

/// Foreground text/icon colour to use ON the accent: near-black
/// when the accent is light (luminance > 0.5 — covers Lime
/// #AEEA00 and Yellow #FFD600), white otherwise.
Color get onAccent => NetColors.onAccent;

/// Netflix-style dark palette (v3.0) for the browsing screens
/// (Home / Live / Movies / Series + their detail screens and the
/// category screen). Since v2.0 the whole app is dark (login and
/// settings too) and the accent is bright orange instead of
/// Netflix red — the user's one design difference from the
/// reference app. No Netflix logo or wordmark is used anywhere —
/// "Netflix-style" means the layout pattern (dark rails + big
/// posters + ratings), not copied branding.
///
/// v3.0 — colors now match the agreed design prototype exactly:
/// background #0A0A0A, cards #161616, hairlines rgba white .08.
class NetColors {
  /// Near-black background (prototype --bg).
  static const Color background = Color(0xFF0A0A0A);

  /// Dark surface for cards / tiles / search fields (prototype
  /// --card).
  static const Color surface = Color(0xFF161616);

  /// Slightly lighter surface for icon placeholders (prototype
  /// --card2).
  static const Color placeholder = Color(0xFF1D1D1D);

  /// Hairline borders on dark cards (prototype --line).
  static const Color border = Color(0xFF262626);

  /// Primary text on dark.
  static const Color text = Colors.white;

  /// Secondary text on dark (prototype --muted).
  static const Color subtext = Color(0xFFB5B5B5);

  /// Dim text on dark (prototype --dim).
  static const Color dim = Color(0xFF8A8A8A);

  /// Bright orange accent (v2.0): selected nav item, active
  /// states, primary buttons on dark screens. Replaces the old
  /// Netflix red — orange is the user's chosen brand color.
  ///
  /// v3.0.4: no longer a const — reads [accentNotifier], so the
  /// Settings theme picker can change it app-wide at runtime.
  /// NOTE: this is NOT a constant expression any more — do NOT use
  /// it inside a `const` constructor (e.g. `const BorderSide(...)`
  /// or `const Icon(...)`); drop the `const` at those call sites.
  static Color get accent => accentNotifier.value;

  /// Darker accent for gradients (prototype --orange-dark).
  /// v3.0.4: derived from the current accent — HSL lightness x0.78.
  static Color get accentDark {
    final hsl = HSLColor.fromColor(accentNotifier.value);
    return hsl.withLightness((hsl.lightness * 0.78).clamp(0.0, 1.0)).toColor();
  }

  /// Lighter accent for highlights. v3.0.4: derived from the
  /// current accent — HSL lightness x1.12.
  static Color get accentLight {
    final hsl = HSLColor.fromColor(accentNotifier.value);
    return hsl.withLightness((hsl.lightness * 1.12).clamp(0.0, 1.0)).toColor();
  }

  /// Foreground text/icon colour to use ON the accent: near-black
  /// when the accent is light (luminance > 0.5 — covers Lime
  /// #AEEA00 and Yellow #FFD600), white otherwise.
  static Color get onAccent => accentNotifier.value.computeLuminance() > 0.5
      ? const Color(0xFF1A1A1A)
      : Colors.white;

  /// Amber star for the IMDb rating badge (prototype --gold).
  static const Color star = Color(0xFFFFC107);
}
