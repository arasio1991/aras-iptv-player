import 'package:flutter/services.dart';

/// Android TV detection (v3.0.5).
///
/// Positive detection only: the TV UI is shown ONLY when the Android
/// [UiModeManager] reports UI_MODE_TYPE_TELEVISION through the
/// `aras.tv` platform channel (implemented in MainActivity). Any
/// failure, any other platform, or a missing channel means "phone"
/// — so phone behavior stays identical unless TV is positively
/// detected.
///
/// [testOverride] exists for widget tests only: when non-null,
/// [isTelevision] returns it without touching the channel.
class TvDetect {
  static const _channel = MethodChannel('aras.tv');

  /// Test-only override. Never set in production code.
  static bool? testOverride;

  static Future<bool> isTelevision() async {
    final override = testOverride;
    if (override != null) return override;
    try {
      final result = await _channel.invokeMethod<bool>('isTelevision');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }
}
