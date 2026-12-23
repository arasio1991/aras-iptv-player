import 'dart:async';

import 'package:flutter/material.dart';

import '../download_channel.dart';
import '../downloads.dart';
import '../models.dart';
import '../netflix_theme.dart';
import 'player_screen.dart';

/// Downloads screen (v3.1.0) — opened from the drawer entry
/// "التحميلات". Everything in one place: the strictly-sequential
/// queue (downloading + waiting + paused + failed, with live
/// progress) and the finished files (play from local file, delete).
///
/// The screen polls the native service every 2 s while visible;
/// the service itself runs independently of this screen (and of
/// the app) via its foreground service.
class DownloadsScreen extends StatefulWidget {
  final PlaylistSource source;
  final StreamFormat format;

  const DownloadsScreen({
    super.key,
    required this.source,
    required this.format,
  });

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  List<DownloadItem> _items = const [];
  DownloadSettings _settings = DownloadSettings.defaults;
  bool _batteryOk = true;
  bool _noticeDismissed = true;

  /// v3.1.1: load failure text, or null when the load succeeded.
  /// When non-null the screen shows an error banner instead of
  /// the misleading "no downloads yet" empty state.
  String? _loadError;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    DownloadChannel.restore();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final queueResult = await DownloadChannel.queueWithError();
    final results = await Future.wait([
      DownloadChannel.settings(),
      DownloadChannel.batteryOptimized(),
      DownloadNoticeStore.dismissed,
    ]);
    if (!mounted) return;
    setState(() {
      _items = queueResult.items;
      _loadError = queueResult.error;
      _settings = results[0] as DownloadSettings;
      _batteryOk = results[1] as bool;
      _noticeDismissed = results[2] as bool;
    });
  }

  String _statusLabel(DownloadItem item) {
    if (item.isWaiting && _settings.wifiHeld) return 'بانتظار Wi-Fi';
    return item.statusLabel;
  }

  void _playLocal(DownloadItem item) {
    final uri = item.localUri;
    if (uri == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          item: PlayableItem(
            name: item.title,
            url: uri,
            kind: item.kind == 'episode'
                ? PlayableKind.episode
                : PlayableKind.movie,
          ),
          source: widget.source,
          format: widget.format,
          localUri: uri,
        ),
      ),
    );
  }

  Future<void> _confirmDelete(DownloadItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NetColors.surface,
        title: const Text('حذف التحميل؟'),
        content: Text(
          'رح ينحذف الملف "${item.fileName}" نهائياً.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text(
              'حذف',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );
    if (ok == true) {
      await DownloadChannel.delete(item.id);
      _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final queued = _items
        .where((i) => i.status != DownloadStatus.completed)
        .toList();
    final done = _items.where((i) => i.isCompleted).toList();
    return Scaffold(
      backgroundColor: NetColors.background,
      appBar: AppBar(
        backgroundColor: NetColors.background,
        foregroundColor: NetColors.text,
        title: const Text(
          'التحميلات',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        centerTitle: true,
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        color: NetColors.accent,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            if (!_batteryOk && !_noticeDismissed)
              _BatteryNoticeCard(
                onOpenSettings: () {
                  DownloadChannel.openBatterySettings();
                },
                onDismiss: () async {
                  await DownloadNoticeStore.setDismissed();
                  if (mounted) setState(() => _noticeDismissed = true);
                },
              ),
            if (_loadError != null)
              _LoadErrorCard(
                error: _loadError!,
                onRetry: _refresh,
              ),
            if (_loadError == null && queued.isEmpty && done.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 48),
                child: Center(
                  child: Text(
                    'ما في تحميلات بعد — نزّل فيلم أو حلقة من صفحة التفاصيل',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: NetColors.subtext, fontSize: 15),
                  ),
                ),
              ),
            if (queued.isNotEmpty) ...[
              _SectionTitle('الطابور — واحد بيتحمّل والباقي في الانتظار'),
              for (final item in queued) _QueueRow(
                    item: item,
                    statusLabel: _statusLabel(item),
                    onPause: () async {
                      await DownloadChannel.pause(item.id);
                      _refresh();
                    },
                    onResume: () async {
                      await DownloadChannel.resume(item.id);
                      _refresh();
                    },
                    onCancel: () async {
                      await DownloadChannel.cancel(item.id);
                      _refresh();
                    },
                    onRetry: () async {
                      await DownloadChannel.retry(item.id);
                      _refresh();
                    },
                    // v3.1.4: restore a lost folder grant from the
                    // failed item itself (same picker as Settings).
                    onRepPick: () async {
                      await DownloadChannel.pickFolder();
                      _refresh();
                    },
                  ),
            ],
            if (done.isNotEmpty) ...[
              _SectionTitle('الملفات المنزّلة'),
              for (final item in done) _DoneRow(
                    item: item,
                    onPlay: () => _playLocal(item),
                    onDelete: () => _confirmDelete(item),
                  ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 10),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w800,
          color: NetColors.text,
        ),
      ),
    );
  }
}

/// One-time notice (v3.1.0): battery optimization can kill the
/// background service on aggressive phones. The user is guided
/// once to exempt the app; the notice never nags again.
class _BatteryNoticeCard extends StatelessWidget {
  final VoidCallback onOpenSettings;
  final VoidCallback onDismiss;

