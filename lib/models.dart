/// IMDb rating, one decimal (e.g. "7.8"). The panel's `rating`
/// field is IMDb-sourced; `rating_5based` is the same score on a
/// 5-point scale. Returns '' when there is no real rating — the UI
/// shows nothing instead of inventing a number (v1.8).
String ratingText(double rating) => rating > 0 ? rating.toStringAsFixed(1) : '';

bool hasRating(double rating) => rating > 0;

/// Release year parsed from a title (v2.0 — the user wants "الأحدث"
/// sorted by RELEASE YEAR, not by the server `added` date; the API
/// has no year field, so the title is the only source).
/// - "(2023)" anywhere in the title wins.
/// - Otherwise a bare 4-digit year at the very end ("Movie 2023").
/// - 0 when no year can be found — such items sink to the bottom of
///   a year sort. Never invented: 0 means "unknown", not a year.
int releaseYearFromTitle(String name) {
  final paren = RegExp(r'\((19|20)\d{2}\)').firstMatch(name);
  if (paren != null) {
    return int.tryParse(name.substring(paren.start + 1, paren.start + 5)) ?? 0;
  }
  final trailing = RegExp(r'\b((?:19|20)\d{2})\s*$').firstMatch(name.trim());
  if (trailing != null) {
    return int.tryParse(trailing.group(1)!) ?? 0;
  }
  return 0;
}

/// VOD/series genres (v1.8): curated home rails are built from the
/// server's category names, NOT from a separate genre feed (the
/// Xtream API has no genre field). [classifyVodGenre] keyword-matches
/// the category name (Arabic + English); categories that match
/// nothing stay in the plain per-category lists in the Movies/Series
/// tabs — nothing is ever hidden by a wrong keyword match.
enum VodGenre {
  drama,
  action,
  comedy,
  thriller,
  horror,
  crime,
  romance,
  scifi,
  documentary,
  family,
  animation,
}

String vodGenreLabel(VodGenre genre) => switch (genre) {
  VodGenre.drama => 'دراما',
  VodGenre.action => 'أكشن',
  VodGenre.comedy => 'كوميدي',
  VodGenre.thriller => 'ثريلر',
  VodGenre.horror => 'رعب',
  VodGenre.crime => 'جريمة',
  VodGenre.romance => 'رومانسي',
  VodGenre.scifi => 'خيال علمي',
  VodGenre.documentary => 'وثائقي',
  VodGenre.family => 'عائلي',
  VodGenre.animation => 'رسوم متحركة',
};

/// Fixed rail order on the home screen (v1.8).
const List<VodGenre> vodGenreRailOrder = [
  VodGenre.drama,
  VodGenre.action,
  VodGenre.comedy,
  VodGenre.thriller,
  VodGenre.horror,
  VodGenre.crime,
  VodGenre.romance,
  VodGenre.scifi,
  VodGenre.documentary,
  VodGenre.family,
  VodGenre.animation,
];

/// Keyword rules on the category name (case-insensitive, Arabic
/// normalized like [classifyLiveCategory]). Order matters: more
/// specific phrases first (e.g. "sci-fi" before generic "fiction").
VodGenre? classifyVodGenre(String name) {
  final n = _normalizeArabic(name.toLowerCase());
  if (_containsAny(n, const [
    'sci-fi',
    'sci fi',
    'science fiction',
    'خيال علمي',
    'خيال',
  ])) {
    return VodGenre.scifi;
  }
  if (_containsAny(n, const ['documentary', 'docu', 'وثائقي', 'وثائق'])) {
    return VodGenre.documentary;
  }
  if (_containsAny(n, const [
    'animation',
    'anime',
    'انمي',
    'أنمي',
    'رسوم',
    'كرتون',
    'cartoon',
  ])) {
    return VodGenre.animation;
  }
  if (_containsAny(n, const ['horror', 'رعب', 'مرعب'])) {
    return VodGenre.horror;
  }
  if (_containsAny(n, const ['thriller', 'ثريلر', 'اثارة', 'إثارة', 'تشويق'])) {
    return VodGenre.thriller;
  }
  if (_containsAny(n, const ['crime', 'جريمه', 'جريمة', 'عصابات', 'mafia'])) {
    return VodGenre.crime;
  }
  if (_containsAny(n, const ['comedy', 'كوميدي', 'كوميديا', 'ضحك', 'فكاهي'])) {
    return VodGenre.comedy;
  }
  if (_containsAny(n, const ['action', 'اكشن', 'أكشن', 'حركة'])) {
    return VodGenre.action;
  }
  if (_containsAny(n, const [
    'romance',
    'romantic',
    'رومانسي',
    'حب',
    'رومانس',
  ])) {
    return VodGenre.romance;
  }
  if (_containsAny(n, const [
    'family',
    'عائلي',
    'عائله',
    'اطفال',
    'أطفال',
    'kids',
  ])) {
    return VodGenre.family;
  }
  if (_containsAny(n, const ['drama', 'دراما', 'درامي'])) {
    return VodGenre.drama;
  }
  return null;
}

