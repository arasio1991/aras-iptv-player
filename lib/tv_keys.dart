import 'package:flutter/services.dart';

/// Remote-key → app-action mapping for the Android TV version
/// (v3.0.5). Pure functions, unit-tested in test/tv_test.dart.
///
/// Key facts (Flutter's Android key mapping, verified against the
/// bundled Flutter 3.47.8 key definitions):
/// - The TCL remote's ☰ menu button arrives as [LogicalKeyboardKey.contextMenu].
/// - GUIDE arrives as [LogicalKeyboardKey.guide], EXIT as
///   [LogicalKeyboardKey.exit] (some remotes send Escape instead —
///   handled the same way).
/// - Home / Assistant / Netflix keys are system-reserved and never
///   reach the app; there is no dedicated search key on this remote,
///   so search is reached via sidebar / long-press Menu / GUIDE.
/// - The Back key is NOT mapped here: it flows through PopScope /
///   the shell's double-back logic, exactly like the phone app.

/// Actions a remote key can trigger in the TV shell or player.
enum TvKeyAction {
  /// Toggle the left drawer (menu short press).
  toggleDrawer,

  /// Open the comprehensive movies+series search (no channels).
  openSearch,

  /// Exit the app immediately.
  exitApp,

  /// Player: play / pause toggle.
  togglePlayPause,

  /// Player: seek back 10 s (media rewind).
  seekBack,

  /// Player: seek forward 10 s (media fast-forward).
  seekForward,

  /// Player: show / hide the controls overlay.
  toggleControls,

  /// No TV action — let normal focus traversal / widgets handle it.
  none,
}

/// Maps a logical key to its TV action. The Menu key is deliberately
/// NOT mapped here: short vs long press is timing, handled by the
/// shell's menu-press timer (see [menuLongPressThreshold]).
TvKeyAction tvKeyAction(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.guide) return TvKeyAction.openSearch;
  if (key == LogicalKeyboardKey.exit || key == LogicalKeyboardKey.escape) {
    return TvKeyAction.exitApp;
  }
  if (key == LogicalKeyboardKey.mediaPlayPause ||
      key == LogicalKeyboardKey.mediaPlay) {
    return TvKeyAction.togglePlayPause;
  }
  if (key == LogicalKeyboardKey.mediaRewind) return TvKeyAction.seekBack;
  if (key == LogicalKeyboardKey.mediaFastForward) {
    return TvKeyAction.seekForward;
  }
  return TvKeyAction.none;
}

/// True for the remote's ☰ menu button (short/long-press handled by
/// the shell, not by [tvKeyAction]).
bool isTvMenuKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.contextMenu;

/// How long the Menu key must be held to count as a long press
/// (opens search instead of toggling the drawer).
const Duration menuLongPressThreshold = Duration(milliseconds: 500);

/// Grid column count for a TV screen of [width] logical px
/// (10-foot UI: posters stay legible from couch distance).
/// - 49" 1080p/4K set (logical width ~1920): 6 columns.
/// - 720p set (logical width ~1280): 5 columns.
/// - Smaller / split views: 4 columns.
int tvGridColumns(double width) {
  if (width >= 1700) return 6;
  if (width >= 1150) return 5;
  return 4;
}
