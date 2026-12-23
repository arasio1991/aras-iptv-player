import 'dart:async';

import 'package:flutter/material.dart';

import '../curated.dart';
import '../db_library.dart';
import '../favorites.dart';
import '../filters.dart';
import '../hero.dart';
import '../models.dart';
import '../netflix_theme.dart';
import '../tv_keys.dart';
import '../widgets/poster.dart';
import '../xtream_service.dart';
import 'tv_widgets.dart';

/// TV versions of the six home tabs (v3.0.5).
///
/// Same data layer as the phone tabs (SQLite DB / LazyLibrary),
/// same order, same features — only the layout and interaction are
/// TV-shaped: 10-foot sizes, full D-pad focus, no bottom nav, no
/// touch gestures. Detail screens, Settings and Continue Watching
/// are REUSED unchanged (pushed as routes by the shell).
///
/// Left-edge rule (RTL): in a full grid row the physically leftmost
/// card is `index % columns == columns - 1`; in a partial last row
/// it is the last item; in a horizontal rail it is the last item.
/// Those cards get [onLeftEdge] so D-pad-LEFT opens the drawer.

// ---------------------------------------------------------------------------
// Home: hero banner + curated rails.
// ---------------------------------------------------------------------------

class TvHomeTab extends StatefulWidget {
  final LazyLibrary? library;
  final DbLibrary? dbLibrary;
  final ValueChanged<Movie> onOpenMovie;
  final ValueChanged<SeriesItem> onOpenSeries;
  final VoidCallback onLeftEdge;

  const TvHomeTab({
    super.key,
    this.library,
    this.dbLibrary,
    required this.onOpenMovie,
    required this.onOpenSeries,
    required this.onLeftEdge,
  });

  @override
  State<TvHomeTab> createState() => _TvHomeTabState();
}

class _TvHomeTabState extends State<TvHomeTab> {
  List<CuratedEntry> _hero = [];
  List<CuratedRail> _rails = [];
  String _railsSignature = '';

  @override
  void initState() {
    super.initState();
    _loadHome();
    widget.dbLibrary?.addListener(_onDbChanged);
    widget.library?.addListener(_onDbChanged);
  }

  @override
  void dispose() {
    widget.dbLibrary?.removeListener(_onDbChanged);
    widget.library?.removeListener(_onDbChanged);
    super.dispose();
  }

  void _onDbChanged() {
    final db = widget.dbLibrary;
    if (db != null) {
      final sig =
          db.rails.map((r) => '${r.title}:${r.entries.length}').join('|');
      if (sig != _railsSignature) _loadHome();
    } else {
      _loadHome();
    }
  }

  Future<void> _loadHome() async {
    final db = widget.dbLibrary;
    if (db != null) {
      final pool = await db.db.heroPool();
      final movies = pool.where((e) => !e.isSeries).toList();
      final hero = selectHeroCarousel(movies, DateTime.now());
      if (!mounted) return;
      setState(() {
        _hero = hero;
        _rails = db.rails;
        _railsSignature =
            db.rails.map((r) => '${r.title}:${r.entries.length}').join('|');
      });
      return;
    }
    final lib = widget.library;
    if (lib == null) return;
    final movies = <Movie>[
      for (final c in lib.vodCategories) ...c.movies,
    ];
    final series = <SeriesItem>[
      for (final c in lib.seriesCategories) ...c.series,
    ];
    final rails = buildCuratedRails(movies, series);
    final hero = selectHeroCarousel(
      [for (final m in movies) CuratedEntry.movie(m)],
      DateTime.now(),
    );
    if (!mounted) return;
    setState(() {
      _hero = hero;
      _rails = rails;
    });
  }

