import 'dart:math';

import 'filters.dart';
import 'models.dart';

/// The "any genre" choice in the "ملل" genre sheet (v3.0.3): pick
/// a completely random title, no genre filtering.
const String randomAnyGenre = 'عشوائي';

/// Random ("ملل") picks (v3.0.2) — pure functions, unit-tested.
///
/// The "ملل" button on Home / Movies / Series opens a genre sheet;
/// "فاجئني" then picks ONE random title from that genre in the DB
/// and opens its detail screen. Channels pick a completely random
/// channel with no genre step. Picks are truly random every time:
/// the caller keeps an in-memory session set of recently suggested
/// ids ([pickRandomSession]) and a title is never suggested twice
/// until every other title in the pool has been suggested once.

/// Picks one random item from [items], excluding every id in
/// [recentIds]. Returns null when [items] is empty or when every
/// item is excluded (the caller may clear [recentIds] and retry).
T? pickRandom<T>(
  List<T> items, {
  required Object Function(T) idOf,
  Set<Object> recentIds = const {},
  Random? random,
}) {
  if (items.isEmpty) return null;
  final pool =
      items.where((item) => !recentIds.contains(idOf(item))).toList();
  if (pool.isEmpty) return null;
  final rng = random ?? Random();
  return pool[rng.nextInt(pool.length)];
}

/// Session pick: like [pickRandom], but when the exclusion empties
/// the pool it clears [recentIds] and picks from the full pool —
/// so a title can only repeat after every other title in the
/// genre has been suggested once. The picked id is added to
/// [recentIds]. Returns null only when [items] is empty.
T? pickRandomSession<T>(
  List<T> items, {
  required Object Function(T) idOf,
  required Set<Object> recentIds,
  Random? random,
}) {
  var pick = pickRandom(
    items,
    idOf: idOf,
    recentIds: recentIds,
    random: random,
  );
  if (pick == null && items.isNotEmpty) {
    recentIds.clear();
    pick = pickRandom(items, idOf: idOf, random: random);
  }
  if (pick != null) recentIds.add(idOf(pick));
  return pick;
}

/// Stable dedupe keys: the panel stream/series id when present,
/// the title name otherwise (M3U items carry no panel id).
Object movieKey(Movie movie) =>
    movie.streamId > 0 ? movie.streamId : movie.name;

Object seriesKey(SeriesItem series) =>
    series.seriesId != null && series.seriesId!.isNotEmpty
        ? series.seriesId!
        : series.name;

Object channelKey(Channel channel) =>
    channel.streamId > 0 ? channel.streamId : channel.name;

/// Movies in one IMDb genre (English chip label), classified from
/// the server category name via [imdbGenreOfItem]. Items whose
/// category matches no genre never match a chip.
List<Movie> moviesOfGenre(List<Movie> movies, String genre) => movies
    .where((m) => imdbGenreOfItem(m.group) == genre)
    .toList();

/// Series in one IMDb genre (same rule as [moviesOfGenre]).
List<SeriesItem> seriesOfGenre(List<SeriesItem> series, String genre) =>
    series.where((s) => imdbGenreOfItem(s.group) == genre).toList();

/// Xtream random pick over pre-randomized DB candidates (v3.0.3).
/// [candidates] must already be in random order (from
/// [AppDatabase.randomVods] / `randomSeries` — `ORDER BY RANDOM()`
/// in SQLite), so examining them in order IS random sampling.
///
/// genre == [randomAnyGenre] → the first candidate whose id is not
/// in [recentIds] (added to [recentIds]); null when every candidate
/// was already suggested. Otherwise rejection sampling: examine
/// candidates in order, calling [genreOf] (one cached-or-fetched
/// panel genre lookup each), return the first whose panel genre
/// matches [genre] via [panelGenreMatches]; stop after [maxTries]
/// examined candidates. v3.0.4 (B8/B9): [maxTries] is 40 (8 was too
/// few for rare genres), candidates already suggested are SKIPPED
/// (the old code could return a repeat), and when the pass finds
/// nothing [recentIds] is cleared and the pass retried once —
/// mirroring [pickRandomSession] — so a title can only repeat
/// after every other matching title has been suggested once.
/// Returns null when nothing matches at all.
Future<T?> pickRandomPanelTitle<T>({
  required List<T> candidates,
  required Object Function(T) idOf,
  required String genre,
  required Future<String?> Function(T item) genreOf,
  required Set<Object> recentIds,
  int maxTries = 40,
}) async {
  if (candidates.isEmpty) return null;
  if (genre == randomAnyGenre) {
    for (final item in candidates) {
      final id = idOf(item);
      if (!recentIds.contains(id)) {
        recentIds.add(id);
        return item;
      }
    }
    return null;
  }
  Future<T?> examine() async {
    var examined = 0;
    for (final item in candidates) {
      if (examined >= maxTries) break;
      // Already suggested this session: skip without spending one
      // of the [maxTries] genre lookups on it.
      if (recentIds.contains(idOf(item))) continue;
      examined++;
      final rawGenre = await genreOf(item);
      if (panelGenreMatches(rawGenre, genre)) {
        recentIds.add(idOf(item));
        return item;
      }
    }
    return null;
  }

  var pick = await examine();
  if (pick == null && recentIds.isNotEmpty) {
    // Pool exhausted (every match already suggested): clear and
    // retry once, like [pickRandomSession].
    recentIds.clear();
    pick = await examine();
  }
  return pick;
}
