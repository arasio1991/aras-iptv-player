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
import '../xtream_service.dart';
import 'downloads_screen.dart';
import 'player_screen.dart';

/// Series detail: seasons as chips, episodes as a list. Tap an episode
/// to play it in the shared player screen.
///
/// Episodes load lazily (v1.3): series coming from the JSON API carry
/// only an id, so get_series_info is fetched when this screen opens.
/// Series from the M3U fallback already carry their episodes and are
/// shown directly.
///
/// v3.0 — favorites toggle, resume (the right episode + position),
/// OMDb meta (structured rating unit + English genre chips).
class SeriesDetailScreen extends StatefulWidget {
  final SeriesItem series;
  final PlaylistSource source;
  final StreamFormat format;
  final FavoritesRepository favorites;
  final RatingsService? ratings;
  final ResumeStore? resumeStore;

  const SeriesDetailScreen({
    super.key,
    required this.series,
    required this.source,
    this.format = StreamFormat.auto,
    required this.favorites,
    this.ratings,
    this.resumeStore,
  });

  @override
  State<SeriesDetailScreen> createState() => _SeriesDetailScreenState();
}

class _SeriesDetailScreenState extends State<SeriesDetailScreen> {
  final _service = XtreamService();
  List<Episode>? _episodes;
  int _season = 1;
  bool _loadingEpisodes = false;
  String? _episodesError;
  bool _isFav = false;
  ResumeEntry? _resume;

  /// v3.1.0 — download state: completed/active queue keys, and
  /// the multi-select set for "تنزيل المحدد".
  Set<String> _downloadedKeys = {};
  Set<String> _activeKeys = {};
  bool _selectMode = false;
  final Set<Episode> _selected = {};

  /// Merged panel + OMDb detail (v3.0.3 item 6): plot, genres,
  /// rating, runtime — panel first, OMDb as fallback.
  OmdbTitle? _details;

  String get _itemId =>
      (widget.series.seriesId?.isNotEmpty ?? false)
          ? widget.series.seriesId!
          : 'name|${widget.series.name}';

  /// v3.1.0 — queue key for an episode.
  String _mediaKey(Episode ep) {
    if (ep.episodeId > 0) return 'episode:${ep.episodeId}';
    final seriesId = widget.series.seriesId ?? widget.series.name;
    return 'episode:$seriesId:${ep.season}:${ep.episode}';
  }