/// What kind of playable item this is — decides which URL fallback
/// variants the player may try (live: no-ext → .ts → .m3u8).
enum PlayableKind { live, movie, episode }

/// Anything playable: a live channel, a movie, or a series episode.
class PlayableItem {
  final String name;
  final String url;
  final PlayableKind kind;

  const PlayableItem({
    required this.name,
    required this.url,
    this.kind = PlayableKind.live,
  });
}

/// Busy-slot wording (v1.7 — the user's exact words). The account
/// allows ONE connection; when another user is using it, the player
/// says so plainly instead of a generic "stream running" message.
/// [busyWaiting] is shown while polling for the slot to free up;
/// [busyStill] after the ~2 min wait when it is still occupied.
const String busyWaitingMessage =
    'مستخدم ثاني عالخساب — عم نستنى تفضى الخانة...';
const String busyStillMessage = 'مستخدم ثاني عالخساب — جرّب بعد شوي';

/// List/grid display preference (v1.6, session-wide, in memory
/// only): the user asked for a grid view next to the list view.
/// All item lists (search results + category screens) read
/// [ItemViewPref.current]; the toggle flips it.
enum ItemView { list, grid }

class ItemViewPref {
  static ItemView current = ItemView.list;

  static void toggle() {
    current = current == ItemView.list ? ItemView.grid : ItemView.list;
  }
}

/// Preferred stream format (v1.4 setting). "auto" keeps the verified
/// primary URL form (live: no extension; VOD: container extension) and
/// only falls back to the other forms on failure.
enum StreamFormat { auto, ts, m3u8 }

/// App-level settings (v1.4), stored as JSON in secure storage.
///
/// NOTE (v1.6): the old `autoRefresh` setting is GONE — the
/// background refresh it controlled fired requests while the user
/// was trying to watch and helped trip the flood block. Refreshing
/// is manual only now (Settings / refresh button), so there is
/// nothing for a toggle to control. Old stored JSON that still
/// carries `autoRefresh` parses fine (the key is simply ignored).
class AppSettings {
  final StreamFormat streamFormat;

  /// Theme accent colour (v3.0.4), ARGB int. Default bright orange.
  final int accentColor;

  const AppSettings({
    this.streamFormat = StreamFormat.auto,
    this.accentColor = 0xFFFF7A00,
  });

  Map<String, dynamic> toJson() => {
    'streamFormat': streamFormat.name,
    'accentColor': accentColor,
  };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final format = StreamFormat.values.firstWhere(
      (f) => f.name == json['streamFormat']?.toString(),
      orElse: () => StreamFormat.auto,
    );
    final accent = json['accentColor'];
    return AppSettings(
      streamFormat: format,
      // Old stored JSON has no 'accentColor' key -> orange default.
      accentColor: accent is int
          ? accent
          : int.tryParse(accent?.toString() ?? '') ?? 0xFFFF7A00,
    );
  }

  AppSettings copyWith({StreamFormat? streamFormat, int? accentColor}) =>
      AppSettings(
        streamFormat: streamFormat ?? this.streamFormat,
        accentColor: accentColor ?? this.accentColor,
      );
}

