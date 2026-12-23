import 'dart:async';

import 'package:flutter/material.dart';

import '../download_channel.dart';
import '../download_permission.dart';
import '../downloads.dart';
import '../favorites.dart';
import '../filters.dart';
import '../models.dart';
import '../netflix_theme.dart';
import '../ratings.dart';
import '../resume.dart';
import '../widgets/poster.dart';
import '../widgets/v3_widgets.dart';
import '../widgets/download_started_dialog.dart';
import '../widgets/download_folder_dialog.dart';
import 'downloads_screen.dart';
import 'player_screen.dart';

/// Movie detail (v3.0): poster hero, title, structured meta
/// (★ rating • IMDb • duration • year), English genre chips,
/// play button (+ resume from the saved position when one exists),
/// favorite toggle, plot + director/actors from OMDb when the key
/// is configured. Tap a poster anywhere else opens this screen —
/// never plays directly.
class MovieDetailScreen extends StatefulWidget {
  final Movie movie;
  final PlaylistSource source;
  final StreamFormat format;
  final FavoritesRepository favorites;
  final RatingsService? ratings;
  final ResumeStore? resumeStore;

  /// v3.1.0 — same-title candidates for the quality picker.
  /// Null on the M3U path (no DB): the picker then offers the
  /// single file itself, never an invented quality.
  final Future<List<Movie>> Function(String baseTitle)? findVariants;

  const MovieDetailScreen({
    super.key,
    required this.movie,
    required this.source,
    required this.format,
    required this.favorites,
    this.ratings,
    this.resumeStore,
    this.findVariants,
  });

  @override
  State<MovieDetailScreen> createState() => _MovieDetailScreenState();
}

class _MovieDetailScreenState extends State<MovieDetailScreen> {
  bool _isFav = false;
  OmdbTitle? _details;
  ResumeEntry? _resume;

  /// v3.1.0 — download state for this movie (badge + button).
  DownloadItem? _downloaded;
  DownloadItem? _activeDownload;

  /// True once [_load] has finished (v3.0.1): the empty-state line
  /// below must only appear after loading is done, never while the
  /// details are still in flight.
  bool _loaded = false;

  String get _itemId => widget.movie.streamId > 0
      ? widget.movie.streamId.toString()
      : 'name|${widget.movie.name}';

  /// Queue key: panel stream id when known, else the title.
  String get _mediaKey => widget.movie.streamId > 0
      ? 'movie:${widget.movie.streamId}'
      : 'movie:name:${widget.movie.name}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// v3.1.0 — download badge state, loaded SEPARATELY from
  /// [_load]: platform-channel round-trips need extra pump
  /// cycles in widget tests (and are non-critical UI), so they
  /// must never delay the detail content's own `_loaded` state.
  Future<void> _loadDownloadState() async {
    final downloaded = await DownloadChannel.findCompleted(_mediaKey);
    final active = downloaded == null
        ? await DownloadChannel.findActive(_mediaKey)
        : null;
    if (!mounted) return;
    setState(() {
      _downloaded = downloaded;
      _activeDownload = active;
    });
  }

  Future<void> _load() async {
    final fav =
        await widget.favorites.isFavorite('movie', _itemId);
    final resume =
        await widget.resumeStore?.forItem('movie', _itemId);
    // v3.0.3 item 6: panel detail first (get_vod_info via the
    // ratings service, merged with OMDb as fallback) when the
    // movie carries a panel stream id; M3U movies (streamId 0)
    // keep the old title-only call (OMDb only). NOTE: Movie.streamId
    // is a non-nullable int (0 = no panel id), so the guard is
    // `> 0`, not a null check.
    final details = widget.movie.streamId > 0
        ? await widget.ratings?.detailsFor(
            title: widget.movie.name,
            kind: 'movie',
            itemId: widget.movie.streamId.toString(),
          )
        : await widget.ratings?.detailsFor(title: widget.movie.name);
    if (!mounted) return;
    setState(() {
      _isFav = fav;
      _resume = resume;
      _details = details;
      _loaded = true;
    });
    // Badge state arrives a frame later, never delaying content.
    unawaited(_loadDownloadState());
  }

