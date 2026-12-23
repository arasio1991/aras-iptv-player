import 'curated.dart';

/// Hero carousel selection (v3.0) — pure functions, unit-tested.
///
/// The home hero is a carousel of 10 movies/series, refreshed DAILY:
/// each day's 10 come from the top-rated + recently-added + trending
/// pool. A title may carry over from yesterday if it is still
/// new/trending that day (overlap is allowed, never a forced full
/// replacement) — so selection is a deterministic daily ROTATION
/// over the merged pool, not a random shuffle: the same day always
/// shows the same 10, the next day shifts by one.
///
/// The pool itself is built from the DB (see [AppDatabase.heroPool]):
/// top-rated (30) + newest-by-year (30) + trending (30), merged in
/// that priority order, de-duplicated. The pool is the source of
/// truth for "top-rated + recently-added + trending"; this file only
/// picks which 10 of the pool show today.

/// Max hero cards per day (user decision, design round 1).
const int heroCount = 10;

/// De-duplicates a merged pool, keeping the FIRST occurrence (so
/// top-rated wins over newest/trending when an item is in several
/// lists). Identity is kind + id (stream id for movies, series id
/// for series); items with no id (0) fall back to kind + name.
List<CuratedEntry> dedupeHeroPool(List<CuratedEntry> pool) {
  final seen = <String>{};
  final out = <CuratedEntry>[];
  for (final e in pool) {
    final id = e.isSeries
        ? (e.series?.seriesId ?? '')
        : (e.movie?.streamId.toString() ?? '');
    final key = id.isEmpty || id == '0'
        ? '${e.isSeries ? 's' : 'm'}|${e.name}'
        : '${e.isSeries ? 's' : 'm'}|$id';
    if (seen.add(key)) out.add(e);
  }
  return out;
}

/// Picks today's 10 from the de-duplicated pool: rotate the pool by
/// the day-of-year so each day starts one item later, then take 10
/// wrapping around the end. Deterministic per day; overlap with
/// yesterday is the norm (9 of 10 carry over when the pool is
/// unchanged), never a forced full replacement.
List<CuratedEntry> selectHeroCarousel(
  List<CuratedEntry> pool,
  DateTime day, {
  int count = heroCount,
}) {
  final deduped = dedupeHeroPool(pool);
  if (deduped.isEmpty) return const [];
  if (deduped.length <= count) return deduped;
  final dayOfYear =
      day.difference(DateTime(day.year, 1, 1)).inDays;
  final start = dayOfYear % deduped.length;
  final out = <CuratedEntry>[];
  for (var i = 0; i < count; i++) {
    out.add(deduped[(start + i) % deduped.length]);
  }
  return out;
}

/// "NEW" badge (design round 1): an item counts as recently added
/// when the panel's `added` timestamp is within the last 14 days.
/// `added` is a unix timestamp in seconds; 0 = unknown = not new.
bool isRecentlyAdded(int addedSeconds, DateTime now) {
  if (addedSeconds <= 0) return false;
  final added =
      DateTime.fromMillisecondsSinceEpoch(addedSeconds * 1000);
  return now.difference(added).inDays < 14;
}
