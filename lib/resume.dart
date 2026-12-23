import 'db.dart';

// Continue Watching (v3.0) — resume storage model + pure helpers.
//
// The home "أكمل المشاهدة" rail and its dedicated screen show the
// last 20 movies/series watched in the app (NO live channels).
// Each entry keeps its EXACT stop position; tapping resumes from
// that point (a series resumes the right episode + position).
// Rows live in the `resume` table (see [AppDatabase]); this file
// holds the model and the formatting rules, unit-tested without a
// database.

/// Max entries on the Continue Watching rail/screen (user decision,
/// design round 1).
const int continueWatchingMax = 20;

/// A position at which playback is considered finished: at or past
/// 95% the entry is dropped from Continue Watching (the user already
/// saw it). Progress is `positionMs / durationMs`.
const double resumeFinishedAt = 0.95;

/// One in-progress item. `kind` is 'movie' or 'series' — live
/// channels are never stored. For a series, [season]/[episode]/
/// [episodeId] identify the exact episode to resume; for a movie
/// they are 0. [url] is the playable stream URL (movies) or the
/// episode URL (series) — stored so resume needs no re-fetch.
class ResumeEntry {
  final String kind; // 'movie' | 'series'
  final String itemId; // movie stream_id / series series_id
  final String name;
  final String cover;
  final double rating;
  final int added;

  /// Playable URL of the movie / episode.
  final String url;

  /// Series only: the episode to resume (0 for movies).
  final int season;
  final int episode;
  final int episodeId;

  /// Exact stop position + total duration, milliseconds.
  final int positionMs;
  final int durationMs;

  /// Last update, epoch milliseconds (ordering: most recent first).
  final int updatedAtMs;

  const ResumeEntry({
    required this.kind,
    required this.itemId,
    required this.name,
    required this.cover,
    this.rating = 0,
    this.added = 0,
    required this.url,
    this.season = 0,
    this.episode = 0,
    this.episodeId = 0,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAtMs,
  });

  bool get isSeries => kind == 'series';

  /// 0..1 watched fraction (0 when the duration is unknown).
  double get progress =>
      durationMs > 0 ? (positionMs / durationMs).clamp(0.0, 1.0) : 0;

  /// True when the user effectively finished the item (>= 95%) —
  /// finished items do not belong in Continue Watching.
  bool get isFinished => progress >= resumeFinishedAt;

  /// Remaining watch time, or null when the duration is unknown.
  Duration? get remaining => durationMs > 0
      ? Duration(milliseconds: durationMs - positionMs)
      : null;

  Map<String, Object?> toRow() => {
        'kind': kind,
        'item_id': itemId,
        'name': name,
        'cover': cover,
        'rating': rating,
        'added': added,
        'url': url,
        'season': season,
        'episode': episode,
        'episode_id': episodeId,
        'position_ms': positionMs,
        'duration_ms': durationMs,
        'updated_at': updatedAtMs,
      };

  factory ResumeEntry.fromRow(Map<String, Object?> r) => ResumeEntry(
        kind: r['kind'].toString(),
        itemId: r['item_id'].toString(),
        name: r['name'].toString(),
        cover: r['cover']?.toString() ?? '',
        rating: (r['rating'] as num?)?.toDouble() ?? 0,
        added: (r['added'] as num?)?.toInt() ?? 0,
        url: r['url']?.toString() ?? '',
        season: (r['season'] as num?)?.toInt() ?? 0,
        episode: (r['episode'] as num?)?.toInt() ?? 0,
        episodeId: (r['episode_id'] as num?)?.toInt() ?? 0,
        positionMs: (r['position_ms'] as num?)?.toInt() ?? 0,
        durationMs: (r['duration_ms'] as num?)?.toInt() ?? 0,
        updatedAtMs: (r['updated_at'] as num?)?.toInt() ?? 0,
      );
}

/// The resume store both data paths share. Xtream accounts use the
/// SQLite table (survives restarts); M3U accounts have no catalog
/// DB, so they use the in-memory implementation (session only —
/// noted in the v3.0 report).
abstract class ResumeStore {
  Future<void> save(ResumeEntry entry);
  Future<List<ResumeEntry>> list({int limit = 20});
  Future<ResumeEntry?> forItem(String kind, String itemId);
  Future<void> delete(String kind, String itemId);
}

/// SQLite-backed resume (Xtream path).
class DbResumeStore implements ResumeStore {
  final AppDatabase db;

  DbResumeStore(this.db);

  @override
  Future<void> save(ResumeEntry entry) => db.saveResume(entry);

  @override
  Future<List<ResumeEntry>> list({int limit = 20}) =>
      db.resumeList(limit: limit);

  @override
  Future<ResumeEntry?> forItem(String kind, String itemId) async {
    final rows = await list(limit: 20);
    for (final r in rows) {
      if (r.kind == kind && r.itemId == itemId) return r;
    }
    return null;
  }

  @override
  Future<void> delete(String kind, String itemId) =>
      db.deleteResume(kind, itemId);
}

/// In-memory resume (M3U path — session only).
class MemoryResumeStore implements ResumeStore {
  final _items = <String, ResumeEntry>{};

  String _key(String kind, String itemId) => '$kind|$itemId';

  @override
  Future<void> save(ResumeEntry entry) async {
    if (entry.positionMs < 5000) return;
    final key = _key(entry.kind, entry.itemId);
    if (entry.isFinished) {
      _items.remove(key);
      return;
    }
    _items[key] = entry;
  }

  @override
  Future<List<ResumeEntry>> list({int limit = 20}) async {
    final items = _items.values.toList()
      ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return items.take(limit).toList();
  }

  @override
  Future<ResumeEntry?> forItem(String kind, String itemId) async =>
      _items[_key(kind, itemId)];

  @override
  Future<void> delete(String kind, String itemId) async {
    _items.remove(_key(kind, itemId));
  }
}

/// Duration as HH:MM, zero-padded (user decision, design round 1:
/// a 2h35m movie shows "02:35", never minutes-only, never "166:00").
/// Hours are NOT capped at 24 — a 25-hour total would show "25:00".
String formatDurationHHMM(Duration d) {
  final totalMinutes = d.inMinutes;
  final hours = totalMinutes ~/ 60;
  final minutes = totalMinutes % 60;
  return '${hours.toString().padLeft(2, '0')}:'
      '${minutes.toString().padLeft(2, '0')}';
}

/// Remaining time as HH:MM (same format as the duration).
String formatRemainingHHMM(Duration remaining) =>
    formatDurationHHMM(remaining);