/// Ordered playback URLs for an item under a format preference.
/// [allowVariants] is false for M3U-playlist items (their URLs are
/// final as listed) — only Xtream-built URLs get .ts/.m3u8 variants.
List<String> playbackUrls(
  PlayableItem item,
  StreamFormat format, {
  bool allowVariants = true,
}) {
  if (!allowVariants) return [item.url];
  final url = item.url;
  final dot = url.lastIndexOf('.');
  final slash = url.lastIndexOf('/');
  final base = (dot > slash) ? url.substring(0, dot) : url;
  List<String> candidates;
  switch (format) {
    case StreamFormat.auto:
      candidates = [url, '$base.ts', '$base.m3u8'];
    case StreamFormat.ts:
      candidates = ['$base.ts', url, '$base.m3u8'];
    case StreamFormat.m3u8:
      candidates = ['$base.m3u8', url, '$base.ts'];
  }
  // De-duplicate (e.g. a URL that already ends in .ts) keeping order.
  final seen = <String>{};
  return candidates.where((u) => seen.add(u)).toList();
}

/// The 5 big display sections for the live-TV category list (v1.5).
/// Display-only grouping: the real flood protection is lazy loading
/// (categories load one request at a time, only when opened). Country
/// / region groups and anything unmatched land in [other]
/// ("عربية وأخرى") — nothing is ever hidden by a wrong keyword match,
/// the full alphabetical list stays reachable via "عرض الكل".
enum LiveSection { sports, movies, news, kids, other }

String liveSectionLabel(LiveSection section) => switch (section) {
  LiveSection.sports => 'رياضة',
  LiveSection.movies => 'أفلام',
  LiveSection.news => 'أخبار',
  LiveSection.kids => 'أطفال',
  LiveSection.other => 'عربية وأخرى',
};

/// Conservative keyword rules on the category name. Matching is
/// case-insensitive; Arabic alef variants (أ/إ/آ) and ة/ه are
/// normalized so "أخبار" and "اخبار" match the same rule.
LiveSection classifyLiveCategory(String name) {
  final n = _normalizeArabic(name.toLowerCase());
  if (_containsAny(n, const [
    'sport',
    'رياض',
    'كرة',
    'دوري',
    'bein',
    'مبارا',
  ])) {
    return LiveSection.sports;
  }
  if (_containsAny(n, const [
    'movie',
    'cinema',
    'سينما',
    'افلام',
    'فيلم',
    'فلم',
  ])) {
    return LiveSection.movies;
  }
  if (_containsAny(n, const ['news', 'اخبار', 'خبر'])) {
    return LiveSection.news;
  }
  if (_containsAny(n, const [
    'kids',
    'kid',
    'اطفال',
    'طفل',
    'كرتون',
    'cartoon',
  ])) {
    return LiveSection.kids;
  }
  return LiveSection.other;
}

String _normalizeArabic(String s) => s
    .replaceAll(RegExp('[أإآ]'), 'ا')
    .replaceAll('ة', 'ه')
    .replaceAll('ى', 'ي');

bool _containsAny(String text, List<String> keywords) {
  // Keywords are normalized too: "كرة" must match text that was
  // normalized to "كره" (ة→ه, أ→ا).
  for (final k in keywords) {
    if (text.contains(_normalizeArabic(k.toLowerCase()))) return true;
  }
  return false;
}

/// A playlist source: either an Xtream Codes account or a plain M3U
/// playlist URL (v1.4). The home screen and service work against this
/// interface; only Xtream sources support the JSON API, account info
/// and playback URL variants.
abstract class PlaylistSource {
  String get label;
  String get cacheKey;
  bool get isXtream;
}

/// An M3U playlist account (v1.4): a single playlist URL.
class M3uAccount implements PlaylistSource {
  final String url;

  const M3uAccount({required this.url});

  @override
  String get label => Uri.tryParse(url)?.host ?? url;

  @override
  String get cacheKey => 'm3u|$url';

  @override
  bool get isXtream => false;
}

/// One saved account (Xtream or M3U) for the multi-account store.
class SavedAccount {
  final String kind; // 'xtream' | 'm3u'
  final String server;
  final String username;
  final String password;
  final String m3uUrl;

  const SavedAccount({
    required this.kind,
    this.server = '',
    this.username = '',
    this.password = '',
    this.m3uUrl = '',
  });