  /// v3.1.0 — download button behavior:
  /// downloaded → play the local file; queued/active → open the
  /// Downloads screen; otherwise → quality picker (honest
  /// options only, see downloads.dart) → enqueue.
  Future<void> _onDownloadTap() async {
    final downloaded = _downloaded;
    if (downloaded?.localUri != null) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            item: PlayableItem(
              name: widget.movie.name,
              url: downloaded!.localUri!,
              kind: PlayableKind.movie,
            ),
            source: widget.source,
            format: widget.format,
            localUri: downloaded.localUri,
          ),
        ),
      );
      return;
    }
    if (_activeDownload != null) {
      _openDownloads();
      return;
    }
    final movie = widget.movie;
    if (!isDownloadableUrl(movie.url)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('هذا العنوان غير قابل للتحميل')),
      );
      return;
    }
    var candidates = <({String url, int streamId, String name})>[];
    final findVariants = widget.findVariants;
    if (findVariants != null) {
      try {
        final found = await findVariants(cleanTitleForFile(movie.name));
        candidates = [
          for (final m in found)
            (url: m.url, streamId: m.streamId, name: m.name),
        ];
      } catch (_) {
        candidates = [];
      }
    }
    if (!mounted) return;
    final options = qualityOptions(
      currentUrl: movie.url,
      currentStreamId: movie.streamId,
      currentName: movie.name,
      candidates: candidates,
    );
    final picked = await showModalBottomSheet<DownloadQualityOption>(
      context: context,
      backgroundColor: NetColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 18, 20, 6),
              child: Text(
                'اختر دقة التحميل',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: NetColors.text,
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(
                'تظهر فقط الدقات المتوفرة فعلاً لهذا الفيلم',
                style: TextStyle(color: NetColors.subtext, fontSize: 13),
              ),
            ),
            for (final option in options)
              ListTile(
                leading: Icon(
                  Icons.download_rounded,
                  color: NetColors.accent,
                ),
                title: Text(
                  option.label,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: NetColors.text,
                  ),
                ),
                onTap: () => Navigator.of(context).pop(option),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    // v3.1.3 — ask for the notification permission so the download
    // notification can appear; never blocks the enqueue below.
    await requestDownloadNotificationPermission();
    if (!mounted) return;
    // v3.1.4 — first-download folder prompt (once, only when no
    // custom folder is set); never blocks the enqueue below.
    await maybeShowDownloadFolderPrompt(context);
    if (!mounted) return;
    final year = releaseYearFromTitle(movie.name);
    final res = await DownloadChannel.enqueue(
      mediaKey: _mediaKey,
      kind: 'movie',
      title: movie.name,
      fileName: movieFileName(
        movie.name,
        year,
        extensionFromUrl(picked.streamUrl),
      ),
      url: picked.streamUrl,
    );
    if (!mounted) return;
    if (!res.added) {
      // v3.1.1: show the REAL native error, not a generic message.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'تعذّرت إضافة التحميل'
            '${res.error != null ? ': ${res.error}' : ''}',
          ),
        ),
      );
      return;
    }
    if (!res.serviceStarted) {
      // Queued and visible, but the service could not start
      // (e.g. MIUI background restrictions) — guide the user to
      // exempt the app from battery optimization.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'أضيف إلى الطابور لكن تعذّر تشغيل خدمة التحميل — استثنِ التطبيق من تحسين البطارية ليبدأ التحميل',
          ),
          action: SnackBarAction(
            label: 'إعدادات البطارية',
            onPressed: () => DownloadChannel.openBatterySettings(),
          ),
        ),
      );
      _load();
      return;
    }
    // v3.1.3 — centered dialog instead of the success snackbar:
    // the snackbar's "عرض" action was dead once the user left the
    // detail screen. Error + battery snackbars above are untouched.
    showDownloadStartedDialog(context, onGoToDownloads: _openDownloads);
    _load();
  }

  void _openDownloads() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DownloadsScreen(
          source: widget.source,
          format: widget.format,
        ),
      ),
    ).then((_) => _load());
  }

  Future<void> _toggleFav() async {
    final now = await widget.favorites.toggle(
      FavoriteItem(
        kind: 'movie',
        itemId: _itemId,
        name: widget.movie.name,
        cover: widget.movie.logo,
        rating: widget.movie.rating,
        added: widget.movie.added,
        url: widget.movie.url,
        categoryId: widget.movie.categoryId,
        addedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (mounted) setState(() => _isFav = now);
  }

  void _play() {
    final resume = _resume;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          item: widget.movie.toPlayableItem(),
          source: widget.source,
          format: widget.format,
          startPosition: resume == null
              ? Duration.zero
              : Duration(milliseconds: resume.positionMs),
          onPosition: (position, duration) {
            unawaited(
              widget.resumeStore?.save(
                ResumeEntry(
                  kind: 'movie',
                  itemId: _itemId,
                  name: widget.movie.name,
                  cover: widget.movie.logo,
                  rating: widget.movie.rating,
                  added: widget.movie.added,
                  url: widget.movie.url,
                  positionMs: position.inMilliseconds,
                  durationMs: duration.inMilliseconds,
                  updatedAtMs: DateTime.now().millisecondsSinceEpoch,
                ),
              ),
            );
          },
        ),
      ),
    ).then((_) => _load());
  }

  @override
  Widget build(BuildContext context) {
    final movie = widget.movie;
    final resume = _resume;
    final genres = <String>[];
    final genre = imdbGenreOfItem(movie.group);
    if (genre != null) genres.add(genre);
    for (final g in splitPanelGenres(_details?.genre)) {
      if (!genres.contains(g)) genres.add(g);
    }
    return Scaffold(
      backgroundColor: NetColors.background,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 340,
            pinned: true,
            backgroundColor: NetColors.background,
            leading: _CircleButton(
              icon: Icons.arrow_back_rounded,
              onTap: () => Navigator.of(context).pop(),
            ),
            actions: [
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: _CircleButton(
                  icon: _isFav
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  iconColor:
                      _isFav ? NetColors.accent : Colors.white,
                  onTap: _toggleFav,
                ),
              ),
            ],
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  PosterImage(
                    url: movie.logo,
                    width: 500,
                    height: 340,
                    fallbackIcon: Icons.movie_rounded,
                    dark: true,
                    borderRadius: BorderRadius.zero,
                  ),
                  Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0x400A0A0A),
                          Color(0x8C0A0A0A),
                          Color(0xFA0A0A0A),
                        ],
                        stops: [0.0, 0.55, 0.98],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    movie.name,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w900,
                      height: 1.2,
                      color: NetColors.text,
                    ),
                  ),
                  const SizedBox(height: 9),
                  // v3.0.3 item 6: the merged panel detail is
                  // passed in directly — no live OMDb fetch here
                  // (ratings: null), panel rating + runtime from
                  // the detail, panel first / OMDb as fallback.
                  MetaLine(
                    title: movie.name,
                    ratings: null,
                    panelRating: _details?.imdbRating ?? movie.rating,
                    duration: _details?.runtime,
                    year: releaseYearFromTitle(movie.name),
                  ),
                  if (genres.isNotEmpty) ...[
                    const SizedBox(height: 13),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final g in genres)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 13,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: NetColors.surface,
                              border: Border.all(color: NetColors.border),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              g,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFFEDEDED),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _play,
                          icon: const Icon(
                            Icons.play_arrow_rounded,
                            size: 20,
                          ),
                          label: Text(
                            resume == null
                                ? 'تشغيل'
                                : 'متابعة من ${formatDurationHHMM(Duration(milliseconds: resume.positionMs))}',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          style: FilledButton.styleFrom(
                            backgroundColor: NetColors.accent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      // v3.1.0 — download: plays the local file
                      // when downloaded, otherwise queues it.
                      SizedBox(
                        width: 52,
                        height: 52,
                        child: OutlinedButton(
                          onPressed: _onDownloadTap,
                          style: OutlinedButton.styleFrom(
                            padding: EdgeInsets.zero,
                            side: BorderSide(
                              color: _downloaded != null
                                  ? Colors.lightGreen.withValues(alpha: 0.6)
                                  : NetColors.border,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child: Icon(
                            _downloaded != null
                                ? Icons.download_done_rounded
                                : _activeDownload != null
                                    ? Icons.downloading_rounded
                                    : Icons.download_rounded,
                            size: 23,
                            color: _downloaded != null
                                ? Colors.lightGreen
                                : Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 52,
                        height: 52,
                        child: OutlinedButton(
                          onPressed: _toggleFav,
                          style: OutlinedButton.styleFrom(
                            padding: EdgeInsets.zero,
                            side: BorderSide(
                              color: _isFav
                                  ? NetColors.accent.withValues(alpha: 0.6)
                                  : NetColors.border,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child: Icon(
                            _isFav
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            size: 23,
                            color: _isFav
                                ? NetColors.accent
                                : Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (resume != null) ...[
                    const SizedBox(height: 14),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: resume.progress,
                        minHeight: 4,
                        backgroundColor: const Color(0xFF2C2C2C),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          NetColors.accent,
                        ),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      'متبقٍ ${formatRemainingHHMM(resume.remaining ?? Duration.zero)}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: NetColors.subtext,
                      ),
                    ),
                  ],
                  // v3.1.0 — downloaded badge.
                  if (_downloaded != null) ...[
                    const SizedBox(height: 14),
                    const Row(
                      children: [
                        Icon(
                          Icons.download_done_rounded,
                          size: 16,
                          color: Colors.lightGreen,
                        ),
                        SizedBox(width: 6),
                        Text(
                          'نسخة محمّلة على الجهاز — زر التحميل بيشغّلها مباشرة',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.lightGreen,
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (_details?.plot != null) ...[
                    const SizedBox(height: 18),
                    Text(
                      _details!.plot!,
                      style: const TextStyle(
                        fontSize: 14.5,
                        height: 1.95,
                        color: Color(0xFFD8D8D8),
                      ),
                    ),
                  ],
                  if (_details?.director != null ||
                      _details?.actors != null) ...[
                    const SizedBox(height: 16),
                    if (_details?.director != null)
                      _crewLine('الإخراج', _details!.director!),
                    if (_details?.actors != null)
                      _crewLine('بطولة', _details!.actors!),
                  ],
                  // v3.0.1 — explicit empty state instead of silent
                  // empty space: only after loading finished and
                  // there is genuinely nothing to show (no plot,
                  // no director/actors, no genre chips at all).
                  if (_loaded &&
                      _details?.plot == null &&
                      _details?.director == null &&
                      _details?.actors == null &&
                      genres.isEmpty) ...[
                    const SizedBox(height: 18),
                    const Text(
                      'لا تتوفر معلومات إضافية عن هذا العنوان',
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.9,
                        color: NetColors.subtext,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _crewLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: RichText(
        text: TextSpan(
          style: const TextStyle(
            fontSize: 13.5,
            height: 2,
            color: NetColors.subtext,
          ),
          children: [
            TextSpan(
              text: '$label: ',
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                color: Color(0xFFEDEDED),
              ),
            ),
            TextSpan(text: value),
          ],
        ),
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final VoidCallback onTap;

  const _CircleButton({
    required this.icon,
    required this.onTap,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.black.withValues(alpha: 0.55),
        border: Border.all(color: NetColors.border),
      ),
      child: IconButton(
        icon: Icon(icon, size: 20, color: iconColor ?? Colors.white),
        onPressed: onTap,
        padding: EdgeInsets.zero,
      ),
    );
  }
}
