import 'dart:async';

import 'package:flutter/material.dart';

import '../models.dart';
import '../netflix_theme.dart';
import '../resume.dart';
import '../widgets/poster.dart';
import '../widgets/v3_widgets.dart';
import 'player_screen.dart';

/// Dedicated Continue Watching screen (v3.0, design round 4): ONLY
/// the items the user was watching, with progress bars + remaining
/// time. Tap resumes from the saved position (a series resumes the
/// right episode + position). The home rail stays too; its
/// "عرض الكل" opens this screen.
class ContinueScreen extends StatefulWidget {
  final ResumeStore resumeStore;
  final PlaylistSource source;
  final StreamFormat format;

  /// Opens the series detail for a series resume entry (so the
  /// user can pick another episode). Movies play directly.
  final ValueChanged<SeriesItem>? onOpenSeries;

  const ContinueScreen({
    super.key,
    required this.resumeStore,
    required this.source,
    required this.format,
    this.onOpenSeries,
  });

  @override
  State<ContinueScreen> createState() => _ContinueScreenState();
}

class _ContinueScreenState extends State<ContinueScreen> {
  List<ResumeEntry> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final items = await widget.resumeStore.list();
    if (!mounted) return;
    setState(() {
      _items = items;
      _loading = false;
    });
  }

  void _resume(ResumeEntry entry) {
    final kind = entry.isSeries ? PlayableKind.episode : PlayableKind.movie;
    Navigator.of(context)
        .push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          item: PlayableItem(name: entry.name, url: entry.url, kind: kind),
          source: widget.source,
          format: widget.format,
          startPosition: Duration(milliseconds: entry.positionMs),
          onPosition: (position, duration) {
            unawaited(
              widget.resumeStore.save(
                ResumeEntry(
                  kind: entry.kind,
                  itemId: entry.itemId,
                  name: entry.name,
                  cover: entry.cover,
                  rating: entry.rating,
                  added: entry.added,
                  url: entry.url,
                  season: entry.season,
                  episode: entry.episode,
                  episodeId: entry.episodeId,
                  positionMs: position.inMilliseconds,
                  durationMs: duration.inMilliseconds,
                  updatedAtMs: DateTime.now().millisecondsSinceEpoch,
                ),
              ),
            );
          },
        ),
      ),
    )
        .then((_) => _load());
  }

  Future<void> _remove(ResumeEntry entry) async {
    await widget.resumeStore.delete(entry.kind, entry.itemId);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NetColors.background,
      appBar: AppBar(
        backgroundColor: NetColors.background,
        foregroundColor: NetColors.text,
        title: const Text(
          'أكمل المشاهدة',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        centerTitle: true,
      ),
      body: SafeArea(
        child: _loading
            ? Center(
                child: CircularProgressIndicator(color: NetColors.accent),
              )
            : _items.isEmpty
                ? const V3EmptyState(
                    icon: Icons.history_rounded,
                    message:
                        'ما في شي هون لسا — بس تشوف فيلم أو مسلسل وتوقف بنصه، بيطلع هون وبتكمل من نفس المكان.',
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 14,
                      crossAxisSpacing: 10,
                      childAspectRatio: 0.52,
                    ),
                    itemCount: _items.length,
                    itemBuilder: (context, index) {
                      final entry = _items[index];
                      return _ContinueGridCard(
                        entry: entry,
                        onTap: () => _resume(entry),
                        onRemove: () => _remove(entry),
                      );
                    },
                  ),
      ),
    );
  }
}

class _ContinueGridCard extends StatelessWidget {
  final ResumeEntry entry;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  const _ContinueGridCard({
    required this.entry,
    required this.onTap,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final remaining = entry.remaining;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        return InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  PosterImage(
                    url: entry.cover,
                    width: w,
                    height: w * 1.5,
                    fallbackIcon: entry.isSeries
                        ? Icons.tv_rounded
                        : Icons.movie_rounded,
                    dark: true,
                  ),
                  PositionedDirectional(
                    top: 6,
                    end: 6,
                    child: GestureDetector(
                      onTap: onRemove,
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.close_rounded,
                          size: 15,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                entry.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: NetColors.text,
                ),
              ),
              const SizedBox(height: 7),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  value: entry.progress,
                  minHeight: 4,
                  backgroundColor: const Color(0xFF2C2C2C),
                  valueColor: AlwaysStoppedAnimation<Color>(
                    NetColors.accent,
                  ),
                ),
              ),
              if (remaining != null)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    'متبقٍ ${formatRemainingHHMM(remaining)}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: NetColors.subtext,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