  factory SavedAccount.xtream(XtreamAccount a) => SavedAccount(
    kind: 'xtream',
    server: a.server,
    username: a.username,
    password: a.password,
  );

  factory SavedAccount.m3u(String url) =>
      SavedAccount(kind: 'm3u', m3uUrl: url);

  PlaylistSource toSource() => kind == 'm3u'
      ? M3uAccount(url: m3uUrl)
      : XtreamAccount(server: server, username: username, password: password);

  /// Stable identity for de-duplication (re-login updates in place).
  String get identityKey =>
      kind == 'm3u' ? 'm3u|$m3uUrl' : 'xtream|$server|$username';

  String get label => toSource().label;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'server': server,
    'username': username,
    'password': password,
    'm3uUrl': m3uUrl,
  };

  factory SavedAccount.fromJson(Map<String, dynamic> json) => SavedAccount(
    kind: json['kind']?.toString() ?? 'xtream',
    server: json['server']?.toString() ?? '',
    username: json['username']?.toString() ?? '',
    password: json['password']?.toString() ?? '',
    m3uUrl: json['m3uUrl']?.toString() ?? '',
  );
}

/// Account info from get_account_info (v1.4, Settings card).
/// `exp_date` arrives as "2027-07-05 10:00:00" (or an epoch int);
/// a missing/empty value means the subscription never expires.
class AccountInfo {
  final String username;
  final String status;
  final bool auth;
  final DateTime? expiry;
  final int maxConnections;
  final int activeConnections;
  final List<String> allowedFormats;
  final String serverUrl;

  const AccountInfo({
    required this.username,
    required this.status,
    required this.auth,
    required this.expiry,
    required this.maxConnections,
    required this.activeConnections,
    required this.allowedFormats,
    required this.serverUrl,
  });

  bool get isValid => auth && (status.isEmpty || status == 'Active');

  factory AccountInfo.fromJson(Map<String, dynamic> json) {
    final info = json['user_info'];
    final infoMap = info is Map<String, dynamic>
        ? info
        : (info is Map ? Map<String, dynamic>.from(info) : <String, dynamic>{});
    final server = json['server_info'];
    final serverMap = server is Map<String, dynamic>
        ? server
        : (server is Map
              ? Map<String, dynamic>.from(server)
              : <String, dynamic>{});
    DateTime? expiry;
    final rawExp = infoMap['exp_date'];
    if (rawExp is int) {
      // 0 = never expires (panel sends 0 for lifetime accounts).
      if (rawExp != 0) {
        expiry = DateTime.fromMillisecondsSinceEpoch(rawExp * 1000);
      }
    } else if (rawExp is num) {
      final seconds = rawExp.toInt();
      if (seconds != 0) {
        expiry = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
      }
    } else if (rawExp != null) {
      final text = rawExp.toString().trim();
      if (text.isNotEmpty && text != '0') {
        // v3.0.4: the panel sends exp_date as a JSON STRING of Unix
        // seconds ("1814751078"). DateTime.tryParse mis-reads that
        // as year 181475 + month 10 + day 78 -> 181475-12-17, so
        // try int.parse FIRST for 9-10 digit all-digits strings.
        // The length guard matters: bare YYYYMMDD ("20270705") is
        // 8 digits and must fall through to tryParse.
        final asEpoch = int.tryParse(text);
        if (asEpoch != null &&
            asEpoch != 0 &&
            text.length >= 9 &&
            text.length <= 10) {
          expiry = DateTime.fromMillisecondsSinceEpoch(asEpoch * 1000);
        } else {
          expiry = DateTime.tryParse(text);
        }
      }
    }
    final formats = serverMap['allowed_output_formats'];
    return AccountInfo(
      username: infoMap['username']?.toString() ?? '',
      status: infoMap['status']?.toString() ?? '',
      auth: infoMap['auth'] == 1 || infoMap['auth'] == '1',
      expiry: expiry,
      maxConnections: _infoInt(infoMap['max_connections'], 1),
      activeConnections: _infoInt(infoMap['active_cons'], 0),
      allowedFormats: formats is List
          ? formats.map((f) => f.toString()).toList()
          : const [],
      serverUrl: serverMap['url']?.toString() ?? '',
    );
  }
}