  /// Refreshes the downloaded/active badges from the queue.
  Future<void> _refreshDownloads() async {
    final items = await DownloadChannel.queue();
    if (!mounted) return;
    setState(() {
      _downloadedKeys = {
        for (final i in items)
          if (i.kind == 'episode' && i.isCompleted) i.mediaKey,
      };
      _activeKeys = {
        for (final i in items)
          if (i.kind == 'episode' &&
              i.status != DownloadStatus.completed)
            i.mediaKey,
      };
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.series.episodes.isNotEmpty) {
      _episodes = widget.series.episodes;
      _season = widget.series.seasons.first;
      // Episodes already carried (M3U path): _loadEpisodes never
      // runs, so fetch the detail here instead.
      _loadDetails();
      _refreshDownloads();
    } else {
      _loadEpisodes();
    }
    _loadFavAndResume();
  }

  /// Panel detail (v3.0.3 item 6): for Xtream series with a panel
  /// id, the ratings service fetches the merged panel + OMDb
  /// detail (one get_series_info call, which also serves the
  /// episodes — see [_loadEpisodes], which awaits this first).
  /// For the M3U path (or no ratings service), title-only
  /// (OMDb only), as the movie screen does.
  Future<void> _loadDetails() async {
    final ratings = widget.ratings;
    if (ratings == null) return;
    final panelId =
        (widget.series.seriesId?.isNotEmpty ?? false)
            ? widget.series.seriesId
            : null;
    final details = (widget.source is XtreamAccount && panelId != null)
        ? await ratings.detailsFor(
            title: widget.series.name,
            kind: 'series',
            itemId: panelId,
            seriesItem: widget.series,
          )
        : await ratings.detailsFor(title: widget.series.name);
    if (!mounted) return;
    setState(() => _details = details);
  }

  Future<void> _loadFavAndResume() async {
    final fav = await widget.favorites.isFavorite('series', _itemId);
    final resume =
        await widget.resumeStore?.forItem('series', _itemId);
    if (!mounted) return;
    setState(() {
      _isFav = fav;
      _resume = resume;
    });
  }

  Future<void> _toggleFav() async {
    final now = await widget.favorites.toggle(
      FavoriteItem(
        kind: 'series',
        itemId: _itemId,
        name: widget.series.name,
        cover: widget.series.logo,
        rating: widget.series.rating,
        added: widget.series.added,
        url: '',
        categoryId: widget.series.categoryId,
        addedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (mounted) setState(() => _isFav = now);
  }

  /// Plays one episode, resuming from the saved position when this
  /// is the episode the user stopped on, and saving the position
  /// as it plays (VOD only — never live).
  void _playEpisode(Episode ep) {
    final resume = _resume;
    final isResumedEpisode = resume != null &&
        resume.episodeId == ep.episodeId &&
        resume.episodeId != 0;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          item: ep.toPlayableItem(),
          source: widget.source,
          format: widget.format,
          startPosition: isResumedEpisode
              ? Duration(milliseconds: resume.positionMs)
              : Duration.zero,
          onPosition: (position, duration) {
            unawaited(
              widget.resumeStore?.save(
                ResumeEntry(
                  kind: 'series',
                  itemId: _itemId,
                  name: widget.series.name,
                  cover: widget.series.logo,
                  rating: widget.series.rating,
                  added: widget.series.added,
                  url: ep.url,
                  season: ep.season,
                  episode: ep.episode,
                  episodeId: ep.episodeId,
                  positionMs: position.inMilliseconds,
                  durationMs: duration.inMilliseconds,
                  updatedAtMs: DateTime.now().millisecondsSinceEpoch,
                ),
              ),
            );
          },
        ),
      ),
    ).then((_) => _loadFavAndResume());
  }

  // ---------------------------------------------------------------
  // Downloads (v3.1.0): single episode, whole season, multi-select.
  // ---------------------------------------------------------------