  void _openEntry(CuratedEntry entry) {
    if (entry.isSeries) {
      widget.onOpenSeries(entry.series!);
    } else {
      widget.onOpenMovie(entry.movie!);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(48, 88, 48, 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_hero.isNotEmpty) _heroBanner(_hero.first),
          if (_hero.isNotEmpty) const SizedBox(height: 44),
          for (final rail in _rails) ...[
            _railTitle(rail.title),
            const SizedBox(height: 16),
            SizedBox(
              height: 340,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: rail.entries.length,
                itemBuilder: (context, i) {
                  final entry = rail.entries[i];
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: 18),
                    child: TvPosterCard(
                      name: entry.name,
                      posterUrl: entry.posterUrl,
                      panelRating: entry.rating,
                      year: releaseYearFromTitle(entry.name),
                      width: 176,
                      autofocus: _hero.isEmpty && i == 0,
                      onLeftEdge:
                          i == rail.entries.length - 1 ? widget.onLeftEdge : null,
                      onTap: () => _openEntry(entry),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 36),
          ],
          if (_hero.isEmpty && _rails.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 120),
              child: Center(
                child: Text(
                  'لا توجد أفلام أو مسلسلات بعد — بانتظار المزامنة',
                  style: TextStyle(fontSize: 22, color: NetColors.subtext),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _railTitle(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 28,
        fontWeight: FontWeight.w800,
        color: NetColors.text,
      ),
    );
  }

  Widget _heroBanner(CuratedEntry entry) {
    final parts = <String>[];
    if (entry.rating > 0) parts.add('★ ${entry.rating.toStringAsFixed(1)}');
    final year = releaseYearFromTitle(entry.name);
    if (year > 0) parts.add('$year');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PosterImage(
          url: entry.posterUrl,
          width: 220,
          height: 330,
          fallbackIcon: Icons.movie_rounded,
          dark: true,
        ),
        const SizedBox(width: 36),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              Text(
                entry.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 44,
                  fontWeight: FontWeight.w900,
                  color: NetColors.text,
                ),
              ),
              if (parts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    parts.join(' • '),
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w600,
                      color: NetColors.subtext,
                    ),
                  ),
                ),
              const SizedBox(height: 28),
              TvFocusItem(
                onTap: () => _openEntry(entry),
                onLeftEdge: widget.onLeftEdge,
                autofocus: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 14,
                ),
                borderRadius: 28,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.play_arrow_rounded,
                      color: NetColors.text,
                      size: 30,
                    ),
                    SizedBox(width: 8),
                    Text(
                      'تشغيل',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: NetColors.text,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Movies / Series grid with the same filters as the phone tabs
// (search + category + genre + year + rating), applied through the
// same [tabFilterMatches] helper. Categories filter the grid in
// place (no separate category screen on TV).
// ---------------------------------------------------------------------------

class _TvGridItem {
  final String name;
  final String posterUrl;
  final double rating;
  final String group;
  final String genre;
  final Movie? movie;
  final SeriesItem? series;

  _TvGridItem.movie(this.movie)
      : name = movie!.name,
        posterUrl = movie.logo,
        rating = movie.rating,
        group = movie.group,
        genre = movie.genre,
        series = null;

  _TvGridItem.series(this.series)
      : name = series!.name,
        posterUrl = series.logo,
        rating = series.rating,
        group = series.group,
        genre = series.genre,
        movie = null;
}

class TvGridTab extends StatefulWidget {
  final LazyLibrary? library;
  final DbLibrary? dbLibrary;
  final bool isSeries;
  final ValueChanged<Movie> onOpenMovie;
  final ValueChanged<SeriesItem> onOpenSeries;
  final List<int> allYears;
  final VoidCallback onLeftEdge;

  const TvGridTab({
    super.key,
    this.library,
    this.dbLibrary,
    required this.isSeries,
    required this.onOpenMovie,
    required this.onOpenSeries,
    this.allYears = const [],
    required this.onLeftEdge,
  });

  @override
  State<TvGridTab> createState() => _TvGridTabState();
}

class _TvGridTabState extends State<TvGridTab> {
  final _searchCtrl = TextEditingController();
  TabFilter _filter = const TabFilter();
  String _category = 'All';
  List<_TvGridItem> _all = [];

  /// v3.0.6 (B2/B3) — DB-path results: the SQL full-DB filter
  /// output for [_filter] (+ [_category] applied in Dart). M3U
  /// keeps using [_all] + in-memory [_filtered].
  List<_TvGridItem> _dbItems = [];
  int _filterSeq = 0;
  Timer? _debounce;

  bool _loading = true;
  int _lastSeenTotal = 0;

  @override
  void initState() {
    super.initState();
    _loadAll();
    widget.library?.addListener(_loadAll);
    final db = widget.dbLibrary;
    if (db != null) {
      _lastSeenTotal =
          widget.isSeries ? db.totalSeries : db.totalMovies;
      db.addListener(_onDbTotalsChanged);
    }
  }

  void _onDbTotalsChanged() {
    final total = widget.dbLibrary == null
        ? 0
        : widget.isSeries
            ? widget.dbLibrary!.totalSeries
            : widget.dbLibrary!.totalMovies;
    if (total != _lastSeenTotal) {
      _lastSeenTotal = total;
      _loadAll();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _debounce?.cancel();
    widget.library?.removeListener(_loadAll);
    widget.dbLibrary?.removeListener(_onDbTotalsChanged);
    super.dispose();
  }

  Future<void> _loadAll() async {
    final db = widget.dbLibrary;
    if (db != null) {
      // v3.0.6 (B2/B3) — DB path: the grid IS the filter query
      // over the whole table (no 500-cap). The totals listener
      // re-runs it when a sync lands new rows.
      await _reloadFiltered();
      return;
    }
    final lib = widget.library!;
    final items = widget.isSeries
        ? [
            for (final c in lib.seriesCategories)
              ...c.series.map(_TvGridItem.series),
          ]
        : [
            for (final c in lib.vodCategories)
              ...c.movies.map(_TvGridItem.movie),
          ];
    if (!mounted) return;
    setState(() {
      _all = items;
      _loading = false;
    });
  }

  /// v3.0.6 (B2/B3) — runs [DbLibrary.filterVods]/[filterSeries]
  /// for the current filter, then applies the category chip in
  /// Dart (category names are not a SQL filter input — the chips
  /// come from the category list, and the grid compares the
  /// item's group name). Out-of-order completions are dropped.
  Future<void> _reloadFiltered() async {
    final db = widget.dbLibrary;
    if (db == null) return;
    final seq = ++_filterSeq;
    final filter = _filter;
    final category = _category;
    final items = widget.isSeries
        ? (await db.filterSeries(filter)).map(_TvGridItem.series).toList()
        : (await db.filterVods(filter)).map(_TvGridItem.movie).toList();
    if (!mounted || seq != _filterSeq) return;
    setState(() {
      _dbItems = category == 'All'
          ? items
          : items.where((i) => i.group == category).toList();
      _loading = false;
    });
  }

  /// v3.0.6 (B2/B3) — filter change. M3U: plain setState
  /// (in-memory [_filtered] re-evaluates). DB: text edits are
  /// debounced 250 ms; chip taps re-query immediately.
  void _updateFilter(TabFilter f, {bool debounce = false}) {
    final db = widget.dbLibrary;
    if (db == null) {
      setState(() => _filter = f);
      return;
    }
    _debounce?.cancel();
    setState(() => _filter = f);
    if (debounce) {
      _debounce = Timer(
        const Duration(milliseconds: 250),
        _reloadFiltered,
      );
    } else {
      _reloadFiltered();
    }
  }

  /// v3.0.6 (B2/B3) — category-chip change (same reload rules as
  /// [_updateFilter], never debounced — it is a tap, not typing).
  void _updateCategory(String c) {
    final db = widget.dbLibrary;
    if (db == null) {
      setState(() => _category = c);
      return;
    }
    _debounce?.cancel();
    setState(() => _category = c);
    _reloadFiltered();
  }

  List<_TvGridItem> get _filtered {
    if (widget.dbLibrary != null) return _dbItems;
    return _all.where((item) {
      if (_category != 'All' && item.group != _category) return false;
      return tabFilterMatches(
        _filter,
        name: item.name,
        group: item.group,
        panelRating: item.rating,
        genre: item.genre,
      );
    }).toList();
  }

  /// v3.0.6 (B2/B3) — honest total for the count line: the DB
  /// total on Xtream (the old code showed `_all.length`, i.e. the
  /// 500-cap, as the total — the same misleading count as the
  /// phone tabs). M3U keeps the loaded-list length.
  String get _totalText {
    final db = widget.dbLibrary;
    if (db == null) return '${_all.length}';
    return '${widget.isSeries ? db.totalSeries : db.totalMovies}';
  }

  List<String> get _categories {
    final names = <String>{};
    final db = widget.dbLibrary;
    if (db != null) {
      for (final c in widget.isSeries
          ? db.seriesCategories
          : db.vodCategories) {
        names.add(c.name);
      }
    } else {
      final lib = widget.library;
      if (lib != null) {
        for (final c in widget.isSeries
            ? lib.seriesCategories
            : lib.vodCategories) {
          names.add(c.category.name);
        }
      }
    }
    return names.toList();
  }

  List<int> get _years {
    if (widget.allYears.isNotEmpty) return widget.allYears;
    // v3.0.6 — DB path: _all stays empty (results live in
    // _dbItems); with an empty filter _dbItems IS the full catalog,
    // so this fallback still yields full-DB years.
    return distinctYears(_filtered.map((i) => i.name));
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.isSeries ? 'المسلسلات' : 'الأفلام';
    final filtered = _filtered;
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = tvGridColumns(constraints.maxWidth);
        final cardWidth =
            (constraints.maxWidth - 96 - (columns - 1) * 16) / columns;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(48, 88, 48, 0),
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.w900,
                  color: NetColors.text,
                ),
              ),
            ),
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 48),
              child: TextField(
                controller: _searchCtrl,
                onChanged: (q) => _updateFilter(
                  _filter.copyWith(query: q),
                  debounce: true,
                ),
                style: const TextStyle(fontSize: 22, color: NetColors.text),
                decoration: const InputDecoration(
                  hintText: 'ابحث بالاسم...',
                  hintStyle: TextStyle(
                    fontSize: 20,
                    color: NetColors.subtext,
                  ),
                  filled: true,
                  fillColor: NetColors.surface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(16)),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 18,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            _chipRow(
              label: 'التصنيف',
              chips: ['الكل', ..._categories],
              selected: _category == 'All' ? 'الكل' : _category,
              onSelect: (v) =>
                  _updateCategory(v == 'الكل' ? 'All' : v),
            ),
            _chipRow(
              label: 'النوع',
              chips: ['الكل', ...imdbGenres],
              selected: _filter.genre == 'All' ? 'الكل' : _filter.genre,
              onSelect: (v) => _updateFilter(_filter.copyWith(
                genre: v == 'الكل' ? 'All' : v,
              )),
            ),
            _chipRow(
              label: 'السنة',
              chips: [
                'الكل',
                for (final y in _years) '$y',
              ],
              selected: _filter.year == 0 ? 'الكل' : '${_filter.year}',
              onSelect: (v) => _updateFilter(_filter.copyWith(
                year: v == 'الكل' ? 0 : int.tryParse(v) ?? 0,
              )),
            ),
            _chipRow(
              label: 'التقييم',
              chips: const ['الكل', '★ 9+', '★ 8+', '★ 7+'],
              selected: ratingFilterLabel(_filter.rating),
              onSelect: (v) => _updateFilter(_filter.copyWith(
                rating: v == 'الكل'
                    ? RatingFilter.all
                    : v == '★ 9+'
                        ? RatingFilter.ninePlus
                        : v == '★ 8+'
                            ? RatingFilter.eightPlus
                            : RatingFilter.sevenPlus,
              )),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(48, 8, 48, 12),
              child: Text(
                _loading
                    ? 'عم نحمل...'
                    : '${filtered.length} من $_totalText ${widget.isSeries ? 'مسلسل' : 'فيلم'}',
                style: const TextStyle(
                  fontSize: 18,
                  color: NetColors.subtext,
                ),
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : filtered.isEmpty
                      ? const Center(
                          child: Text(
                            'لا نتائج مطابقة',
                            style: TextStyle(
                              fontSize: 22,
                              color: NetColors.subtext,
                            ),
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.fromLTRB(48, 4, 48, 48),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: columns,
                            childAspectRatio: cardWidth / (cardWidth * 1.5 + 70),
                            crossAxisSpacing: 16,
                            mainAxisSpacing: 20,
                          ),
                          itemCount: filtered.length,
                          itemBuilder: (context, i) {
                            final item = filtered[i];
                            final isLeftEdge = i % columns == columns - 1 ||
                                i == filtered.length - 1;
                            return TvPosterCard(
                              name: item.name,
                              posterUrl: item.posterUrl,
                              panelRating: item.rating,
                              year: releaseYearFromTitle(item.name),
                              width: cardWidth - 12,
                              autofocus: i == 0,
                              onLeftEdge:
                                  isLeftEdge ? widget.onLeftEdge : null,
                              onTap: () {
                                if (item.movie != null) {
                                  widget.onOpenMovie(item.movie!);
                                } else {
                                  widget.onOpenSeries(item.series!);
                                }
                              },
                            );
                          },
                        ),
            ),
          ],
        );
      },
    );
  }

  Widget _chipRow({
    required String label,
    required List<String> chips,
    required String selected,
    required ValueChanged<String> onSelect,
  }) {
    if (chips.length <= 1) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SizedBox(
        height: 58,
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 48, end: 14),
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: NetColors.subtext,
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: chips.length,
                itemBuilder: (context, i) {
                  final chip = chips[i];
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: 10),
                    child: TvChip(
                      label: chip,
                      selected: chip == selected,
                      onTap: () => onSelect(chip),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Comprehensive search (movies + series, NO channels) — the screen all
// three search shortcuts open: sidebar item, long-press Menu, GUIDE.
// ---------------------------------------------------------------------------

class TvSearchTab extends StatefulWidget {
  final LazyLibrary? library;
  final DbLibrary? dbLibrary;
  final ValueChanged<Movie> onOpenMovie;
  final ValueChanged<SeriesItem> onOpenSeries;
  final VoidCallback onLeftEdge;

  const TvSearchTab({
    super.key,
    this.library,
    this.dbLibrary,
    required this.onOpenMovie,
    required this.onOpenSeries,
    required this.onLeftEdge,
  });

  @override
  State<TvSearchTab> createState() => _TvSearchTabState();
}

class _TvSearchTabState extends State<TvSearchTab> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  String _query = '';
  RatingFilter _rating = RatingFilter.all;
  List<Movie> _movies = [];
  List<SeriesItem> _series = [];
  bool _searching = false;
  int _searchSeq = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () => _run(q));
  }

  Future<void> _run(String q) async {
    final query = q.trim();
    final seq = ++_searchSeq;
    if (query.isEmpty) {
      if (!mounted) return;
      setState(() {
        _query = '';
        _movies = [];
        _series = [];
        _searching = false;
      });
      return;
    }
    setState(() {
      _query = query;
      _searching = true;
    });
    List<Movie> movies;
    List<SeriesItem> series;
    final db = widget.dbLibrary;
    if (db != null) {
      // v3.0.7 — no cap, same as the phone Search tab: the old
      // default 100 truncated broad queries here too (display was
      // already sectioned, so only the SQL cap needed lifting).
      final results = await Future.wait([
        db.searchMovies(query, limit: null),
        db.searchSeries(query, limit: null),
      ]);
      movies = results[0] as List<Movie>;
      series = results[1] as List<SeriesItem>;
    } else {
      final lib = widget.library!;
      movies = lib.searchMovies(query);
      series = lib.searchSeries(query);
    }
    if (!mounted || seq != _searchSeq) return;
    setState(() {
      _movies = movies;
      _series = series;
      _searching = false;
    });
  }

  List<Movie> get _filteredMovies {
    final min = ratingFilterMin(_rating);
    if (min <= 0) return _movies;
    return _movies.where((m) => m.rating >= min).toList();
  }

  List<SeriesItem> get _filteredSeries {
    final min = ratingFilterMin(_rating);
    if (min <= 0) return _series;
    return _series.where((s) => s.rating >= min).toList();
  }

  @override
  Widget build(BuildContext context) {
    final movies = _filteredMovies;
    final series = _filteredSeries;
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = tvGridColumns(constraints.maxWidth);
        final cardWidth =
            (constraints.maxWidth - 96 - (columns - 1) * 16) / columns;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(48, 88, 48, 0),
              child: Text(
                'بحث شامل',
                style: const TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.w900,
                  color: NetColors.text,
                ),
              ),
            ),
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 48),
              child: TextField(
                controller: _searchCtrl,
                onChanged: _onQueryChanged,
                style: const TextStyle(fontSize: 22, color: NetColors.text),
                decoration: const InputDecoration(
                  hintText: 'ابحث باسم فيلم أو مسلسل...',
                  hintStyle: TextStyle(
                    fontSize: 20,
                    color: NetColors.subtext,
                  ),
                  filled: true,
                  fillColor: NetColors.surface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(16)),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 18,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 58,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 48),
                children: [
                  for (final entry in [
                    ('الكل', RatingFilter.all),
                    ('★ 9+', RatingFilter.ninePlus),
                    ('★ 8+', RatingFilter.eightPlus),
                    ('★ 7+', RatingFilter.sevenPlus),
                  ])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 10),
                      child: TvChip(
                        label: entry.$1,
                        selected: _rating == entry.$2,
                        onTap: () => setState(() => _rating = entry.$2),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: _query.isEmpty
                  ? const Center(
                      child: Text(
                        'اكتب اسم فيلم أو مسلسل — النتائج بتظهر هون',
                        style: TextStyle(
                          fontSize: 22,
                          color: NetColors.subtext,
                        ),
                      ),
                    )
                  : _searching
                      ? const Center(child: CircularProgressIndicator())
                      : movies.isEmpty && series.isEmpty
                          ? const Center(
                              child: Text(
                                'لا نتائج مطابقة',
                                style: TextStyle(
                                  fontSize: 22,
                                  color: NetColors.subtext,
                                ),
                              ),
                            )
                          : SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(48, 8, 48, 48),
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.stretch,
                                children: [
                                  if (movies.isNotEmpty) ...[
                                    _sectionTitle('الأفلام (${movies.length})'),
                                    const SizedBox(height: 14),
                                    _resultGrid(
                                      movies.map((m) {
                                        return _TvPosterData(
                                          name: m.name,
                                          posterUrl: m.logo,
                                          rating: m.rating,
                                          year: releaseYearFromTitle(m.name),
                                          onTap: () =>
                                              widget.onOpenMovie(m),
                                        );
                                      }).toList(),
                                      columns,
                                      cardWidth,
                                    ),
                                    const SizedBox(height: 36),
                                  ],
                                  if (series.isNotEmpty) ...[
                                    _sectionTitle(
                                      'المسلسلات (${series.length})',
                                    ),
                                    const SizedBox(height: 14),
                                    _resultGrid(
                                      series.map((s) {
                                        return _TvPosterData(
                                          name: s.name,
                                          posterUrl: s.logo,
                                          rating: s.rating,
                                          year: releaseYearFromTitle(s.name),
                                          onTap: () =>
                                              widget.onOpenSeries(s),
                                        );
                                      }).toList(),
                                      columns,
                                      cardWidth,
                                    ),
                                  ],
                                ],
                              ),
                            ),
            ),
          ],
        );
      },
    );
  }

  Widget _sectionTitle(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 26,
        fontWeight: FontWeight.w800,
        color: NetColors.text,
      ),
    );
  }

  Widget _resultGrid(
    List<_TvPosterData> items,
    int columns,
    double cardWidth,
  ) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        childAspectRatio: cardWidth / (cardWidth * 1.5 + 70),
        crossAxisSpacing: 16,
        mainAxisSpacing: 20,
      ),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        final isLeftEdge =
            i % columns == columns - 1 || i == items.length - 1;
        return TvPosterCard(
          name: item.name,
          posterUrl: item.posterUrl,
          panelRating: item.rating,
          year: item.year,
          width: cardWidth - 12,
          onLeftEdge: isLeftEdge ? widget.onLeftEdge : null,
          onTap: item.onTap,
        );
      },
    );
  }
}

