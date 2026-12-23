import 'models.dart';

/// Curated home rails (v1.8) — pure functions over already-loaded
/// movies/series, unit-tested. NOTHING here fetches anything: rails
/// only show items from categories the user already opened (lazy
/// loading stays), so the home screen is free.
///
/// DATA HONESTY — read before changing labels:
/// - The Xtream API gives each VOD/series item `rating` (0–10, the
///   panel's IMDb-sourced rating) and `added` (unix timestamp). It
///   does NOT give view counts, and there is no Rotten Tomatoes
///   score anywhere in the API.
/// - "الأحدث" sorts by RELEASE YEAR parsed from the title
///   ([releaseYearFromTitle]) desc, tie-break `added` desc (v2.0 —
///   the user asked for newest by year). A title with no detectable
///   year counts as unknown and sinks to the bottom; the year is
///   never invented.
/// - "الأكثر رواجاً" sorts by `rating` desc, tie-break `added`
///   desc — the best available proxy for popularity, NOT a view
///   count. Only shown when at least one item actually has a
///   rating; otherwise the rail would be arbitrary.
/// - "الأعلى تقييماً" is the honest name for the rating-sorted
///   rail. It is NOT labelled "الأكثر مشاهدة" anywhere: sorting by
///   rating and calling it "most watched" would be a lie.
/// - Genre rails classify by the item's server category name
///   ([classifyVodGenre]); unmatched items stay in the plain
///   per-category lists in the Movies/Series tabs.

/// One entry in a curated rail — either a movie or a series.
class CuratedEntry {
  final Movie? movie;
  final SeriesItem? series;

  const CuratedEntry.movie(this.movie) : series = null;
  const CuratedEntry.series(this.series) : movie = null;

  bool get isSeries => series != null;

  String get name => movie?.name ?? series?.name ?? '';

  String get posterUrl => movie?.logo ?? series?.logo ?? '';

  double get rating => movie?.rating ?? series?.rating ?? 0;

  int get added => movie?.added ?? series?.added ?? 0;
}

/// One curated rail: a title and up to 20 entries.
class CuratedRail {
  final String title;
  final List<CuratedEntry> entries;

  const CuratedRail({required this.title, required this.entries});
}

/// Max cards per rail (v1.7 rule — keeps poster downloads in
/// single digits per rail).
const int curatedRailMax = 20;

/// Sorts by rating desc, tie-break by `added` desc. Items without
/// a rating (0) sink to the bottom.
List<CuratedEntry> sortByRating(List<CuratedEntry> entries) {
  final list = List<CuratedEntry>.from(entries);
  list.sort((a, b) {
    final byRating = b.rating.compareTo(a.rating);
    if (byRating != 0) return byRating;
    return b.added.compareTo(a.added);
  });
  return list;
}

/// Sorts by `added` desc (newest first). Items without a date (0)
/// sink to the bottom.
List<CuratedEntry> sortByAdded(List<CuratedEntry> entries) {
  final list = List<CuratedEntry>.from(entries);
  list.sort((a, b) => b.added.compareTo(a.added));
  return list;
}

/// Sorts by RELEASE YEAR desc (v2.0 — the user wants "الأحدث" by
/// release year, not by the server `added` date), tie-break by
/// `added` desc. The year comes from [releaseYearFromTitle] (the
/// API has no year field). Items with no detectable year (0) sink
/// to the bottom, ordered by `added`.
List<CuratedEntry> sortByYear(List<CuratedEntry> entries) {
  final list = List<CuratedEntry>.from(entries);
  list.sort((a, b) {
    final byYear =
        releaseYearFromTitle(b.name).compareTo(releaseYearFromTitle(a.name));
    if (byYear != 0) return byYear;
    return b.added.compareTo(a.added);
  });
  return list;
}

/// Builds the home rails from the loaded movies + series:
/// الأكثر رواجاً، الأعلى تقييماً، الأحدث، then one rail per genre
/// that actually has items (fixed genre order). Rails with no
/// items are omitted entirely. Live channels NEVER appear here —
/// home is movies/series only (v1.8).
List<CuratedRail> buildCuratedRails(
  List<Movie> movies,
  List<SeriesItem> series,
) {
  final all = <CuratedEntry>[
    for (final m in movies) CuratedEntry.movie(m),
    for (final s in series) CuratedEntry.series(s),
  ];
  if (all.isEmpty) return const [];

  final rails = <CuratedRail>[];
  final hasAnyRating = all.any((e) => e.rating > 0);
  final hasAnyAdded = all.any((e) => e.added > 0);

  // الأكثر رواجاً — rating desc + added tie-break (best available
  // popularity proxy; only meaningful when ratings exist).
  if (hasAnyRating) {
    rails.add(CuratedRail(
      title: 'الأكثر رواجاً',
      entries: sortByRating(all).take(curatedRailMax).toList(),
    ));
    // الأعلى تقييماً — same signal, honestly labelled.
    rails.add(CuratedRail(
      title: 'الأعلى تقييماً',
      entries: sortByRating(all)
          .where((e) => e.rating > 0)
          .take(curatedRailMax)
          .toList(),
    ));
  }
  // الأحدث — release year desc, tie-break `added` desc (v2.0).
  if (hasAnyAdded) {
    rails.add(CuratedRail(
      title: 'الأحدث',
      entries: sortByYear(all)
          .where((e) => e.added > 0)
          .take(curatedRailMax)
          .toList(),
    ));
  }
  // Genre rails (fixed order, only genres with items).
  for (final genre in vodGenreRailOrder) {
    final items = all
        .where((e) => classifyVodGenre(
              e.movie?.group ?? e.series?.group ?? '',
            ) ==
            genre)
        .toList();
    if (items.isEmpty) continue;
    rails.add(CuratedRail(
      title: vodGenreLabel(genre),
      entries: sortByRating(items).take(curatedRailMax).toList(),
    ));
  }
  return rails;
}