int _infoInt(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString()) ?? fallback;
}

/// Builds an M3U playlist link from Xtream credentials (v1.4
/// converter — pure string building, no server call).
String buildM3uLink({
  required String server,
  required String username,
  required String password,
}) =>
    '$server/get.php?username=$username&password=$password&type=m3u_plus&output=ts';

/// Builds an EPG (XMLTV) link from Xtream credentials (v1.4
/// converter — pure string building, no server call).
String buildEpgLink({
  required String server,
  required String username,
  required String password,
}) => '$server/xmltv.php?username=$username&password=$password';

class Channel {
  final String name;
  final String group;
  final String logo;
  final String url;

  /// Panel stream id (v2.0 — the DB primary key). 0 for legacy
  /// items that were never mapped to a panel stream.
  final int streamId;

  /// Panel category id this channel belongs to (v2.0 — the DB
  /// stores items by category id; the group NAME comes from a JOIN
  /// with the categories table at query time). '' for legacy items
  /// that were never mapped to a panel category.
  final String categoryId;

  /// Panel EPG channel id (v3.0.2 — the id in `epg_programmes`,
  /// as the panel's xmltv uses it; the panel's get_live_streams
  /// sends it as `epg_channel_id`). '' when the panel sent none —
  /// the EPG resolver then falls back to matching the channel
  /// NAME against `epg_channels.display_name` (see [db.dart]).
  final String epgChannelId;

  const Channel({
    required this.name,
    required this.group,
    required this.logo,
    required this.url,
    this.streamId = 0,
    this.categoryId = '',
    this.epgChannelId = '',
  });

  PlayableItem toPlayableItem() =>
      PlayableItem(name: name, url: url, kind: PlayableKind.live);

  Map<String, dynamic> toJson() => {
    'name': name,
    'group': group,
    'logo': logo,
    'url': url,
    'streamId': streamId,
    'categoryId': categoryId,
    'epgChannelId': epgChannelId,
  };

  factory Channel.fromJson(Map<String, dynamic> json) => Channel(
    name: json['name']?.toString() ?? '',
    group: json['group']?.toString() ?? 'أخرى',
    logo: json['logo']?.toString() ?? '',
    url: json['url']?.toString() ?? '',
    streamId: _jsonInt(json['streamId'], 0),
    categoryId: json['categoryId']?.toString() ?? '',
    // Panel JSON uses `epg_channel_id`; the JSON cache
    // round-trips through toJson's `epgChannelId` — accept both.
    epgChannelId:
        json['epg_channel_id']?.toString() ??
        json['epgChannelId']?.toString() ??
        '',
  );
}

class Movie {
  final String name;
  final String group;
  final String logo;
  final String url;

  /// IMDb rating from the panel's `rating` field (0–10). 0 means
  /// the panel gave no rating — never displayed, never invented.
  final double rating;

  /// Unix timestamp (seconds) from the panel's `added` field.
  /// 0 means unknown.
  final int added;

  /// Panel stream id (v2.0 — the DB primary key).
  final int streamId;

  /// Panel category id this movie belongs to (v2.0 — see [Channel]).
  final String categoryId;

  /// Panel genre for this title (comma-separated, e.g. "Action, Drama"),
  /// from a cached get_vod_info detail (v3.0.4). '' when unknown — the
  /// tab filter falls back to the category-name classification.
  final String genre;

  const Movie({
    required this.name,
    required this.group,
    required this.logo,
    required this.url,
    this.rating = 0,
    this.added = 0,
    this.streamId = 0,
    this.categoryId = '',
    this.genre = '',
  });

  PlayableItem toPlayableItem() =>
      PlayableItem(name: name, url: url, kind: PlayableKind.movie);

  Map<String, dynamic> toJson() => {
    'name': name,
    'group': group,
    'logo': logo,
    'url': url,
    'rating': rating,
    'added': added,
    'streamId': streamId,
    'categoryId': categoryId,
    'genre': genre,
  };

