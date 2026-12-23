import 'package:flutter/material.dart';

/// Centered "download started" dialog (v3.1.3) — replaces the old
/// success snackbar whose "عرض" action was dead once the user left
/// the detail screen: the snackbar was tied to the detail screen's
/// context, so after navigating back to Home the action had no
/// screen to open. The dialog appears immediately on a successful
/// add, in the same moment, so both actions always work.
///
/// [onGoToDownloads] runs with the caller's own (outer screen)
/// context — never the dialog builder's context — so pushing the
/// Downloads screen always lands correctly. Tapping outside the
/// dialog dismisses it, which is the same as "continue browsing".
Future<void> showDownloadStartedDialog(
  BuildContext context, {
  required VoidCallback onGoToDownloads,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      content: const Text('جاري تحميل الفيديو'),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(dialogContext).pop();
            onGoToDownloads();
          },
          child: const Text('الذهاب للتحميلات'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('متابعة التصفح'),
        ),
      ],
    ),
  );
}
