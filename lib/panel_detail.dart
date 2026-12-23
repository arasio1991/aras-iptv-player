/// Genre-string helpers ([splitPanelGenres], [normalizePanelGenre],
/// [panelGenreMatches]) live in filters.dart since v3.0.4 (the tab
/// filter needs them without an import cycle) and are re-exported
/// here so the detail screens and existing tests keep resolving
/// them via this file.
library;

export 'filters.dart'
    show normalizePanelGenre, panelGenreMatches, splitPanelGenres;

/// Panel detail payload from `get_vod_info` / `get_series_info`
/// (v3.0.3) — pure parsing, no I/O.
///
/// CORRECTION of the 2026-10-27 "nulls" finding (PCAP5/PCAP6):
/// ALL detail fields live under `info`, not at top level.
/// Response shape is `{"info": {...}, "movie_data": {...}}` for VOD
/// and `{"info": {...}, "seasons": [...], "episodes": {...}}` for
/// series. A response without an `info` map parses as an empty
/// detail (never throws).
class PanelDetail {
  final String? genre;
  final String? plot;
  final String? cast;
  final String? director;
  final double? rating;
  final int? year;
  final Duration? runtime;
  final String? trailer;
  final String? poster;
  final String? backdrop;
  final int? tmdbId;

  const PanelDetail({
    this.genre,
    this.plot,
    this.cast,
    this.director,
    this.rating,
    this.year,
    this.runtime,
    this.trailer,
    this.poster,
    this.backdrop,
    this.tmdbId,
  });

  factory PanelDetail.fromVodInfoJson(Map<String, dynamic> json) =>
      PanelDetail._fromInfo(_infoOf(json));

  factory PanelDetail.fromSeriesInfoJson(Map<String, dynamic> json) =>
      PanelDetail._fromInfo(_infoOf(json));

  factory PanelDetail._fromInfo(Map<String, dynamic> info) {
    return PanelDetail(
      genre: _text(info['genre']),
      plot: _text(info['plot']) ?? _text(info['description']),
      cast: _text(info['cast']) ?? _text(info['actors']),
      director: _text(info['director']),
      rating: _asDouble(info['rating']),
      year: _yearOf(info['releasedate']),
      runtime: _runtimeOf(info),
      trailer: _text(info['youtube_trailer']),
      poster: _text(info['movie_image']) ??
          _text(info['cover_big']) ??
          _text(info['cover']),
      backdrop: _backdropOf(info['backdrop']) ??
          _backdropOf(info['backdrop_path']),
      tmdbId: _asInt(info['tmdb_id']),
    );
  }

  /// The `info` map of a get_vod_info / get_series_info response,
  /// or an empty map when it is absent or not a Map.
  static Map<String, dynamic> _infoOf(Map<String, dynamic> json) {
    final info = json['info'];
    if (info is Map<String, dynamic>) return info;
    if (info is Map) return Map<String, dynamic>.from(info);
    return const {};
  }

  /// Empty/whitespace-only string → null; anything else trimmed.
  static String? _text(dynamic v) {
    if (v == null) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : s;
  }

  /// num as-is, numeric String parsed, anything else null.
  /// 0.0 is kept as 0.0 (the merge treats <= 0 as missing, not
  /// this parser).
  static double? _asDouble(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim());
    return null;
  }

  static int? _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  /// "1995-11-01" → 1995. The first 4 digits of the value.
  static int? _yearOf(dynamic v) {
    if (v == null) return null;
    final s = v.toString().trim();
    final m = RegExp(r'^\d{4}').firstMatch(s);
    if (m == null) return null;
    return int.tryParse(m.group(0)!);
  }

  /// Prefer `duration_secs` (int or numeric String, seconds);
  /// else parse `duration` as "HH:MM:SS" (also tolerates "MM:SS").
  static Duration? _runtimeOf(Map<String, dynamic> info) {
    final secs = _asInt(info['duration_secs']);
    if (secs != null && secs > 0) return Duration(seconds: secs);
    final raw = _text(info['duration']);
    if (raw == null) return null;
    final parts = raw.split(':');
    final nums = <int>[];
    for (final p in parts) {
      final n = int.tryParse(p.trim());
      if (n == null) return null;
      nums.add(n);
    }
    if (nums.length == 3) {
      return Duration(
        hours: nums[0],
        minutes: nums[1],
        seconds: nums[2],
      );
    }
    if (nums.length == 2) {
      return Duration(minutes: nums[0], seconds: nums[1]);
    }
    return null;
  }

  /// `backdrop` may be a String (take the FIRST whitespace-
  /// separated token — the panel sometimes packs several URLs in
  /// one string) or a List (take the first element). Empty → null.
  static String? _backdropOf(dynamic v) {
    if (v is String) {
      final tokens = v
          .split(RegExp(r'\s+'))
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList();
      return tokens.isEmpty ? null : tokens.first;
    }
    if (v is List && v.isNotEmpty) return _text(v.first);
    return null;
  }

  /// Row keys match the `panel_details` table columns.
  Map<String, dynamic> toRow() => {
        'genre': genre,
        'plot': plot,
        'cast': cast,
        'director': director,
        'rating': rating,
        'year': year,
        'runtime_secs': runtime?.inSeconds,
        'trailer': trailer,
        'poster': poster,
        'backdrop': backdrop,
        'tmdb_id': tmdbId,
      };

  factory PanelDetail.fromRow(Map<String, dynamic> row) {
    final runtimeSecs = _asInt(row['runtime_secs']);
    final ratingRaw = row['rating'];
    return PanelDetail(
      genre: _text(row['genre']),
      plot: _text(row['plot']),
      cast: _text(row['cast']),
      director: _text(row['director']),
      rating: ratingRaw is num
          ? ratingRaw.toDouble()
          : (ratingRaw is String
              ? double.tryParse(ratingRaw.trim())
              : null),
      year: _asInt(row['year']),
      runtime: runtimeSecs != null && runtimeSecs > 0
          ? Duration(seconds: runtimeSecs)
          : null,
      trailer: _text(row['trailer']),
      poster: _text(row['poster']),
      backdrop: _text(row['backdrop']),
      tmdbId: _asInt(row['tmdb_id']),
    );
  }

  /// True when at least one field carries a real value.
  bool get hasAny =>
      (genre != null && genre!.isNotEmpty) ||
      (plot != null && plot!.isNotEmpty) ||
      (cast != null && cast!.isNotEmpty) ||
      (director != null && director!.isNotEmpty) ||
      rating != null ||
      year != null ||
      runtime != null ||
      (trailer != null && trailer!.isNotEmpty) ||
      (poster != null && poster!.isNotEmpty) ||
      (backdrop != null && backdrop!.isNotEmpty) ||
      tmdbId != null;
}
