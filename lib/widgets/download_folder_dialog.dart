import 'package:flutter/material.dart';

import '../download_channel.dart';

/// First-download folder prompt (v3.1.4).
///
/// Before v3.1.4 the app silently downloaded to the default
/// MediaStore folder, so users never learned there is a folder
/// permission at all — until a publish to their own chosen folder
/// failed with a bare "فشل". On the very first download (and only
/// when no custom folder is set yet) this dialog explains the
/// choice up front, in the same centered style as the v3.1.3
/// download-started dialog.
///
/// Result: [FolderPromptResult.picked] when the user chose a folder
/// through the SAF picker (the SAME mechanism Settings uses —
/// [DownloadChannel.pickFolder], persistable grant included),
/// [FolderPromptResult.useDefault] when they chose the default
/// folder, and [FolderPromptResult.dismissed] when they closed the
/// dialog without choosing. Callers proceed with enqueue in ALL
/// cases — the dialog never blocks a download; it only records
/// the choice (or the lack of one) for this first run.
enum FolderPromptResult { picked, useDefault, dismissed }

Future<FolderPromptResult> showDownloadFolderDialog(BuildContext context) {
  return showDialog<FolderPromptResult>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      content: const Text(
        'لحفظ التحميلات، التطبيق بحاجة لمجلد على جهازك. '
        'اختر مجلداً لحفظ الملفات فيه، أو استخدم المجلد الافتراضي.',
      ),
      actions: [
        TextButton(
          onPressed: () async {
            // Same SAF picker Settings uses; a cancel returns null
            // and is treated exactly like choosing the default.
            final label = await DownloadChannel.pickFolder();
            if (!dialogContext.mounted) return;
            Navigator.of(dialogContext).pop(
              label != null
                  ? FolderPromptResult.picked
                  : FolderPromptResult.useDefault,
            );
          },
          child: const Text('اختيار مجلد'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(
            FolderPromptResult.useDefault,
          ),
          child: const Text('استخدام المجلد الافتراضي'),
        ),
      ],
    ),
  ).then((result) => result ?? FolderPromptResult.dismissed);
}

/// Shows the first-download folder prompt when it applies: no
/// custom folder is set yet AND the prompt has never been shown.
/// Marks it shown BEFORE displaying, so it appears at most once
/// even if the dialog is dismissed or the app dies mid-dialog.
/// Never throws and never blocks the caller: on any failure the
/// caller simply proceeds (default folder), as before.
Future<void> maybeShowDownloadFolderPrompt(BuildContext context) async {
  try {
    final settings = await DownloadChannel.settings();
    if (settings.folderCustom) return;
    if (await DownloadFolderPromptStore.shown) return;
  } catch (_) {
    return;
  }
  await DownloadFolderPromptStore.setShown();
  if (!context.mounted) return;
  await showDownloadFolderDialog(context);
}
