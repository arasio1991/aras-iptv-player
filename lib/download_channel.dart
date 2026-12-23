/// Dart ↔ native bridge for downloads (v3.1.0).
///
/// The engine is the native Android foreground service: it owns the
/// queue, the HTTP download with Range resume, the staged partial
/// files, and the notification. Dart only enqueues, polls status,
/// and drives settings — so the queue survives the app being
/// closed for hours.
///
/// SECURITY: download URLs contain the account credentials. They
/// are passed to native ONCE at enqueue time and never returned:
/// [queue] rows carry no URL, and nothing here logs one.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'downloads.dart';

/// One-time battery-optimization notice dismissal (v3.1.0): the
/// user is told once that the app should be exempted from battery
/// optimization so background downloads are never killed.
class DownloadNoticeStore {
  static const _key = 'downloads_battery_notice_dismissed';
  static const _storage = FlutterSecureStorage();

  static Future<bool> get dismissed async {
    try {
      return await _storage.read(key: _key) == '1';
    } catch (_) {
      return false;
    }
  }

  static Future<void> setDismissed() async {
    try {
      await _storage.write(key: _key, value: '1');
    } catch (_) {
      // Dismissal is best-effort; the notice may reappear.
    }
  }
}

/// First-download folder prompt dismissal (v3.1.4): the prompt is
/// shown at most once, so the flag is set before displaying it
/// and persists across restarts. Same storage as the battery
/// notice above — no new dependency.
class DownloadFolderPromptStore {
  static const _key = 'downloads_folder_prompt_shown';
  static const _storage = FlutterSecureStorage();

  static Future<bool> get shown async {
    try {
      return await _storage.read(key: _key) == '1';
    } catch (_) {
      return false;
    }
  }

  static Future<void> setShown() async {
    try {
      await _storage.write(key: _key, value: '1');
    } catch (_) {
      // Best-effort; the prompt may reappear once.
    }
  }
}

/// Download settings as reported by the native service.
class DownloadSettings {
  /// True = downloads run on Wi-Fi only; false = any data source.
  final bool wifiOnly;

  /// Human-readable current folder (e.g. "Downloads/ArasIPTV" or
  /// the SAF folder's display name).
  final String folderLabel;

  /// True when the user picked a custom SAF folder.
  final bool folderCustom;

  /// Active transport: 'wifi' | 'cellular' | 'none' | 'other' | ''.
  final String networkState;

  const DownloadSettings({
    required this.wifiOnly,
    required this.folderLabel,
    required this.folderCustom,
    this.networkState = '',
  });

  factory DownloadSettings.fromJson(Map<String, dynamic> json) {
    return DownloadSettings(
      wifiOnly: json['wifiOnly'] != false,
      folderLabel: json['folderLabel']?.toString() ?? 'Downloads/ArasIPTV',
      folderCustom: json['folderCustom'] == true,
      networkState: json['networkState']?.toString() ?? '',
    );
  }

  /// True when a queued item is currently held by the Wi-Fi-only
  /// policy (the service holds it the same way).
  bool get wifiHeld =>
      wifiOnly && networkState.isNotEmpty && networkState != 'wifi';

  static const defaults = DownloadSettings(
    wifiOnly: true,
    folderLabel: 'Downloads/ArasIPTV',
    folderCustom: false,
  );
}

/// Result of an enqueue call (v3.1.1).
///
/// [id] is the queue id, null when the item was NOT added.
/// [serviceStarted] reports whether the foreground service
/// actually started — meaningful only when [added] is true. A
/// rejected service start never fails the add: the row stays
/// queued and visible, and the UI guides the user to exempt the
/// app from battery optimization.
/// [error] carries the native error text when the add failed, so
/// the UI shows the real cause instead of a generic message.
class EnqueueResult {
  final String? id;
  final bool serviceStarted;
  final String? error;

  const EnqueueResult({
    this.id,
    required this.serviceStarted,
    this.error,
  });

  bool get added => id != null;

  factory EnqueueResult.fromMap(Map<String, dynamic> map) {
    return EnqueueResult(
      id: map['id']?.toString(),
      serviceStarted: map['serviceStarted'] != false,
    );
  }
}

/// Result of a queue load (v3.1.1): distinguishes "no downloads"
/// from "the load itself failed", so the UI never renders a
/// misleading empty state for a failed load.
class QueueResult {
  final List<DownloadItem> items;
  final String? error;

  const QueueResult({required this.items, this.error});
}

/// Channel wrapper. v3.1.1: native failures surface as structured
/// errors (code + message) instead of silent defaults wherever
/// the UI must tell failure apart from "nothing there".
class DownloadChannel {
  static const _channel = MethodChannel('aras.downloads');

  /// One-line native error text ("CODE: message" or just the
  /// message when there is no code).
  static String errorText(PlatformException e) {
    final code = e.code.isNotEmpty ? '${e.code}: ' : '';
    final msg = (e.message ?? '').trim();
    if (msg.isEmpty) return '${code}unknown native error'.trim();
    return '$code$msg';
  }

