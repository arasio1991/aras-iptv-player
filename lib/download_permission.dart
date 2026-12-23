/// Download notification permission (v3.1.3).
///
/// Root cause of the missing download notification: the app never
/// declared or requested POST_NOTIFICATIONS, so on Android 13+ the
/// system "Show notifications" toggle was greyed out/locked and even
/// the download foreground-service notification never appeared.
///
/// This helper requests the permission exactly once per user action
/// (called from the download handlers). It NEVER blocks downloads:
/// callers await it but enqueue regardless of the outcome, and it
/// never loops or nags — [Permission.request] returns immediately
/// when already granted, and returns denied without a dialog when
/// permanently denied.
library;

import 'package:permission_handler/permission_handler.dart';

Future<void> requestDownloadNotificationPermission() async {
  try {
    final status = await Permission.notification.status;
    if (status.isGranted) return;
    await Permission.notification.request();
  } catch (_) {
    // Permission request must never break downloads: the queue
    // proceeds with or without the notification.
  }
}
