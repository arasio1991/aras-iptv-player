import 'models.dart';

/// Grid/search filters (v3.0) — pure functions, unit-tested.
///
/// The Movies/Series tabs have ONE combined filter: live search
/// text + rating chips (★ 9+ / 8+ / 7+) + year select + genre chips.
/// The Search tab adds a type filter (movies/series). Genre chips
/// are the FULL IMDb list in ENGLISH ONLY (23 chips, design round 3);
/// filtering maps each item to an IMDb genre via its server category
/// name ([classifyVodGenre]) — chips whose genre never appears in
/// the data simply match nothing (empty state), exactly like the
/// prototype (several IMDb genres had zero matches in its 25 items).

/// The full IMDb genre list (English only), as shown on the chips.
/// 'All' is the unfiltered state and is always first.
const List<String> imdbGenres = [
  'All',
  'Action',
  'Adventure',
  'Animation',
  'Biography',
  'Comedy',
  'Crime',
  'Documentary',
  'Drama',
  'Family',
  'Fantasy',
  'Film-Noir',
  'History',
  'Horror',
  'Music',
  'Musical',
  'Mystery',
  'Romance',
  'Sci-Fi',
  'Sport',
  'Thriller',
  'War',
  'Western',
];

/// Maps a [VodGenre] (derived from the server category name) to its
/// IMDb chip label. Genres with no IMDb counterpart do not exist —
/// every VodGenre maps to exactly one chip.
String imdbGenreOf(VodGenre genre) => switch (genre) {
      VodGenre.drama => 'Drama',
      VodGenre.action => 'Action',
      VodGenre.comedy => 'Comedy',
      VodGenre.thriller => 'Thriller',
      VodGenre.horror => 'Horror',
      VodGenre.crime => 'Crime',
      VodGenre.romance => 'Romance',
      VodGenre.scifi => 'Sci-Fi',
      VodGenre.documentary => 'Documentary',
      VodGenre.family => 'Family',
      VodGenre.animation => 'Animation',
    };

/// The IMDb chip label for one item, from its server category/group
/// name. Null when the category matches no genre (the item shows
/// only under 'All').
String? imdbGenreOfItem(String groupName) {
  final genre = classifyVodGenre(groupName);
  return genre == null ? null : imdbGenreOf(genre);
}

/// Panel-genre matching (v3.0.3, moved here from panel_detail.dart
/// in v3.0.4 so [tabFilterMatches] can use it without an import
/// cycle — panel_detail.dart imports this file). The helpers are
/// re-exported from panel_detail.dart, so existing call sites and
/// tests keep resolving them there.
///
/// Splits a raw panel genre string ("Action, Thriller" or
/// "كوميديا / رومنسية") on `,`, `/`, `&` or the Arabic comma `،`,
/// trims each part, drops empties, de-dupes preserving order.
List<String> splitPanelGenres(String? raw) {
  if (raw == null) return [];
  final seen = <String>{};
  final out = <String>[];
  for (final part in raw.split(RegExp(r'[,/&،]'))) {
    final g = part.trim();
    if (g.isEmpty) continue;
    if (seen.add(g)) out.add(g);
  }
  return out;
}