  factory Movie.fromJson(Map<String, dynamic> json) => Movie(
    name: json['name']?.toString() ?? '',
    group: json['group']?.toString() ?? 'أفلام',
    logo: json['logo']?.toString() ?? '',
    url: json['url']?.toString() ?? '',
    rating: _jsonDouble(json['rating']),
    added: _jsonInt(json['added'], 0),
    streamId: _jsonInt(json['streamId'], 0),
    categoryId: json['categoryId']?.toString() ?? '',
    genre: json['genre']?.toString() ?? '',
  );
}

class Episode {
  /// Display name, e.g. "الحلقة 5" when the number is known.
  final String name;
  final int season;
  final int episode; // 0 when the number could not be parsed.
  final String logo;
  final String url;

  /// Panel episode id (v2.0 — the DB primary key). 0 for M3U
  /// episodes that carry no panel id.
  final int episodeId;

  const Episode({
    required this.name,
    required this.season,
    required this.episode,
    required this.logo,
    required this.url,
    this.episodeId = 0,
  });

  PlayableItem toPlayableItem() =>
      PlayableItem(name: name, url: url, kind: PlayableKind.episode);

  Map<String, dynamic> toJson() => {
    'name': name,
    'season': season,
    'episode': episode,
    'logo': logo,
    'url': url,
    'episodeId': episodeId,
  };

  factory Episode.fromJson(Map<String, dynamic> json) => Episode(
    name: json['name']?.toString() ?? '',
    season: _jsonInt(json['season'], 1),
    episode: _jsonInt(json['episode'], 0),
    logo: json['logo']?.toString() ?? '',
    url: json['url']?.toString() ?? '',
    episodeId: _jsonInt(json['episodeId'], 0),
  );
}

class SeriesItem {
  final String name;
  final String group;
  final String logo;

  /// IMDb rating from the panel's `rating` field (0–10). 0 means
  /// the panel gave no rating — never displayed, never invented.
  final double rating;

  /// Unix timestamp (seconds) from the panel's `added` field.
  /// 0 means unknown.
  final int added;

  /// Xtream series id — null for series parsed from an M3U playlist
  /// (those already carry their episodes). When set, episodes are
  /// fetched lazily via get_series_info when the detail screen opens.
  final String? seriesId;

  /// Panel category id this series belongs to (v2.0 — see [Channel]).
  final String categoryId;

  /// Panel genre for this title (comma-separated), from a cached
  /// get_series_info detail (v3.0.4). '' when unknown — the tab filter
  /// falls back to the category-name classification.
  final String genre;

  final List<Episode> episodes;

  const SeriesItem({
    required this.name,
    required this.group,
    required this.logo,
    required this.episodes,
    this.seriesId,
    this.rating = 0,
    this.added = 0,
    this.categoryId = '',
    this.genre = '',
  });

  List<int> get seasons {
    final set = <int>{};
    for (final e in episodes) {
      set.add(e.season);
    }
    final list = set.toList()..sort();
    return list;
  }

  List<Episode> episodesOf(int season) {
    final list = episodes.where((e) => e.season == season).toList();
    list.sort((a, b) {
      final byEp = a.episode.compareTo(b.episode);
      if (byEp != 0) return byEp;
      return a.name.compareTo(b.name);
    });
    return list;
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'group': group,
    'logo': logo,
    'seriesId': seriesId,
    'rating': rating,
    'added': added,
    'categoryId': categoryId,
    'genre': genre,
    'episodes': episodes.map((e) => e.toJson()).toList(),
  };

  factory SeriesItem.fromJson(Map<String, dynamic> json) => SeriesItem(
    name: json['name']?.toString() ?? '',
    group: json['group']?.toString() ?? 'مسلسلات',
    logo: json['logo']?.toString() ?? '',
    seriesId: json['seriesId']?.toString(),
    rating: _jsonDouble(json['rating']),
    added: _jsonInt(json['added'], 0),
    categoryId: json['categoryId']?.toString() ?? '',
    genre: json['genre']?.toString() ?? '',
    episodes: _jsonList(json['episodes']).map(Episode.fromJson).toList(),
  );
}

class XtreamAccount implements PlaylistSource {
  final String server;
  final String username;
  final String password;

  const XtreamAccount({
    required this.server,
    required this.username,
    required this.password,
  });