  void _openDownloads() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DownloadsScreen(
          source: widget.source,
          format: widget.format,
        ),
      ),
    ).then((_) => _refreshDownloads());
  }

  Future<void> _playLocalEpisode(Episode ep) async {
    final item = await DownloadChannel.findCompleted(_mediaKey(ep));
    final uri = item?.localUri;
    if (uri == null || !mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          item: PlayableItem(
            name: ep.name,
            url: uri,
            kind: PlayableKind.episode,
          ),
          source: widget.source,
          format: widget.format,
          localUri: uri,
        ),
      ),
    );
  }

  /// v3.1.1: returns the full enqueue result so callers can tell
  /// "not added" (with the real native error) apart from "added
  /// but the service could not start" (battery guidance).
  Future<EnqueueResult> _enqueueEpisode(Episode ep) async {
    if (!isDownloadableUrl(ep.url)) {
      return const EnqueueResult(
        serviceStarted: true,
        error: 'URL غير قابل للتحميل',
      );
    }
    return DownloadChannel.enqueue(
      mediaKey: _mediaKey(ep),
      kind: 'episode',
      title: '${widget.series.name} — ${ep.name}',
      fileName: seriesFileName(
        widget.series.name,
        ep.season,
        ep.episode,
        extensionFromUrl(ep.url),
      ),
      url: ep.url,
      seriesTitle: widget.series.name,
      season: ep.season,
      episode: ep.episode,
    );
  }

  /// Download icon on one episode: downloaded → play local;
  /// active → open the queue; otherwise enqueue it.
  Future<void> _onEpisodeDownloadTap(Episode ep) async {
    final key = _mediaKey(ep);
    if (_downloadedKeys.contains(key)) {
      _playLocalEpisode(ep);
      return;
    }
    if (_activeKeys.contains(key)) {
      _openDownloads();
      return;
    }
    // v3.1.3 — ask for the notification permission so the download
    // notification can appear; never blocks the enqueue below.
    await requestDownloadNotificationPermission();
    if (!mounted) return;
    // v3.1.4 — first-download folder prompt (once, only when no
    // custom folder is set); never blocks the enqueue below.
    await maybeShowDownloadFolderPrompt(context);
    if (!mounted) return;
    final res = await _enqueueEpisode(ep);
    if (!mounted) return;
    if (!res.added) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'تعذّرت إضافة الحلقة'
            '${res.error != null ? ': ${res.error}' : ''}',
          ),
        ),
      );
    } else if (!res.serviceStarted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'أضيفت الحلقة إلى الطابور لكن تعذّر تشغيل خدمة التحميل — استثنِ التطبيق من تحسين البطارية ليبدأ التحميل',
          ),
          action: SnackBarAction(
            label: 'إعدادات البطارية',
            onPressed: () => DownloadChannel.openBatterySettings(),
          ),
        ),
      );
    } else {
      // v3.1.3 — centered dialog instead of the success snackbar.
      showDownloadStartedDialog(context, onGoToDownloads: _openDownloads);
    }
    _refreshDownloads();
  }

  /// Whole current season, skipping already-downloaded/active and
  /// non-downloadable entries (one enqueue per episode, all
  /// sequential in the same queue).
  Future<void> _downloadSeason(List<Episode> seasonEpisodes) async {
    // v3.1.3 — ask once for the notification permission; never
    // blocks the enqueues below.
    await requestDownloadNotificationPermission();
    if (!mounted) return;
    // v3.1.4 — first-download folder prompt (once, only when no
    // custom folder is set); never blocks the enqueues below.
    await maybeShowDownloadFolderPrompt(context);
    if (!mounted) return;
    var added = 0;
    var serviceFailed = false;
    for (final ep in seasonEpisodes) {
      final key = _mediaKey(ep);
      if (_downloadedKeys.contains(key) || _activeKeys.contains(key)) {
        continue;
      }
      final res = await _enqueueEpisode(ep);
      if (res.added) {
        added++;
        if (!res.serviceStarted) serviceFailed = true;
      }
    }
    if (!mounted) return;
    if (added > 0 && serviceFailed) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'أضيف $added حلقة إلى الطابور لكن تعذّر تشغيل خدمة التحميل — استثنِ التطبيق من تحسين البطارية ليبدأ التحميل',
          ),
          action: SnackBarAction(
            label: 'إعدادات البطارية',
            onPressed: () => DownloadChannel.openBatterySettings(),
          ),
        ),
      );
      _refreshDownloads();
      return;
    }
    if (added > 0) {
      // v3.1.3 — centered dialog on a successful add.
      showDownloadStartedDialog(context, onGoToDownloads: _openDownloads);
    } else {
      // No new episodes: not a successful add, so the plain
      // informational snackbar stays (it has no dead action).
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('ما في حلقات جديدة للتحميل بهاد الموسم'),
        ),
      );
    }
    _refreshDownloads();
  }

  /// Selected episodes only (multi-select mode).
  Future<void> _downloadSelected() async {
    // v3.1.3 — ask once for the notification permission; never
    // blocks the enqueues below.
    await requestDownloadNotificationPermission();
    if (!mounted) return;
    // v3.1.4 — first-download folder prompt (once, only when no
    // custom folder is set); never blocks the enqueues below.
    await maybeShowDownloadFolderPrompt(context);
    if (!mounted) return;
    final selected = _selected.toList();
    var added = 0;
    var serviceFailed = false;
    for (final ep in selected) {
      final key = _mediaKey(ep);
      if (_downloadedKeys.contains(key) || _activeKeys.contains(key)) {
        continue;
      }
      final res = await _enqueueEpisode(ep);
      if (res.added) {
        added++;
        if (!res.serviceStarted) serviceFailed = true;
      }
    }
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _selectMode = false;
    });
    if (added > 0 && serviceFailed) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'أضيف $added حلقة إلى الطابور لكن تعذّر تشغيل خدمة التحميل — استثنِ التطبيق من تحسين البطارية ليبدأ التحميل',
          ),
          action: SnackBarAction(
            label: 'إعدادات البطارية',
            onPressed: () => DownloadChannel.openBatterySettings(),
          ),
        ),
      );
      _refreshDownloads();
      return;
    }
    if (added > 0) {
      // v3.1.3 — centered dialog on a successful add.
      showDownloadStartedDialog(context, onGoToDownloads: _openDownloads);
    } else {
      // Nothing newly added: not a successful add, so the plain
      // informational snackbar stays (it has no dead action).
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('الحلقات المحددة محمّلة أو موجودة بالطابور أصلاً'),
        ),
      );
    }
    _refreshDownloads();
  }

  Future<void> _loadEpisodes() async {
    // v3.0.3 item 6: detail FIRST (sequential) so the single
    // get_series_info call serves both detail and episodes —
    // never two concurrent calls.
    await _loadDetails();
    setState(() {
      _loadingEpisodes = true;
      _episodesError = null;
    });
    try {
      final source = widget.source;
      // M3U series already carry their episodes; only Xtream series
      // need a lazy get_series_info fetch.
      final loaded = source is XtreamAccount
          ? await _service.fetchSeriesEpisodes(source, widget.series)
          : widget.series;
      if (!mounted) return;
      setState(() {
        _episodes = loaded.episodes;
        _loadingEpisodes = false;
        if (loaded.episodes.isNotEmpty) {
          _season = loaded.seasons.first;
        }
      });
      _refreshDownloads();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingEpisodes = false;
        final msg = e.toString().replaceFirst('Exception: ', '');
        _episodesError = msg.isEmpty ? 'تعذّر تحميل الحلقات' : msg;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final episodes = _episodes;
    final seasons = <int>{};
    if (episodes != null) {
      for (final e in episodes) {
        seasons.add(e.season);
      }
    }
    final seasonList = seasons.toList()..sort();
    final seasonEpisodes = episodes == null
        ? <Episode>[]
        : episodes.where((e) => e.season == _season).toList()
      ..sort((a, b) {
        final byEp = a.episode.compareTo(b.episode);
        if (byEp != 0) return byEp;
        return a.name.compareTo(b.name);
      });
    // v1.8: dark detail screen (matches the browsing screens).
    return Scaffold(
      backgroundColor: NetColors.background,
      appBar: AppBar(
        backgroundColor: NetColors.background,
        foregroundColor: NetColors.text,
        title: Text(
          widget.series.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        centerTitle: true,
        actions: [
          IconButton(
            onPressed: _toggleFav,
            icon: Icon(
              _isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: _isFav ? NetColors.accent : NetColors.text,
            ),
            tooltip: _isFav ? 'إزالة من المفضلة' : 'إضافة إلى المفضلة',
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: PosterImage(
                    url: widget.series.logo,
                    width: 72,
                    height: 96,
                    fallbackIcon: Icons.tv_rounded,
                    dark: true,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.series.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: NetColors.text,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        widget.series.group,
                        style: const TextStyle(
                          color: NetColors.subtext,
                          fontSize: 13,
                        ),
                      ),
                      // v3.0.3 item 6: merged panel detail passed
                      // in directly — no live OMDb fetch here
                      // (ratings: null), panel rating + runtime
                      // from the detail, panel first / OMDb as
                      // fallback.
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: MetaLine(
                          title: widget.series.name,
                          ratings: null,
                          panelRating:
                              _details?.imdbRating ?? widget.series.rating,
                          duration: _details?.runtime,
                          year: releaseYearFromTitle(widget.series.name),
                        ),
                      ),
                      // v3.0.3 item 6: genre chips — the category
                      // chip first, then the panel genres from the
                      // merged detail (panel first, OMDb fallback).
                      Builder(
                        builder: (context) {
                          final chips = <String>[];
                          final fromCategory =
                              imdbGenreOfItem(widget.series.group);
                          if (fromCategory != null &&
                              fromCategory != 'All') {
                            chips.add(fromCategory);
                          }
                          for (final g
                              in splitPanelGenres(_details?.genre)) {
                            if (!chips.contains(g)) chips.add(g);
                          }
                          if (chips.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final chip in chips)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: NetColors.placeholder,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: NetColors.border,
                                      ),
                                    ),
                                    child: Text(
                                      chip,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: NetColors.subtext,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 4),
                      Text(
                        episodes == null
                            ? '...'
                            : '${episodes.length} حلقة • ${seasonList.length} مواسم',
                        style: const TextStyle(
                          color: NetColors.subtext,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // v3.0.3 item 6: plot from the merged panel detail
          // (panel first, OMDb as fallback), under the header row.
          if (_details?.plot != null && _details!.plot!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                _details!.plot!,
                style: const TextStyle(
                  fontSize: 14.5,
                  height: 1.95,
                  color: Color(0xFFD8D8D8),
                ),
              ),
            ),
          // v3.0: "متابعة" — resumes the right episode + position.
          if (_resume != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.icon(
                    onPressed: () {
                      final eps = _episodes
                          ?.where((e) => e.episodeId == _resume!.episodeId)
                          .toList();
                      if (eps != null && eps.isNotEmpty) {
                        _playEpisode(eps.first);
                      }
                    },
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(
                      'متابعة الحلقة ${_resume!.episode} — من ${formatDurationHHMM(Duration(milliseconds: _resume!.positionMs))}',
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: NetColors.accent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: _resume!.progress,
                      minHeight: 4,
                      backgroundColor: const Color(0xFF2C2C2C),
                      valueColor: AlwaysStoppedAnimation<Color>(
                        NetColors.accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          if (_loadingEpisodes)
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: NetColors.accent),
                    SizedBox(height: 12),
                    Text(
                      'عم حمّل الحلقات...',
                      style: TextStyle(color: NetColors.text),
                    ),
                  ],
                ),
              ),
            )
          else if (_episodesError != null)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.cloud_off_rounded,
                        size: 48,
                        color: Colors.grey.shade600,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _episodesError!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: NetColors.text),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _loadEpisodes,
                        style: FilledButton.styleFrom(
                          backgroundColor: NetColors.accent,
                          foregroundColor: Colors.white,
                        ),
                        child: const Text('إعادة المحاولة'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else ...[
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                children: [
                  for (final s in seasonList)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ChoiceChip(
                        label: Text('الموسم $s'),
                        selected: _season == s,
                        onSelected: (_) => setState(() => _season = s),
                        selectedColor: NetColors.accent,
                        labelStyle: TextStyle(
                          color: _season == s
                              ? Colors.white
                              : NetColors.text,
                          fontWeight: _season == s
                              ? FontWeight.bold
                              : FontWeight.normal,
                        ),
                        backgroundColor: NetColors.surface,
                        side: BorderSide(
                          color: _season == s
                              ? NetColors.accent
                              : NetColors.border,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // v3.1.0 — season download + multi-select toggle.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: seasonEpisodes.isEmpty
                          ? null
                          : () => _downloadSeason(seasonEpisodes),
                      icon: const Icon(Icons.download_rounded, size: 19),
                      label: const Text('تنزيل الموسم كامل'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: NetColors.text,
                        side: const BorderSide(color: NetColors.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: seasonEpisodes.isEmpty
                          ? null
                          : () => setState(() {
                                _selectMode = !_selectMode;
                                if (!_selectMode) _selected.clear();
                              }),
                      icon: Icon(
                        _selectMode
                            ? Icons.close_rounded
                            : Icons.checklist_rounded,
                        size: 19,
                      ),
                      label: Text(
                        _selectMode ? 'إلغاء الاختيار' : 'اختيار حلقات',
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _selectMode
                            ? NetColors.accent
                            : NetColors.text,
                        side: BorderSide(
                          color: _selectMode
                              ? NetColors.accent
                              : NetColors.border,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: seasonEpisodes.isEmpty
                  ? const Center(
                      child: Text(
                        'ما في حلقات بهاد الموسم',
                        style: TextStyle(color: NetColors.subtext),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      itemCount: seasonEpisodes.length,
                      itemBuilder: (context, index) {
                        final ep = seasonEpisodes[index];
                        final key = _mediaKey(ep);
                        final isDownloaded =
                            _downloadedKeys.contains(key);
                        final isActive = _activeKeys.contains(key);
                        final isSelected = _selected.contains(ep);
                        return Card(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          elevation: 0,
                          color: isSelected
                              ? NetColors.accent.withValues(alpha: 0.12)
                              : NetColors.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                              color: isSelected
                                  ? NetColors.accent
                                  : NetColors.border,
                            ),
                          ),
                          child: ListTile(
                            leading: _selectMode
                                ? Checkbox(
                                    value: isSelected,
                                    activeColor: NetColors.accent,
                                    onChanged: (_) => setState(() {
                                      if (isSelected) {
                                        _selected.remove(ep);
                                      } else {
                                        _selected.add(ep);
                                      }
                                    }),
                                  )
                                : CircleAvatar(
                                    backgroundColor: NetColors.placeholder,
                                    child: Text(
                                      ep.episode > 0 ? '${ep.episode}' : '•',
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                            title: Text(
                              ep.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                color: NetColors.text,
                              ),
                            ),
                            subtitle: Text(
                              'الموسم ${ep.season}',
                              style: const TextStyle(
                                color: NetColors.subtext,
                                fontSize: 12,
                              ),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: Icon(
                                    isDownloaded
                                        ? Icons.download_done_rounded
                                        : isActive
                                            ? Icons.downloading_rounded
                                            : Icons.download_rounded,
                                    color: isDownloaded
                                        ? Colors.lightGreen
                                        : Colors.white70,
                                    size: 24,
                                  ),
                                  onPressed: () =>
                                      _onEpisodeDownloadTap(ep),
                                  tooltip: isDownloaded
                                      ? 'تشغيل النسخة المحمّلة'
                                      : 'تحميل الحلقة',
                                ),
                                Icon(
                                  Icons.play_circle_fill_rounded,
                                  color: NetColors.accent,
                                  size: 30,
                                ),
                              ],
                            ),
                            onTap: () {
                              if (_selectMode) {
                                setState(() {
                                  if (isSelected) {
                                    _selected.remove(ep);
                                  } else {
                                    _selected.add(ep);
                                  }
                                });
                              } else {
                                _playEpisode(ep);
                              }
                            },
                          ),
                        );
                      },
                    ),
            ),
            // v3.1.0 — multi-select action bar.
            if (_selectMode && _selected.isNotEmpty)
              Container(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                decoration: const BoxDecoration(
                  border: Border(
                    top: BorderSide(color: NetColors.border),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _downloadSelected,
                        icon: const Icon(Icons.download_rounded),
                        label: Text(
                          'تنزيل ${_selected.length} حلقة',
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: NetColors.accent,
                          foregroundColor: Colors.white,
                          padding:
                              const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () => setState(() {
                        _selected.clear();
                        _selectMode = false;
                      }),
                      child: const Text('إلغاء'),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