  /// Starts (or re-starts) the service when the queue has
  /// unfinished work — called on app launch and when the
  /// Downloads screen opens. No-op when the queue is empty.
  static Future<void> restore() async {
    try {
      await _channel.invokeMethod('restore');
    } catch (_) {
      // Native side absent (e.g. tests) — ignore.
    }
  }

  /// Enqueues one item. Never throws: failures come back as an
  /// [EnqueueResult] with [EnqueueResult.error] set.
  static Future<EnqueueResult> enqueue({
    required String mediaKey,
    required String kind,
    required String title,
    required String fileName,
    required String url,
    String seriesTitle = '',
    int season = 0,
    int episode = 0,
  }) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('enqueue', {
        'mediaKey': mediaKey,
        'kind': kind,
        'title': title,
        'fileName': fileName,
        'url': url,
        'seriesTitle': seriesTitle,
        'season': season,
        'episode': episode,
      });
      if (raw is Map) {
        return EnqueueResult.fromMap(Map<String, dynamic>.from(raw));
      }
      if (raw is String) {
        // Back-compat: an old native returning a bare id.
        return EnqueueResult(id: raw, serviceStarted: true);
      }
      return const EnqueueResult(
        serviceStarted: true,
        error: 'empty reply from native',
      );
    } on PlatformException catch (e) {
      return EnqueueResult(serviceStarted: true, error: errorText(e));
    } catch (e) {
      return EnqueueResult(serviceStarted: true, error: e.toString());
    }
  }

  /// Current queue snapshot with load-error reporting. Never
  /// contains URLs.
  static Future<QueueResult> queueWithError() async {
    try {
      final raw =
          await _channel.invokeMethod<List<dynamic>>('queue') ?? const [];
      return QueueResult(items: [
        for (final e in raw)
          if (e is Map) DownloadItem.fromJson(Map<String, dynamic>.from(e)),
      ]);
    } on PlatformException catch (e) {
      return QueueResult(items: const [], error: errorText(e));
    } catch (e) {
      return QueueResult(items: const [], error: e.toString());
    }
  }

  /// Current queue snapshot (newest last). Never contains URLs.
  /// Swallows load errors into an empty list — prefer
  /// [queueWithError] when the UI must tell "empty" apart from
  /// "failed to load".
  static Future<List<DownloadItem>> queue() async {
    return (await queueWithError()).items;
  }

  /// Completed item for [mediaKey], or null when not downloaded.
  static Future<DownloadItem?> findCompleted(String mediaKey) async {
    final items = await queue();
    for (final item in items) {
      if (item.mediaKey == mediaKey && item.isCompleted) return item;
    }
    return null;
  }

  /// Any non-terminal item for [mediaKey] (queued/downloading/
  /// paused/error), or null.
  static Future<DownloadItem?> findActive(String mediaKey) async {
    final items = await queue();
    for (final item in items) {
      if (item.mediaKey != mediaKey) continue;
      if (item.status == DownloadStatus.completed) continue;
      return item;
    }
    return null;
  }

  static Future<void> pause(String id) async {
    try {
      await _channel.invokeMethod('pause', {'id': id});
    } catch (_) {}
  }

  static Future<void> resume(String id) async {
    try {
      await _channel.invokeMethod('resume', {'id': id});
    } catch (_) {}
  }

  /// Removes a queued/active item and deletes its partial file.
  static Future<void> cancel(String id) async {
    try {
      await _channel.invokeMethod('cancel', {'id': id});
    } catch (_) {}
  }

  /// Deletes a completed item's file and its queue row.
  static Future<void> delete(String id) async {
    try {
      await _channel.invokeMethod('delete', {'id': id});
    } catch (_) {}
  }

  /// Sends a failed item back to the waiting queue.
  static Future<void> retry(String id) async {
    try {
      await _channel.invokeMethod('retry', {'id': id});
    } catch (_) {}
  }

  static Future<DownloadSettings> settings() async {
    try {
      final raw =
          await _channel.invokeMethod<Map<dynamic, dynamic>>('settings');
      if (raw == null) return DownloadSettings.defaults;
      return DownloadSettings.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return DownloadSettings.defaults;
    }
  }

  static Future<void> setWifiOnly(bool value) async {
    try {
      await _channel.invokeMethod('setWifiOnly', {'wifiOnly': value});
    } catch (_) {}
  }

  /// Opens the SAF folder picker. Returns the new folder label,
  /// or null when the user cancelled.
  static Future<String?> pickFolder() async {
    try {
      return await _channel.invokeMethod<String>('pickFolder');
    } catch (_) {
      return null;
    }
  }

  /// Opens the system file explorer at the save folder.
  /// Returns false when no explorer could open it.
  static Future<bool> openFolder() async {
    try {
      return await _channel.invokeMethod<bool>('openFolder') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// True when the app is exempt from battery optimization.
  static Future<bool> batteryOptimized() async {
    try {
      return await _channel.invokeMethod<bool>('batteryOptimized') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Opens the system battery-optimization settings screen.
  static Future<void> openBatterySettings() async {
    try {
      await _channel.invokeMethod('openBatterySettings');
    } catch (_) {}
  }

  /// Debug helper — never called in production UI.
  @visibleForTesting
  static MethodChannel get channelForTest => _channel;
}