  @override
  String get label => '$username • ${Uri.tryParse(server)?.host ?? server}';

  @override
  String get cacheKey => 'xtream|$server|$username';

  @override
  bool get isXtream => true;

  String get playlistUrl =>
      '$server/get.php?username=$username&password=$password&type=m3u_plus&output=ts';

  String get accountInfoUrl =>
      '$server/player_api.php?username=$username&password=$password&action=get_account_info';

  // --- JSON player API (v1.3 primary loader) ---
  String get liveCategoriesUrl =>
      '$server/player_api.php?username=$username&password=$password&action=get_live_categories';

  String get vodCategoriesUrl =>
      '$server/player_api.php?username=$username&password=$password&action=get_vod_categories';

  String get seriesCategoriesUrl =>
      '$server/player_api.php?username=$username&password=$password&action=get_series_categories';

  String liveStreamsUrl(String categoryId) =>
      '$server/player_api.php?username=$username&password=$password&action=get_live_streams&category_id=$categoryId';

  String vodStreamsUrl(String categoryId) =>
      '$server/player_api.php?username=$username&password=$password&action=get_vod_streams&category_id=$categoryId';

  String seriesListUrl(String categoryId) =>
      '$server/player_api.php?username=$username&password=$password&action=get_series&category_id=$categoryId';

  String seriesInfoUrl(String seriesId) =>
      '$server/player_api.php?username=$username&password=$password&action=get_series_info&series_id=${Uri.encodeComponent(seriesId)}';

  /// v3.0.3: one get_vod_info request per movie for panel details
  /// (genre/plot/cast/director/rating/date/trailer/poster/backdrop
  /// — PCAP5/PCAP6 proved the panel returns them under `info`).
  String vodInfoUrl(int streamId) =>
      '$server/player_api.php?username=$username&password=$password&action=get_vod_info&vod_id=$streamId';

  // --- Full-list URLs (v2.0 sync burst — XCIPTV system) ---
  // The 6-request parallel burst fetches the 3 category lists + the
  // 3 FULL lists (no category_id), then slices them locally from the
  // DB. 6 concurrent requests are proven safe on this panel (PCAP2);
  // ~250 tripped the flood block.
  String get liveStreamsAllUrl =>
      '$server/player_api.php?username=$username&password=$password&action=get_live_streams';

  String get vodStreamsAllUrl =>
      '$server/player_api.php?username=$username&password=$password&action=get_vod_streams';

  String get seriesAllUrl =>
      '$server/player_api.php?username=$username&password=$password&action=get_series';

  /// Bulk EPG (v2.0): one xmltv.php download, at most once per 12 h.
  String get xmltvUrl =>
      '$server/xmltv.php?username=$username&password=$password';

  // --- Stream URL forms (verified 2026-10-26 against this server) ---
  // Live: {server}/{user}/{pass}/{stream_id} — NO extension, NO /live/
  // segment (the /live/{u}/{p}/{id}.ts form returns 401 here).
  String liveStreamUrl(dynamic streamId) =>
      '$server/$username/$password/$streamId';

  // Movie: {server}/movie/{u}/{p}/{stream_id}.{container_extension}
  String movieStreamUrl(dynamic streamId, String ext) =>
      '$server/movie/$username/$password/$streamId.$ext';

  // Episode: {server}/series/{u}/{p}/{episode_id}.{container_extension}
  String seriesStreamUrl(dynamic episodeId, String ext) =>
      '$server/series/$username/$password/$episodeId.$ext';
}

class PlaylistData {
  final List<Channel> channels;
  final List<String> groups;
  final List<Movie> movies;
  final List<String> movieGroups;
  final List<SeriesItem> series;
  final List<String> seriesGroups;

  /// True when the data came from an old cache because the fresh
  /// download failed (v1.2): the UI shows a "list is old" note.
  final bool isStale;

  /// Sections ('live', 'movies', 'series') that finished loading in
  /// this data set (v1.4 progressive loading).
  final Set<String> loadedSections;

  /// Sections that yielded nothing after retries (v1.4): the UI shows
  /// a warning with a retry button instead of pretending the account
  /// has no movies/series.
  final Set<String> failedSections;