class _TvPosterData {
  final String name;
  final String posterUrl;
  final double rating;
  final int year;
  final VoidCallback onTap;

  const _TvPosterData({
    required this.name,
    required this.posterUrl,
    required this.rating,
    required this.year,
    required this.onTap,
  });
}

// ---------------------------------------------------------------------------
// Live channels: group chips + search + full-width channel rows.
// A channel tap opens the FULL player directly (no mini panel on TV).
// Logos stay static icons (phone v1.6 rule — no logo burst).
// ---------------------------------------------------------------------------

class TvLiveTab extends StatefulWidget {
  final LazyLibrary? library;
  final DbLibrary? dbLibrary;
  final ValueChanged<PlayableItem> onPlay;
  final void Function(Channel, String) onOpenChannelFullscreen;
  final VoidCallback onLeftEdge;

  const TvLiveTab({
    super.key,
    this.library,
    this.dbLibrary,
    required this.onPlay,
    required this.onOpenChannelFullscreen,
    required this.onLeftEdge,
  });

  @override
  State<TvLiveTab> createState() => _TvLiveTabState();
}

class _TvLiveTabState extends State<TvLiveTab> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  String _group = 'All';
  List<Channel> _channels = [];
  bool _loading = true;
  int _lastSeenTotal = 0;

  @override
  void initState() {
    super.initState();
    _load();
    widget.library?.addListener(_load);
    final db = widget.dbLibrary;
    if (db != null) {
      _lastSeenTotal = db.totalChannels;
      db.addListener(_onDbChanged);
    }
  }

  void _onDbChanged() {
    final total = widget.dbLibrary?.totalChannels ?? 0;
    if (total != _lastSeenTotal) {
      _lastSeenTotal = total;
      _load();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    widget.library?.removeListener(_load);
    widget.dbLibrary?.removeListener(_onDbChanged);
    super.dispose();
  }

  Future<void> _load() async {
    final db = widget.dbLibrary;
    List<Channel> channels;
    if (db != null) {
      channels = <Channel>[];
      for (final cat in db.liveCategories) {
        channels.addAll(await db.liveInCategory(cat.id));
      }
    } else {
      channels = [
        for (final c in widget.library!.liveCategories) ...c.channels,
      ];
    }
    if (!mounted) return;
    setState(() {
      _channels = channels;
      _loading = false;
    });
  }

  List<String> get _groups {
    final names = <String>{};
    final db = widget.dbLibrary;
    if (db != null) {
      for (final c in db.liveCategories) {
        names.add(c.name);
      }
    } else {
      final lib = widget.library;
      if (lib != null) {
        for (final c in lib.liveCategories) {
          names.add(c.category.name);
        }
      }
    }
    return names.toList();
  }

  List<Channel> get _filtered {
    final q = _query.trim().toLowerCase();
    return _channels.where((c) {
      if (_group != 'All' && c.group != _group) return false;
      if (q.isNotEmpty && !c.name.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
  }

  Future<void> _play(Channel channel) async {
    final db = widget.dbLibrary;
    if (db != null) {
      final epgId = await db.resolvePanelEpgId(channel);
      if (!mounted) return;
      widget.onOpenChannelFullscreen(channel, epgId);
    } else {
      widget.onPlay(channel.toPlayableItem());
    }
  }

  @override
  Widget build(BuildContext context) {
    final channels = _filtered;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(48, 88, 48, 0),
          child: Text(
            'القنوات',
            style: const TextStyle(
              fontSize: 34,
              fontWeight: FontWeight.w900,
              color: NetColors.text,
            ),
          ),
        ),
        const SizedBox(height: 20),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 48),
          child: TextField(
            controller: _searchCtrl,
            onChanged: (q) => setState(() => _query = q),
            style: const TextStyle(fontSize: 22, color: NetColors.text),
            decoration: const InputDecoration(
              hintText: 'ابحث باسم القناة...',
              hintStyle: TextStyle(
                fontSize: 20,
                color: NetColors.subtext,
              ),
              filled: true,
              fillColor: NetColors.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(16)),
                borderSide: BorderSide.none,
              ),
              contentPadding: EdgeInsets.symmetric(
                horizontal: 22,
                vertical: 18,
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (_groups.isNotEmpty)
          SizedBox(
            height: 58,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 48),
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 10),
                  child: TvChip(
                    label: 'الكل',
                    selected: _group == 'All',
                    onTap: () => setState(() => _group = 'All'),
                  ),
                ),
                for (final group in _groups)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 10),
                    child: TvChip(
                      label: group,
                      selected: _group == group,
                      onTap: () => setState(() => _group = group),
                    ),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(48, 8, 48, 12),
          child: Text(
            _loading ? 'عم نحمل...' : '${channels.length} قناة',
            style: const TextStyle(fontSize: 18, color: NetColors.subtext),
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : channels.isEmpty
                  ? const Center(
                      child: Text(
                        'لا قنوات مطابقة',
                        style: TextStyle(
                          fontSize: 22,
                          color: NetColors.subtext,
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(48, 4, 48, 48),
                      itemCount: channels.length,
                      itemBuilder: (context, i) {
                        final channel = channels[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: TvFocusItem(
                            onTap: () => _play(channel),
                            onLeftEdge: widget.onLeftEdge,
                            autofocus: i == 0,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 14,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 56,
                                  height: 56,
                                  decoration: BoxDecoration(
                                    color: NetColors.surface,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: const Icon(
                                    Icons.remove_red_eye_rounded,
                                    color: NetColors.text,
                                    size: 30,
                                  ),
                                ),
                                const SizedBox(width: 20),
                                Expanded(
                                  child: Text(
                                    channel.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700,
                                      color: NetColors.text,
                                    ),
                                  ),
                                ),
                                if (channel.group.isNotEmpty)
                                  Text(
                                    channel.group,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      color: NetColors.subtext,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Favorites grid (same FavoriteItem → Movie/SeriesItem conversion as
// the phone tab).
// ---------------------------------------------------------------------------

class TvFavoritesTab extends StatelessWidget {
  final FavoritesRepository? favorites;
  final ValueChanged<Movie> onOpenMovie;
  final ValueChanged<SeriesItem> onOpenSeries;
  final VoidCallback onLeftEdge;

  const TvFavoritesTab({
    super.key,
    required this.favorites,
    required this.onOpenMovie,
    required this.onOpenSeries,
    required this.onLeftEdge,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = tvGridColumns(constraints.maxWidth);
        final cardWidth =
            (constraints.maxWidth - 96 - (columns - 1) * 16) / columns;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(48, 88, 48, 0),
              child: Text(
                'المفضلة',
                style: TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.w900,
                  color: NetColors.text,
                ),
              ),
            ),
            const SizedBox(height: 24),
            Expanded(
              child: FutureBuilder<List<FavoriteItem>>(
                future: favorites?.list() ?? Future.value(const []),
                builder: (context, snap) {
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final items = snap.data ?? const <FavoriteItem>[];
                  if (items.isEmpty) {
                    return const Center(
                      child: Text(
                        'لا مفضلة بعد — ضيف أفلام ومسلسلات من شاشات التفاصيل',
                        style: TextStyle(
                          fontSize: 22,
                          color: NetColors.subtext,
                        ),
                      ),
                    );
                  }
                  return GridView.builder(
                    padding: const EdgeInsets.fromLTRB(48, 4, 48, 48),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      childAspectRatio: cardWidth / (cardWidth * 1.5 + 70),
                      crossAxisSpacing: 16,
                      mainAxisSpacing: 20,
                    ),
                    itemCount: items.length,
                    itemBuilder: (context, i) {
                      final f = items[i];
                      final isLeftEdge =
                          i % columns == columns - 1 || i == items.length - 1;
                      return TvPosterCard(
                        name: f.name,
                        posterUrl: f.cover,
                        panelRating: f.rating,
                        year: releaseYearFromTitle(f.name),
                        width: cardWidth - 12,
                        autofocus: i == 0,
                        onLeftEdge: isLeftEdge ? onLeftEdge : null,
                        onTap: () {
                          if (f.kind == 'series') {
                            onOpenSeries(
                              SeriesItem(
                                name: f.name,
                                group: '',
                                logo: f.cover,
                                episodes: const [],
                                seriesId: f.itemId.startsWith('name|')
                                    ? null
                                    : f.itemId,
                                rating: f.rating,
                                added: f.added,
                                categoryId: f.categoryId,
                              ),
                            );
                          } else {
                            onOpenMovie(
                              Movie(
                                name: f.name,
                                group: '',
                                logo: f.cover,
                                url: f.url,
                                rating: f.rating,
                                added: f.added,
                                categoryId: f.categoryId,
                              ),
                            );
                          }
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}