/// Strips a string to lowercase letters/digits for comparison
/// ("Science Fiction" → "sciencefiction", "Sci-Fi" → "scifi").
/// Unicode-aware (v3.0.4): Arabic letters are KEPT, so an Arabic
/// panel genre ("أكشن") is not stripped to "" the way the old
/// `[^a-z0-9]` rule did.
String _stripped(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

/// Maps one panel genre string to an [imdbGenres] chip label, or
/// null when it matches no chip. Case-insensitive after stripping
/// all non-alphanumeric characters; "Science Fiction" is aliased
/// to the "Sci-Fi" chip (stripped forms differ: "sciencefiction"
/// vs "scifi"). Arabic panel genres (hydra.st account) map via
/// the alias table below — keys are the STRIPPED forms (spaces
/// removed), e.g. "خيال علمي" → "خيالعلمي".
String? normalizePanelGenre(String raw) {
  final stripped = _stripped(raw);
  if (stripped.isEmpty) return null;
  const aliases = {
    'sciencefiction': 'Sci-Fi',
    // Arabic → IMDb chip (common panel spellings).
    'أكشن': 'Action',
    'دراما': 'Drama',
    'كوميديا': 'Comedy',
    'رعب': 'Horror',
    'رومانسي': 'Romance',
    'رومانسية': 'Romance',
    'رومنسية': 'Romance',
    'خيالعلمي': 'Sci-Fi',
    'جريمة': 'Crime',
    'إثارة': 'Thriller',
    'اثارة': 'Thriller',
    'مغامرات': 'Adventure',
    'تاريخي': 'History',
    'حرب': 'War',
    'موسيقى': 'Music',
    'موسيقي': 'Musical',
    'غموض': 'Mystery',
    'وثائقي': 'Documentary',
    'عائلي': 'Family',
    'رسوممتحركة': 'Animation',
    'رياضة': 'Sport',
    'سيرةذاتية': 'Biography',
    'غربي': 'Western',
    'نوار': 'Film-Noir',
  };
  final alias = aliases[stripped];
  if (alias != null) return alias;
  for (final chip in imdbGenres) {
    if (chip == 'All') continue;
    if (_stripped(chip) == stripped) return chip;
  }
  return null;
}

/// True when any genre in [rawGenre] (split via
/// [splitPanelGenres]) normalizes to [chip].
bool panelGenreMatches(String? rawGenre, String chip) {
  for (final g in splitPanelGenres(rawGenre)) {
    if (normalizePanelGenre(g) == chip) return true;
  }
  return false;
}

/// Rating chip thresholds (★ 9+ / 8+ / 7+). 0 = no rating filter.
enum RatingFilter { all, ninePlus, eightPlus, sevenPlus }

double ratingFilterMin(RatingFilter filter) => switch (filter) {
      RatingFilter.all => 0,
      RatingFilter.ninePlus => 9,
      RatingFilter.eightPlus => 8,
      RatingFilter.sevenPlus => 7,
    };

String ratingFilterLabel(RatingFilter filter) => switch (filter) {
      RatingFilter.all => 'الكل',
      RatingFilter.ninePlus => '★ 9+',
      RatingFilter.eightPlus => '★ 8+',
      RatingFilter.sevenPlus => '★ 7+',
    };

/// One combined filter state for a Movies/Series tab (design round
/// 4): query + rating + year + genre, all applied together.
class TabFilter {
  final String query;
  final RatingFilter rating;
  final int year; // 0 = all years
  final String genre; // 'All' = all genres

  const TabFilter({
    this.query = '',
    this.rating = RatingFilter.all,
    this.year = 0,
    this.genre = 'All',
  });

  bool get isEmpty =>
      query.trim().isEmpty &&
      rating == RatingFilter.all &&
      year == 0 &&
      genre == 'All';

  TabFilter copyWith({
    String? query,
    RatingFilter? rating,
    int? year,
    String? genre,
  }) =>
      TabFilter(
        query: query ?? this.query,
        rating: rating ?? this.rating,
        year: year ?? this.year,
        genre: genre ?? this.genre,
      );
}

/// Genre-chip matching shared by the in-memory path and the SQL
/// filter path (v3.0.6 B2/B3). Panel genre wins when the title has
/// one; the category-name classification is only the fallback for
/// titles whose detail was never fetched (panel genre '').
/// 'All' always matches.
bool genreChipMatches(
  String chip, {
  String panelGenre = '',
  required String group,
}) {
  if (chip == 'All') return true;
  return panelGenre.trim().isNotEmpty
      ? panelGenreMatches(panelGenre, chip)
      : imdbGenreOfItem(group) == chip;
}

/// Applies [TabFilter] to one item. The rating used is the PANEL
/// rating (the OMDb fetch is on-demand for display only — filtering
/// must never trigger a network call per item). Year comes from the
/// title ([releaseYearFromTitle]); genre from the per-title panel
/// genre when known ([genre] — v3.0.4 B1, the real fix for the 11
/// chips the category-name classification could never match:
/// Adventure, Biography, Film-Noir, History, Music, Musical,
/// Mystery, Sport, War, Western), falling back to the category-name
/// classification ([imdbGenreOfItem]) when the panel genre is empty.
bool tabFilterMatches(
  TabFilter filter, {
  required String name,
  required String group,
  required double panelRating,
  String genre = '',
}) {
  if (filter.query.trim().isNotEmpty) {
    final q = filter.query.trim().toLowerCase();
    if (!name.toLowerCase().contains(q)) return false;
  }
  final min = ratingFilterMin(filter.rating);
  if (min > 0 && panelRating < min) return false;
  if (filter.year != 0 && releaseYearFromTitle(name) != filter.year) {
    return false;
  }
  if (filter.genre != 'All') {
    // Panel genre wins when the title has one; the category-name
    // classification is only the fallback for titles whose detail
    // was never fetched (genre '').
    if (!genreChipMatches(filter.genre, panelGenre: genre, group: group)) {
      return false;
    }
  }
  return true;
}

/// Distinct release years present in a list of titles, newest first
/// (for the year `<select>`). Titles with no detectable year are
/// skipped — "كل السنوات" is the unfiltered state.
List<int> distinctYears(Iterable<String> names) {
  final years = <int>{};
  for (final n in names) {
    final y = releaseYearFromTitle(n);
    if (y > 0) years.add(y);
  }
  final list = years.toList()..sort((a, b) => b.compareTo(a));
  return list;
}

/// Search-tab type filter (design round 3): all / movies / series.
enum SearchType { all, movies, series }