  /// True when the list came from a truncated M3U download (v1.5):
  /// the entries that arrived are complete and shown, but the list is
  /// incomplete — the UI offers "إكمال التحميل" to re-download.
  final bool isPartial;

  const PlaylistData({
    required this.channels,
    required this.groups,
    required this.movies,
    required this.movieGroups,
    required this.series,
    required this.seriesGroups,
    this.isStale = false,
    this.loadedSections = const {'live', 'movies', 'series'},
    this.failedSections = const {},
    this.isPartial = false,
  });

  PlaylistData copyWith({
    bool? isStale,
    Set<String>? loadedSections,
    Set<String>? failedSections,
    bool? isPartial,
  }) => PlaylistData(
    channels: channels,
    groups: groups,
    movies: movies,
    movieGroups: movieGroups,
    series: series,
    seriesGroups: seriesGroups,
    isStale: isStale ?? this.isStale,
    loadedSections: loadedSections ?? this.loadedSections,
    failedSections: failedSections ?? this.failedSections,
    isPartial: isPartial ?? this.isPartial,
  );

  /// JSON cache (v1.3, playlist_v3.json). Group lists are derived from
  /// the items on read, so they are not stored.
  Map<String, dynamic> toJson() => {
    'channels': channels.map((c) => c.toJson()).toList(),
    'movies': movies.map((m) => m.toJson()).toList(),
    'series': series.map((s) => s.toJson()).toList(),
    'isStale': isStale,
    'loaded': loadedSections.toList(),
    'failed': failedSections.toList(),
    'isPartial': isPartial,
  };

  factory PlaylistData.fromJson(Map<String, dynamic> json) {
    final channels = _jsonList(json['channels']).map(Channel.fromJson).toList();
    final movies = _jsonList(json['movies']).map(Movie.fromJson).toList();
    final series = _jsonList(json['series']).map(SeriesItem.fromJson).toList();
    final groups = <String>[];
    for (final c in channels) {
      if (!groups.contains(c.group)) groups.add(c.group);
    }
    final movieGroups = <String>[];
    for (final m in movies) {
      if (!movieGroups.contains(m.group)) movieGroups.add(m.group);
    }
    final seriesGroups = <String>[];
    for (final s in series) {
      if (!seriesGroups.contains(s.group)) seriesGroups.add(s.group);
    }
    // Caches written before v1.4 have no section state: a section with
    // items counts as loaded, an empty one as failed (a v1.3 partial
    // cache of 814 channels / 0 movies / 0 series is a flood-block
    // victim, not an account with no movies).
    final loadedRaw = json['loaded'];
    final failedRaw = json['failed'];
    final Set<String> loaded;
    final Set<String> failed;
    if (loadedRaw is List || failedRaw is List) {
      loaded = loadedRaw is List
          ? loadedRaw.map((e) => e.toString()).toSet()
          : <String>{};
      failed = failedRaw is List
          ? failedRaw.map((e) => e.toString()).toSet()
          : <String>{};
    } else {
      loaded = {
        if (channels.isNotEmpty) 'live',
        if (movies.isNotEmpty) 'movies',
        if (series.isNotEmpty) 'series',
      };
      failed = {
        if (channels.isEmpty) 'live',
        if (movies.isEmpty) 'movies',
        if (series.isEmpty) 'series',
      };
    }
    return PlaylistData(
      channels: channels,
      groups: groups,
      movies: movies,
      movieGroups: movieGroups,
      series: series,
      seriesGroups: seriesGroups,
      isStale: json['isStale'] == true,
      loadedSections: loaded,
      failedSections: failed,
      isPartial: json['isPartial'] == true,
    );
  }
}

int _jsonInt(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString()) ?? fallback;
}

/// Parses a panel rating (`rating` arrives as a number or a string
/// like "7.5"). Anything unparseable reads as 0 = no rating.
double _jsonDouble(dynamic v) {
  if (v is num) return v.toDouble();
  if (v == null) return 0;
  return double.tryParse(v.toString()) ?? 0;
}

List<Map<String, dynamic>> _jsonList(dynamic v) {
  if (v is! List) return [];
  return v.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
}