  const _BatteryNoticeCard({
    required this.onOpenSettings,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: NetColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: NetColors.accent.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'تنبيه لمرة واحدة: تحسين البطارية ممكن يوقف التحميلات بالخلفية',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: NetColors.text,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'إذا كان جهازك بيقيّد التطبيقات بالخلفية، افتح إعدادات البطارية واستثنِ Aras IPTV حتى تكمل التحميلات لو تركت التطبيق ساعات.',
            style: TextStyle(color: NetColors.subtext, height: 1.6),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              FilledButton(
                onPressed: onOpenSettings,
                style: FilledButton.styleFrom(
                  backgroundColor: NetColors.accent,
                  foregroundColor: Colors.white,
                ),
                child: const Text('فتح إعدادات البطارية'),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: onDismiss,
                child: const Text('تجاهل'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// v3.1.1: shown when the queue LOAD itself failed, so a broken
/// channel/DB never masquerades as "no downloads yet".
class _LoadErrorCard extends StatelessWidget {
  final String error;
  final VoidCallback onRetry;

  const _LoadErrorCard({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: NetColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.redAccent.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'تعذّر تحميل قائمة التحميلات',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: NetColors.text,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            error,
            style: const TextStyle(color: NetColors.subtext, height: 1.6),
          ),
          const SizedBox(height: 10),
          FilledButton(
            onPressed: onRetry,
            style: FilledButton.styleFrom(
              backgroundColor: NetColors.accent,
              foregroundColor: Colors.white,
            ),
            child: const Text('إعادة المحاولة'),
          ),
        ],
      ),
    );
  }
}

class _QueueRow extends StatelessWidget {
  final DownloadItem item;
  final String statusLabel;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onCancel;
  final VoidCallback onRetry;

  /// v3.1.4: re-pick the save folder, offered only for
  /// folder-permission errors. Null when not applicable.
  final VoidCallback? onRepPick;

  const _QueueRow({
    required this.item,
    required this.statusLabel,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onRetry,
    this.onRepPick,
  });

  @override
  Widget build(BuildContext context) {
    final progress = item.progress;
    // v3.1.4: error rows show the stored reason in plain Arabic
    // (empty when there is no reason to show).
    final errorText = item.isError ? downloadErrorText(item.reason) : '';
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: NetColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: NetColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: NetColors.text,
              ),
            ),
            const SizedBox(height: 3),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Text(
                item.fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.left,
                style: const TextStyle(
                  color: NetColors.subtext,
                  fontSize: 12,
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (item.isActive || item.isWaiting || item.isPaused)
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: progress >= 0
                    ? LinearProgressIndicator(
                        value: progress,
                        minHeight: 5,
                        backgroundColor: const Color(0xFF2C2C2C),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          NetColors.accent,
                        ),
                      )
                    : LinearProgressIndicator(
                        minHeight: 5,
                        backgroundColor: const Color(0xFF2C2C2C),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          NetColors.accent,
                        ),
                      ),
              ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    // v3.1.3 — actively downloading items use the
                    // user's exact format (no status word, no "/"):
                    // "{pct}% -- يتم تحميل {downloaded} من أصل {total}".
                    // Unknown total: no percentage claim. Every
                    // other state keeps its previous line untouched.
                    item.isActive
                        ? item.total > 0
                            ? '${(progress * 100).toInt()}% -- يتم تحميل ${formatBytes(item.downloaded)} من أصل ${formatBytes(item.total)}'
                            : 'يتم تحميل ${formatBytes(item.downloaded)}'
                        : '$statusLabel'
                            '${progress >= 0 ? ' • ${(progress * 100).toInt()}%' : ''}'
                            '${item.total > 0 ? ' • ${formatBytes(item.downloaded)} / ${formatBytes(item.total)}' : item.downloaded > 0 ? ' • ${formatBytes(item.downloaded)}' : ''}',
                    style: const TextStyle(
                      color: NetColors.subtext,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                if (item.isActive)
                  _RowButton(icon: Icons.pause_rounded, onTap: onPause)
                else if (item.isPaused)
                  _RowButton(icon: Icons.play_arrow_rounded, onTap: onResume)
                else if (item.isError)
                  _RowButton(icon: Icons.refresh_rounded, onTap: onRetry),
                // v3.1.4: a lost folder grant can be restored from
                // the failed item itself, next to retry/cancel.
                if (item.isError &&
                    item.reason == 'folder_permission' &&
                    onRepPick != null)
                  _RowButton(
                    icon: Icons.folder_open_rounded,
                    onTap: onRepPick!,
                  ),
                if (item.isWaiting)
                  _RowButton(icon: Icons.pause_rounded, onTap: onPause),
                _RowButton(icon: Icons.close_rounded, onTap: onCancel),
              ],
            ),
            // v3.1.4: the exact failure reason, under the status
            // line, for error rows only.
            if (errorText.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  errorText,
                  style: const TextStyle(
                    color: NetColors.subtext,
                    fontSize: 12,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _DoneRow extends StatelessWidget {
  final DownloadItem item;
  final VoidCallback onPlay;
  final VoidCallback onDelete;

  const _DoneRow({
    required this.item,
    required this.onPlay,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: NetColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: NetColors.border),
      ),
      child: ListTile(
        leading: const Icon(
          Icons.download_done_rounded,
          color: Colors.lightGreen,
        ),
        title: Text(
          item.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            color: NetColors.text,
          ),
        ),
        subtitle: Directionality(
          textDirection: TextDirection.ltr,
          child: Text(
            '${item.fileName} • ${formatBytes(item.downloaded)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.left,
            style: const TextStyle(color: NetColors.subtext, fontSize: 12),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: Icon(
                Icons.play_circle_fill_rounded,
                color: NetColors.accent,
                size: 30,
              ),
              onPressed: onPlay,
              tooltip: 'تشغيل من الجهاز',
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded),
              color: Colors.white70,
              onPressed: onDelete,
              tooltip: 'حذف الملف',
            ),
          ],
        ),
      ),
    );
  }
}

class _RowButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _RowButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(99),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Icon(icon, size: 21, color: Colors.white70),
      ),
    );
  }
}
