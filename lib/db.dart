import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'curated.dart';
import 'favorites.dart';
import 'models.dart';
import 'panel_detail.dart';
import 'ratings.dart';
import 'resume.dart';
import 'xtream_service.dart';

/// v2.0 — the local SQLite database is the SINGLE SOURCE OF TRUTH
/// (XCIPTV system).
///
/// The whole catalog syncs ONCE into this DB (see [SyncEngine] in
/// sync_engine.dart) and the UI reads ONLY from disk afterwards:
/// first frame = one small query, no network, no big JSON parse.
/// Old v1.x JSON/M3U caches are ignored, never migrated.
///
/// One DB file per account: `aras_v2_<cacheSuffix>.db` in the app
/// documents directory. WAL mode + a busy timeout let the main
/// isolate read while a background isolate writes (one writer at a
/// time — the sync engine fires one isolate task per list).
///
/// Tables mirror the XCIPTV schema (seen in the REA binary):
/// categories / live_streams / vods / series / episodes / sync_state
/// / epg_channels / epg_programmes. Items store the panel category
/// ID; the category NAME comes from a JOIN at query time, so a
/// category rename costs nothing.

/// Sync-list keys (one per burst request + EPG). A list is "complete"
/// when sync_state holds `complete:<epochMs>` for its key; a killed
/// sync leaves completed lists marked, so the next run only fetches
/// the missing ones — never restarts from 0.
class SyncLists {
  static const liveCategories = 'live_categories';
  static const vodCategories = 'vod_categories';
  static const seriesCategories = 'series_categories';
  static const liveStreams = 'live_streams';
  static const vodStreams = 'vod_streams';
  static const series = 'series';
  static const epg = 'epg';

  static const all = [
    liveCategories,
    vodCategories,
    seriesCategories,
    liveStreams,
    vodStreams,
    series,
  ];
}

/// Pure row mappers (unit-tested without a database). The stream URL
/// is stored verbatim — it was built by the (tested) parse functions
/// from the panel's ids, so the DB is self-contained: a row maps back
/// to a playable model with no account needed.
Map<String, Object?> liveRow(Channel c) => {
      'stream_id': c.streamId,
      'name': c.name,
      'cover': c.logo,
      // v3.0.2: the panel's EPG channel id, stored verbatim (the
      // column already exists — no schema change). '' until the
      // next sync for rows written before this; the EPG resolver
      // falls back to the channel NAME for those rows.
      'epg_channel_id': c.epgChannelId,
      'added': 0,
      'category_id': c.categoryId,
      'url': c.url,
    };

Map<String, Object?> vodRow(Movie m) => {
      'stream_id': m.streamId,
      'name': m.name,
      'cover': m.logo,
      'rating': m.rating,
      'year': releaseYearFromTitle(m.name),
      'added': m.added,
      'category_id': m.categoryId,
      // v3.0.4 (B1): per-title panel genre, '' until a cached
      // get_vod_info detail supplies one (see [savePanelDetail]).
      'genre': m.genre,
      'container_extension': _extOf(m.url),
      'url': m.url,
    };

Map<String, Object?> seriesRow(SeriesItem s) => {
      'series_id': int.tryParse(s.seriesId ?? '') ?? 0,
      'name': s.name,
      'cover': s.logo,
      'rating': s.rating,
      'year': releaseYearFromTitle(s.name),
      'added': s.added,
      'category_id': s.categoryId,
      // v3.0.4 (B1): per-title panel genre (see [vodRow]).
      'genre': s.genre,
    };

/// Genre is derived from the category NAME ([classifyVodGenre]) and
/// stored at insert time, so genre rails are plain SQL. Live
/// categories get '' — genre rails only ever query vod/series.
Map<String, Object?> categoryRow(String kind, XtreamCategory c) => {
      'kind': kind,
      'category_id': c.id,
      'name': c.name,
      'genre': kind == 'live'
          ? ''
          : (classifyVodGenre(c.name)?.name ?? ''),
    };

Map<String, Object?> episodeRow(int seriesId, Episode e) => {
      'episode_id': e.episodeId,
      'series_id': seriesId,
      'season': e.season,
      'episode_num': e.episode,
      'title': e.name,
      'container_extension': _extOf(e.url),
      'url': e.url,
    };

String _extOf(String url) {
  final dot = url.lastIndexOf('.');
  final slash = url.lastIndexOf('/');
  if (dot > slash && dot < url.length - 1) {
    final ext = url.substring(dot + 1);
    if (ext.length <= 5 && !ext.contains('?') && !ext.contains('/')) {
      return ext;
    }
  }
  return 'mp4';
}

class AppDatabase {
  final Database _db;

  AppDatabase._(this._db);

  Database get raw => _db;

  static const _dbVersion = 5;

  static Future<String> dbPathFor(XtreamAccount account) async {
    final dir = await getApplicationDocumentsDirectory();
    return p.join(dir.path, 'aras_v2_${cacheSuffix(account.cacheKey)}.db');
  }

  /// Opens (creating if needed) the per-account database. [factory]
  /// is injectable for tests (sqflite_common_ffi); production uses
  /// sqflite's default factory.
  static Future<AppDatabase> open(
    XtreamAccount account, {
    DatabaseFactory? factory,
  }) async {
    final path = await dbPathFor(account);
    final db = await (factory ?? databaseFactory).openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: _dbVersion,
        onConfigure: _configure,
        onCreate: (db, version) async => _createSchema(db),
        onUpgrade: (db, oldVersion, newVersion) async =>
            _upgradeSchema(db, oldVersion, newVersion),
      ),
    );
    return AppDatabase._(db);
  }

  /// Opens a database at an explicit path (used by background
  /// isolate tasks, which cannot call path_provider).
  static Future<AppDatabase> openAt(
    String path, {
    DatabaseFactory? factory,
  }) async {
    final db = await (factory ?? databaseFactory).openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: _dbVersion,
        onConfigure: _configure,
        onCreate: (db, version) async => _createSchema(db),
        onUpgrade: (db, oldVersion, newVersion) async =>
            _upgradeSchema(db, oldVersion, newVersion),
      ),
    );
    return AppDatabase._(db);
  }

  static Future<void> _configure(Database db) async {
    // WAL: readers (UI) + one writer (sync isolate) concurrently.
    await db.execute('PRAGMA journal_mode=WAL');
    await db.execute('PRAGMA busy_timeout=5000');
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE categories(
        kind TEXT NOT NULL,
        category_id TEXT NOT NULL,
        name TEXT NOT NULL,
        genre TEXT NOT NULL DEFAULT '',
        PRIMARY KEY (kind, category_id)
      )''');
    await db.execute('''
      CREATE TABLE live_streams(
        stream_id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        cover TEXT NOT NULL DEFAULT '',
        epg_channel_id TEXT NOT NULL DEFAULT '',
        added INTEGER NOT NULL DEFAULT 0,
        category_id TEXT NOT NULL DEFAULT '',
        url TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute(
        'CREATE INDEX idx_live_cat ON live_streams(category_id)');
    await db.execute('''
      CREATE TABLE vods(
        stream_id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        cover TEXT NOT NULL DEFAULT '',
        rating REAL NOT NULL DEFAULT 0,
        year INTEGER NOT NULL DEFAULT 0,
        added INTEGER NOT NULL DEFAULT 0,
        category_id TEXT NOT NULL DEFAULT '',
        genre TEXT NOT NULL DEFAULT '',
        container_extension TEXT NOT NULL DEFAULT 'mp4',
        url TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('CREATE INDEX idx_vod_cat ON vods(category_id)');
    await db.execute('CREATE INDEX idx_vod_rating ON vods(rating)');
    await db.execute('CREATE INDEX idx_vod_year ON vods(year)');
    await db.execute('''
      CREATE TABLE series(
        series_id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        cover TEXT NOT NULL DEFAULT '',
        rating REAL NOT NULL DEFAULT 0,
        year INTEGER NOT NULL DEFAULT 0,
        added INTEGER NOT NULL DEFAULT 0,
        category_id TEXT NOT NULL DEFAULT '',
        genre TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('CREATE INDEX idx_series_cat ON series(category_id)');
    await db.execute('''
      CREATE TABLE episodes(
        episode_id INTEGER PRIMARY KEY,
        series_id INTEGER NOT NULL,
        season INTEGER NOT NULL DEFAULT 1,
        episode_num INTEGER NOT NULL DEFAULT 0,
        title TEXT NOT NULL DEFAULT '',
        container_extension TEXT NOT NULL DEFAULT 'mp4',
        url TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('CREATE INDEX idx_ep_series ON episodes(series_id)');
    await db.execute(
        'CREATE TABLE sync_state(key TEXT PRIMARY KEY, value TEXT NOT NULL)');
    await db.execute('''
      CREATE TABLE epg_channels(
        channel_id TEXT PRIMARY KEY,
        display_name TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('''
      CREATE TABLE epg_programmes(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        channel_id TEXT NOT NULL,
        start INTEGER NOT NULL,
        stop INTEGER NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        description TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute(
        'CREATE INDEX idx_epg_chan_start ON epg_programmes(channel_id, start)');
    // v3.0 — Continue Watching: last 20 movies/series with their
    // exact stop position (NO live channels). One row per item;
    // a series row identifies the exact episode to resume.
    await db.execute('''
      CREATE TABLE resume(
        kind TEXT NOT NULL,
        item_id TEXT NOT NULL,
        name TEXT NOT NULL,
        cover TEXT NOT NULL DEFAULT '',
        rating REAL NOT NULL DEFAULT 0,
        added INTEGER NOT NULL DEFAULT 0,
        url TEXT NOT NULL DEFAULT '',
        season INTEGER NOT NULL DEFAULT 0,
        episode INTEGER NOT NULL DEFAULT 0,
        episode_id INTEGER NOT NULL DEFAULT 0,
        position_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (kind, item_id)
      )''');
    await db.execute(
        'CREATE INDEX idx_resume_updated ON resume(updated_at DESC)');
    // v3.0 — OMDb cache: one row per title (+year). A rating barely
    // changes, so rows never expire; a fetch stores rating and
    // runtime together.
    // v3.0.1 — the FULL detail payload is persisted too (plot /
    // director / actors / genre) so a killed app reopens with
    // details intact. `has_details` marks rows that actually hold
    // a detail payload: a rating-only row must never be mistaken
    // for one (see [cachedDetails]).
    await db.execute('''
      CREATE TABLE ratings(
        title_key TEXT PRIMARY KEY,
        rating REAL,
        runtime_ms INTEGER,
        plot TEXT,
        director TEXT,
        actors TEXT,
        genre TEXT,
        has_details INTEGER NOT NULL DEFAULT 0,
        fetched_at INTEGER NOT NULL DEFAULT 0
      )''');
    // v3.0 — favorites: snapshots of movies/series (the grid renders
    // without re-querying the catalog). Live channels are never
    // favorited.
    await db.execute('''
      CREATE TABLE favorites(
        kind TEXT NOT NULL,
        item_id TEXT NOT NULL,
        name TEXT NOT NULL,
        cover TEXT NOT NULL DEFAULT '',
        rating REAL NOT NULL DEFAULT 0,
        added INTEGER NOT NULL DEFAULT 0,
        url TEXT NOT NULL DEFAULT '',
        category_id TEXT NOT NULL DEFAULT '',
        added_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (kind, item_id)
      )''');
    await db.execute(
        'CREATE INDEX idx_fav_added ON favorites(added_at DESC)');
    // v3.0.3 — panel details: one row per movie/series, from a
    // single get_vod_info / get_series_info call, cached forever
    // (a detail barely changes). `kind` is 'movie' | 'series';
    // `item_id` is the panel stream id / series id as a string.
    await db.execute('''
      CREATE TABLE panel_details(
        kind TEXT NOT NULL,
        item_id TEXT NOT NULL,
        genre TEXT,
        plot TEXT,
        cast TEXT,
        director TEXT,
        rating REAL,
        year INTEGER,
        runtime_secs INTEGER,
        trailer TEXT,
        poster TEXT,
        backdrop TEXT,
        tmdb_id INTEGER,
        fetched_at INTEGER NOT NULL,
        PRIMARY KEY (kind, item_id)
      )''');
  }

  /// v3.0 migration: v1 databases get the resume + ratings tables.
  /// `IF NOT EXISTS` keeps it idempotent (a v2 database re-opened
  /// as v1-then-v2 in tests, or a partially-created schema).
  static Future<void> _upgradeSchema(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS resume(
          kind TEXT NOT NULL,
          item_id TEXT NOT NULL,
          name TEXT NOT NULL,
          cover TEXT NOT NULL DEFAULT '',
          rating REAL NOT NULL DEFAULT 0,
          added INTEGER NOT NULL DEFAULT 0,
          url TEXT NOT NULL DEFAULT '',
          season INTEGER NOT NULL DEFAULT 0,
          episode INTEGER NOT NULL DEFAULT 0,
          episode_id INTEGER NOT NULL DEFAULT 0,
          position_ms INTEGER NOT NULL DEFAULT 0,
          duration_ms INTEGER NOT NULL DEFAULT 0,
          updated_at INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (kind, item_id)
        )''');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_resume_updated ON resume(updated_at DESC)');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS ratings(
          title_key TEXT PRIMARY KEY,
          rating REAL,
          runtime_ms INTEGER,
          fetched_at INTEGER NOT NULL DEFAULT 0
        )''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS favorites(
          kind TEXT NOT NULL,
          item_id TEXT NOT NULL,
          name TEXT NOT NULL,
          cover TEXT NOT NULL DEFAULT '',
          rating REAL NOT NULL DEFAULT 0,
          added INTEGER NOT NULL DEFAULT 0,
          url TEXT NOT NULL DEFAULT '',
          category_id TEXT NOT NULL DEFAULT '',
          added_at INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (kind, item_id)
        )''');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_fav_added ON favorites(added_at DESC)');
    }
    // v3.0.1 migration: the ratings table gains the full OMDb
    // detail columns + the has_details marker. Existing rows are
    // preserved (nullable columns, marker defaults to 0 = no
    // details stored). The PRAGMA check keeps it idempotent and
    // safe when the table was just created by the < 2 branch above
    // or is missing entirely (partial schema).
    if (oldVersion < 3) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS ratings(
          title_key TEXT PRIMARY KEY,
          rating REAL,
          runtime_ms INTEGER,
          plot TEXT,
          director TEXT,
          actors TEXT,
          genre TEXT,
          has_details INTEGER NOT NULL DEFAULT 0,
          fetched_at INTEGER NOT NULL DEFAULT 0
        )''');
      final cols = await db.rawQuery('PRAGMA table_info(ratings)');
      final names = {for (final c in cols) c['name'].toString()};
      const added = {
        'plot': 'TEXT',
        'director': 'TEXT',
        'actors': 'TEXT',
        'genre': 'TEXT',
        'has_details': 'INTEGER NOT NULL DEFAULT 0',
      };
      for (final e in added.entries) {
        if (!names.contains(e.key)) {
          await db.execute(
            'ALTER TABLE ratings ADD COLUMN ${e.key} ${e.value}',
          );
        }
      }
    }
    // v3.0.3 migration: the panel_details table (same DDL as
    // [_createSchema]). `IF NOT EXISTS` keeps it idempotent.
    if (oldVersion < 4) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS panel_details(
          kind TEXT NOT NULL,
          item_id TEXT NOT NULL,
          genre TEXT,
          plot TEXT,
          cast TEXT,
          director TEXT,
          rating REAL,
          year INTEGER,
          runtime_secs INTEGER,
          trailer TEXT,
          poster TEXT,
          backdrop TEXT,
          tmdb_id INTEGER,
          fetched_at INTEGER NOT NULL,
          PRIMARY KEY (kind, item_id)
        )''');
    }
    // v3.0.4 migration (B1): the per-title panel `genre` column
    // on vods/series + a one-time backfill from the already-cached
    // panel_details rows (NO network — a title whose detail was
    // never fetched keeps '' and falls back to the category-name
    // classification). The PRAGMA check keeps the ALTER idempotent
    // (a v4 database re-opened mid-upgrade, or a partial schema).
    if (oldVersion < 5) {
      for (final table in const ['vods', 'series']) {
        final cols = await db.rawQuery('PRAGMA table_info($table)');
        // Empty = the table does not exist in this (partial/old)
        // database — nothing to alter; a missing table is created
        // with the genre column by the < 2 branch's schema or by
        // _createSchema on a fresh database.
        if (cols.isEmpty) continue;
        final names = {for (final c in cols) c['name'].toString()};
        if (!names.contains('genre')) {
          await db.execute(
            "ALTER TABLE $table ADD COLUMN genre TEXT NOT NULL DEFAULT ''",
          );
        }
      }
      await _backfillGenresFromPanelDetails(db);
    }
  }

  /// Copies the cached panel genre into the title rows that do not
  /// have one yet (v3.0.4, B1). Pure SQL, no network: the source
  /// is the `panel_details` table only. Used by the v4 → v5
  /// migration AND after every catalog sync ([replaceList] deletes
  /// + re-inserts the vods/series rows, which would otherwise wipe
  /// the lazily-filled genre on every daily refresh). Skips any
  /// table that does not exist (partial/old databases).
  static Future<void> _backfillGenresFromPanelDetails(
    DatabaseExecutor db,
  ) async {
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final existing = {for (final t in tables) t['name'].toString()};
    if (!existing.contains('panel_details')) return;
    if (existing.contains('vods')) {
      await db.execute('''
        UPDATE vods SET genre = COALESCE((
          SELECT genre FROM panel_details
          WHERE kind = 'movie'
            AND item_id = CAST(vods.stream_id AS TEXT)
        ), '')
        WHERE genre = '' AND EXISTS (
          SELECT 1 FROM panel_details
          WHERE kind = 'movie'
            AND item_id = CAST(vods.stream_id AS TEXT)
            AND genre IS NOT NULL AND genre != ''
        )''');
    }
    if (existing.contains('series')) {
      await db.execute('''
        UPDATE series SET genre = COALESCE((
          SELECT genre FROM panel_details
          WHERE kind = 'series'
            AND item_id = CAST(series.series_id AS TEXT)
        ), '')
        WHERE genre = '' AND EXISTS (
          SELECT 1 FROM panel_details
          WHERE kind = 'series'
            AND item_id = CAST(series.series_id AS TEXT)
            AND genre IS NOT NULL AND genre != ''
        )''');
    }
  }

  Future<void> close() => _db.close();

  /// Deletes the per-account DB file (logout / clear-cache).
  static Future<void> deleteFile(XtreamAccount account) async {
    final path = await dbPathFor(account);
    await databaseFactory.deleteDatabase(path);
  }

  // --- Categories -----------------------------------------------------

  Future<List<XtreamCategory>> categories(String kind) async {
    final rows = await _db.query(
      'categories',
      columns: ['category_id', 'name'],
      where: 'kind = ?',
      whereArgs: [kind],
      orderBy: 'name COLLATE NOCASE ASC',
    );
    return [
      for (final r in rows)
        XtreamCategory(
          id: r['category_id'].toString(),
          name: r['name'].toString(),
        ),
    ];
  }

  Future<int> categoryCount(String kind) async {
    final rows = await _db.rawQuery(
      'SELECT COUNT(*) AS n FROM categories WHERE kind = ?',
      [kind],
    );
    return _count(rows);
  }

  Future<List<XtreamCategory>> searchCategories(
    String kind,
    String query, {
    int limit = 100,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final rows = await _db.query(
      'categories',
      columns: ['category_id', 'name'],
      where: 'kind = ? AND name LIKE ? ESCAPE ? COLLATE NOCASE',
      whereArgs: [kind, '%${_escapeLike(q)}%', r'\'],
      orderBy: 'name COLLATE NOCASE ASC',
      limit: limit,
    );
    return [
      for (final r in rows)
        XtreamCategory(
          id: r['category_id'].toString(),
          name: r['name'].toString(),
        ),
    ];
  }

  // --- Counts ---------------------------------------------------------

  Future<int> itemCount(String table) async {
    final rows =
        await _db.rawQuery('SELECT COUNT(*) AS n FROM $table');
    return _count(rows);
  }

  int _count(List<Map<String, Object?>> rows) {
    if (rows.isEmpty) return 0;
    final n = rows.first['n'];
    if (n is int) return n;
    if (n is num) return n.toInt();
    return 0;
  }

  /// Distinct release years across the WHOLE catalog (v3.0.4 —
  /// the year filter dropdown must list years beyond the top-500
  /// grid subset). Newest first; year 0 (unknown) is excluded.
  Future<List<int>> distinctYears() async {
    final rows = await _db.rawQuery('''
      SELECT year FROM vods WHERE year > 0
      UNION
      SELECT year FROM series WHERE year > 0
      ORDER BY year DESC
    ''');
    return [for (final r in rows) _asInt(r['year'])];
  }

  // --- Items per category ----------------------------------------------

  Future<List<Channel>> liveInCategory(String categoryId) async {
    final rows = await _db.rawQuery('''
      SELECT l.stream_id, l.name, l.cover, l.url, l.epg_channel_id,
             COALESCE(c.name, 'أخرى') AS group_name
      FROM live_streams l
      LEFT JOIN categories c
        ON c.kind = 'live' AND c.category_id = l.category_id
      WHERE l.category_id = ?
      ORDER BY l.name COLLATE NOCASE ASC
    ''', [categoryId]);
    return [
      for (final r in rows)
        Channel(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          url: r['url'].toString(),
          streamId: _asInt(r['stream_id']),
          categoryId: categoryId,
          epgChannelId: r['epg_channel_id']?.toString() ?? '',
        ),
    ];
  }

  Future<List<Movie>> vodsInCategory(String categoryId) async {
    final rows = await _db.rawQuery('''
      SELECT v.stream_id, v.name, v.cover, v.rating, v.added, v.url,
             v.genre,
             COALESCE(c.name, 'أفلام') AS group_name
      FROM vods v
      LEFT JOIN categories c
        ON c.kind = 'vod' AND c.category_id = v.category_id
      WHERE v.category_id = ?
      ORDER BY v.name COLLATE NOCASE ASC
    ''', [categoryId]);
    return [
      for (final r in rows)
        Movie(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          url: r['url'].toString(),
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          streamId: _asInt(r['stream_id']),
          categoryId: categoryId,
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  Future<List<SeriesItem>> seriesInCategory(String categoryId) async {
    final rows = await _db.rawQuery('''
      SELECT s.series_id, s.name, s.cover, s.rating, s.added,
             s.genre,
             COALESCE(c.name, 'مسلسلات') AS group_name
      FROM series s
      LEFT JOIN categories c
        ON c.kind = 'series' AND c.category_id = s.category_id
      WHERE s.category_id = ?
      ORDER BY s.name COLLATE NOCASE ASC
    ''', [categoryId]);
    return [
      for (final r in rows)
        SeriesItem(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          seriesId: r['series_id'].toString(),
          episodes: const [],
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          categoryId: categoryId,
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  /// v3.0 — grid source: all movies, top-rated first. Capped
  /// (default 500) — the grid filters/searches in memory on this
  /// set; a text search goes through [searchVods] instead.
  Future<List<Movie>> allVods({int limit = 500}) async {
    final rows = await _db.rawQuery('''
      SELECT v.stream_id, v.name, v.cover, v.rating, v.added, v.url,
             v.category_id, v.genre,
             COALESCE(c.name, 'أفلام') AS group_name
      FROM vods v
      LEFT JOIN categories c
        ON c.kind = 'vod' AND c.category_id = v.category_id
      ORDER BY v.rating DESC, v.added DESC
      LIMIT ?
    ''', [limit]);
    return [
      for (final r in rows)
        Movie(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          url: r['url'].toString(),
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          streamId: _asInt(r['stream_id']),
          categoryId: r['category_id'].toString(),
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  /// v3.0 — grid source: all series, top-rated first (same cap
  /// rule as [allVods]).
  Future<List<SeriesItem>> allSeries({int limit = 500}) async {
    final rows = await _db.rawQuery('''
      SELECT s.series_id, s.name, s.cover, s.rating, s.added,
             s.category_id, s.genre,
             COALESCE(c.name, 'مسلسلات') AS group_name
      FROM series s
      LEFT JOIN categories c
        ON c.kind = 'series' AND c.category_id = s.category_id
      ORDER BY s.rating DESC, s.added DESC
      LIMIT ?
    ''', [limit]);
    return [
      for (final r in rows)
        SeriesItem(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          seriesId: r['series_id'].toString(),
          episodes: const [],
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          categoryId: r['category_id'].toString(),
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  /// v3.0.6 (B2/B3) — full-DB grid filter source: text + rating +
  /// year pushed into SQL over the WHOLE table (NO limit — the old
  /// [allVods]/[allSeries] 500-cap made titles outside the
  /// top-rated/recent window invisible to grid search, e.g. an old
  /// unrated series never matched a text query). Same row mapping
  /// and same ORDER BY as [allVods]/[allSeries], so an empty filter
  /// renders exactly the old grid, extended to the full catalog.
  /// Genre is NOT a SQL condition: LIKE cannot replicate the
  /// [panelGenreMatches] normalization (aliases like "Science
  /// Fiction" → Sci-Fi, Arabic aliases), so [DbLibrary] applies
  /// the genre chip in Dart over these rows. Year uses the stored
  /// column, which [vodRow]/[seriesRow] fill from
  /// [releaseYearFromTitle] at insert time — identical to the old
  /// in-memory year check. Rating matches the old check too
  /// (stored 0 for unrated; `rating >= min` excludes 0 when a
  /// threshold is set, exactly like `panelRating < min`).
  Future<List<Movie>> queryVods({
    String query = '',
    double minRating = 0,
    int year = 0,
  }) async {
    final q = query.trim();
    final conditions = <String>[];
    final args = <Object?>[];
    if (q.isNotEmpty) {
      conditions.add('v.name LIKE ? ESCAPE ? COLLATE NOCASE');
      args.addAll(['%${_escapeLike(q)}%', r'\']);
    }
    if (minRating > 0) {
      conditions.add('v.rating >= ?');
      args.add(minRating);
    }
    if (year != 0) {
      conditions.add('v.year = ?');
      args.add(year);
    }
    final where =
        conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')}';
    final rows = await _db.rawQuery('''
      SELECT v.stream_id, v.name, v.cover, v.rating, v.added, v.url,
             v.category_id, v.genre,
             COALESCE(c.name, 'أفلام') AS group_name
      FROM vods v
      LEFT JOIN categories c
        ON c.kind = 'vod' AND c.category_id = v.category_id
      $where
      ORDER BY v.rating DESC, v.added DESC
    ''', args);
    return [
      for (final r in rows)
        Movie(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          url: r['url'].toString(),
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          streamId: _asInt(r['stream_id']),
          categoryId: r['category_id'].toString(),
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  /// v3.0.6 (B2/B3) — series counterpart of [queryVods].
  Future<List<SeriesItem>> querySeries({
    String query = '',
    double minRating = 0,
    int year = 0,
  }) async {
    final q = query.trim();
    final conditions = <String>[];
    final args = <Object?>[];
    if (q.isNotEmpty) {
      conditions.add('s.name LIKE ? ESCAPE ? COLLATE NOCASE');
      args.addAll(['%${_escapeLike(q)}%', r'\']);
    }
    if (minRating > 0) {
      conditions.add('s.rating >= ?');
      args.add(minRating);
    }
    if (year != 0) {
      conditions.add('s.year = ?');
      args.add(year);
    }
    final where =
        conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')}';
    final rows = await _db.rawQuery('''
      SELECT s.series_id, s.name, s.cover, s.rating, s.added,
             s.category_id, s.genre,
             COALESCE(c.name, 'مسلسلات') AS group_name
      FROM series s
      LEFT JOIN categories c
        ON c.kind = 'series' AND c.category_id = s.category_id
      $where
      ORDER BY s.rating DESC, s.added DESC
    ''', args);
    return [
      for (final r in rows)
        SeriesItem(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          seriesId: r['series_id'].toString(),
          episodes: const [],
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          categoryId: r['category_id'].toString(),
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  /// v3.0.3 — random candidates for the "ملل" picker: same
  /// SELECT/columns and row→Movie mapping as [allVods], but in
  /// random order. The caller examines them in order (rejection
  /// sampling on the panel genre); [limit] caps the candidates.
  /// v3.0.4 (B8): 40 candidates — 8 was too few for rare genres
  /// (a History title rarely lands in 8 random rows).
  Future<List<Movie>> randomVods({int limit = 40}) async {
    final rows = await _db.rawQuery('''
      SELECT v.stream_id, v.name, v.cover, v.rating, v.added, v.url,
             v.category_id, v.genre,
             COALESCE(c.name, 'أفلام') AS group_name
      FROM vods v
      LEFT JOIN categories c
        ON c.kind = 'vod' AND c.category_id = v.category_id
      ORDER BY RANDOM()
      LIMIT ?
    ''', [limit]);
    return [
      for (final r in rows)
        Movie(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          url: r['url'].toString(),
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          streamId: _asInt(r['stream_id']),
          categoryId: r['category_id'].toString(),
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  /// v3.0.3 — random candidates for the "ملل" picker: same
  /// SELECT/columns and row→SeriesItem mapping as [allSeries],
  /// but in random order. v3.0.4 (B8): 40 candidates, same reason
  /// as [randomVods].
  Future<List<SeriesItem>> randomSeries({int limit = 40}) async {
    final rows = await _db.rawQuery('''
      SELECT s.series_id, s.name, s.cover, s.rating, s.added,
             s.category_id, s.genre,
             COALESCE(c.name, 'مسلسلات') AS group_name
      FROM series s
      LEFT JOIN categories c
        ON c.kind = 'series' AND c.category_id = s.category_id
      ORDER BY RANDOM()
      LIMIT ?
    ''', [limit]);
    return [
      for (final r in rows)
        SeriesItem(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          seriesId: r['series_id'].toString(),
          episodes: const [],
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          categoryId: r['category_id'].toString(),
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  // --- Search ----------------------------------------------------------

  Future<List<Channel>> searchLive(String query, {int limit = 100}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final rows = await _db.rawQuery('''
      SELECT l.stream_id, l.name, l.cover, l.url, l.category_id,
             l.epg_channel_id,
             COALESCE(c.name, 'أخرى') AS group_name
      FROM live_streams l
      LEFT JOIN categories c
        ON c.kind = 'live' AND c.category_id = l.category_id
      WHERE l.name LIKE ? ESCAPE ? COLLATE NOCASE
      ORDER BY l.name COLLATE NOCASE ASC
      LIMIT ?
    ''', ['%${_escapeLike(q)}%', r'\', limit]);
    return [
      for (final r in rows)
        Channel(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          url: r['url'].toString(),
          streamId: _asInt(r['stream_id']),
          categoryId: r['category_id'].toString(),
          epgChannelId: r['epg_channel_id']?.toString() ?? '',
        ),
    ];
  }

  /// v3.0.4 (B7): the SELECT now carries `v.stream_id` — before,
  /// a search hit was built with streamId 0, so opening it called
  /// get_vod_info with vod_id=0 and the detail fell back to
  /// OMDb-only. `v.year` is selected too, but [Movie] has no year
  /// field (the year is title-derived via [releaseYearFromTitle]),
  /// so it has no model slot to map into.
  /// v3.0.7 — [limit] is nullable: the default 100 keeps every
  /// existing caller unchanged, while `limit: null` removes the
  /// cap entirely (the comprehensive Search tab must never
  /// truncate a broad query).
  Future<List<Movie>> searchVods(String query, {int? limit = 100}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final args = <Object>['%${_escapeLike(q)}%', r'\'];
    final limitClause = limit == null ? '' : 'LIMIT ?';
    if (limit != null) args.add(limit);
    final rows = await _db.rawQuery('''
      SELECT v.stream_id, v.name, v.cover, v.rating, v.added, v.url,
             v.category_id, v.year, v.genre,
             COALESCE(c.name, 'أفلام') AS group_name
      FROM vods v
      LEFT JOIN categories c
        ON c.kind = 'vod' AND c.category_id = v.category_id
      WHERE v.name LIKE ? ESCAPE ? COLLATE NOCASE
      ORDER BY v.name COLLATE NOCASE ASC
      $limitClause
    ''', args);
    return [
      for (final r in rows)
        Movie(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          url: r['url'].toString(),
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          streamId: _asInt(r['stream_id']),
          categoryId: r['category_id'].toString(),
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  /// v3.0.7 — nullable [limit], same rule as [searchVods]:
  /// default 100 for existing callers, `null` = no cap (Search tab).
  Future<List<SeriesItem>> searchSeries(String query,
      {int? limit = 100}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final args = <Object>['%${_escapeLike(q)}%', r'\'];
    final limitClause = limit == null ? '' : 'LIMIT ?';
    if (limit != null) args.add(limit);
    final rows = await _db.rawQuery('''
      SELECT s.series_id, s.name, s.cover, s.rating, s.added,
             s.category_id, s.genre,
             COALESCE(c.name, 'مسلسلات') AS group_name
      FROM series s
      LEFT JOIN categories c
        ON c.kind = 'series' AND c.category_id = s.category_id
      WHERE s.name LIKE ? ESCAPE ? COLLATE NOCASE
      ORDER BY s.name COLLATE NOCASE ASC
      $limitClause
    ''', args);
    return [
      for (final r in rows)
        SeriesItem(
          name: r['name'].toString(),
          group: r['group_name'].toString(),
          logo: r['cover'].toString(),
          seriesId: r['series_id'].toString(),
          episodes: const [],
          rating: _asDouble(r['rating']),
          added: _asInt(r['added']),
          categoryId: r['category_id'].toString(),
          genre: r['genre']?.toString() ?? '',
        ),
    ];
  }

  static String _escapeLike(String q) =>
      q.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  static double _asDouble(Object? v) {
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0;
  }

  static int _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString()) ?? 0;
  }

  // --- Curated rails (pure SQL — computed once per data change,
  // never in build()) ------------------------------------------------

  static const _railMovieSelect = '''
      SELECT 'movie' AS kind, v.stream_id AS id, v.name, v.cover,
             v.rating, v.year, v.added, v.category_id,
             COALESCE(c.name, 'أفلام') AS category_name,
             v.url, c.genre AS genre, v.genre AS panel_genre
      FROM vods v
      LEFT JOIN categories c
        ON c.kind = 'vod' AND c.category_id = v.category_id''';

  static const _railSeriesSelect = '''
      SELECT 'series' AS kind, s.series_id AS id, s.name, s.cover,
             s.rating, s.year, s.added, s.category_id,
             COALESCE(c.name, 'مسلسلات') AS category_name,
             '' AS url, c.genre AS genre, s.genre AS panel_genre
      FROM series s
      LEFT JOIN categories c
        ON c.kind = 'series' AND c.category_id = s.category_id''';

  Future<List<CuratedEntry>> _rail({
    bool ratedOnly = false,
    String? genre,
    required String orderBy,
    int limit = curatedRailMax,
  }) async {
    final where = <String>[];
    final args = <Object?>[];
    if (ratedOnly) where.add('rating > 0');
    if (genre != null) {
      where.add('genre = ?');
      args.add(genre);
    }
    final whereSql = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final rows = await _db.rawQuery('''
      SELECT kind, id, name, cover, rating, year, added, category_id,
             category_name, url, panel_genre
      FROM ($_railMovieSelect UNION ALL $_railSeriesSelect)
      $whereSql
      ORDER BY $orderBy
      LIMIT ?
    ''', [...args, limit]);
    return [for (final r in rows) _rowToEntry(r)];
  }

  CuratedEntry _rowToEntry(Map<String, Object?> r) {
    final kind = r['kind'].toString();
    final name = r['name'].toString();
    final group = r['category_name'].toString();
    final cover = r['cover'].toString();
    final rating = _asDouble(r['rating']);
    final added = _asInt(r['added']);
    final categoryId = r['category_id'].toString();
    // v3.0.4 (B1): the per-title panel genre ('' when unknown).
    final panelGenre = r['panel_genre']?.toString() ?? '';
    if (kind == 'series') {
      return CuratedEntry.series(SeriesItem(
        name: name,
        group: group,
        logo: cover,
        seriesId: r['id'].toString(),
        episodes: const [],
        rating: rating,
        added: added,
        categoryId: categoryId,
        genre: panelGenre,
      ));
    }
    return CuratedEntry.movie(Movie(
      name: name,
      group: group,
      logo: cover,
      url: r['url'].toString(),
      rating: rating,
      added: added,
      streamId: _asInt(r['id']),
      categoryId: categoryId,
      genre: panelGenre,
    ));
  }

  /// الأكثر رواجاً — rating desc, tie-break `added` desc. Unrated
  /// items sink to the bottom (same semantics as [sortByRating]).
  Future<List<CuratedEntry>> trending({int limit = curatedRailMax}) =>
      _rail(orderBy: 'rating DESC, added DESC', limit: limit);

  /// الأعلى تقييماً — rated items only, rating desc.
  Future<List<CuratedEntry>> topRated({int limit = curatedRailMax}) =>
      _rail(ratedOnly: true, orderBy: 'rating DESC, added DESC',
          limit: limit);

  /// الأحدث — RELEASE YEAR desc, tie-break `added` desc (v2.0).
  /// Year 0 (unknown) sinks to the bottom naturally.
  Future<List<CuratedEntry>> newest({int limit = curatedRailMax}) =>
      _rail(orderBy: 'year DESC, added DESC', limit: limit);

  /// One genre rail ([VodGenre.name] as stored on the category).
  Future<List<CuratedEntry>> genreRail(
    VodGenre genre, {
    int limit = curatedRailMax,
  }) =>
      _rail(
        genre: genre.name,
        orderBy: 'rating DESC, added DESC',
        limit: limit,
      );

  /// Hero = the single highest-rated item (movie or series).
  Future<CuratedEntry?> hero() async {
    final top = await topRated(limit: 1);
    return top.isEmpty ? null : top.first;
  }

  /// v3.0 — hero carousel pool: top-rated (30) + newest-by-year
  /// (30) + trending (30), merged in that priority order. The
  /// daily 10 are picked from this pool by [selectHeroCarousel]
  /// (lib/hero.dart) — this method only builds the pool.
  Future<List<CuratedEntry>> heroPool() async {
    final pool = <CuratedEntry>[];
    pool.addAll(await topRated(limit: 30));
    pool.addAll(await newest(limit: 30));
    pool.addAll(await trending(limit: 30));
    return pool;
  }

  /// All rails at once (one call for the home tab): trending,
  /// top-rated, newest, then one rail per genre that has items.
  /// Rails with no items are omitted — same rule as
  /// [buildCuratedRails].
  Future<List<CuratedRail>> allRails() async {
    final rails = <CuratedRail>[];
    final hasAnyRating = await _db.rawQuery(
        'SELECT 1 FROM vods WHERE rating > 0 UNION ALL '
        'SELECT 1 FROM series WHERE rating > 0 LIMIT 1');
    if (hasAnyRating.isNotEmpty) {
      final t = await trending();
      if (t.isNotEmpty) {
        rails.add(CuratedRail(title: 'الأكثر رواجاً', entries: t));
      }
      final r = await topRated();
      if (r.isNotEmpty) {
        rails.add(CuratedRail(title: 'الأعلى تقييماً', entries: r));
      }
    }
    final hasAnyAdded = await _db.rawQuery(
        'SELECT 1 FROM vods WHERE added > 0 UNION ALL '
        'SELECT 1 FROM series WHERE added > 0 LIMIT 1');
    if (hasAnyAdded.isNotEmpty) {
      final n = await newest();
      if (n.isNotEmpty) {
        rails.add(CuratedRail(title: 'الأحدث', entries: n));
      }
    }
    for (final genre in vodGenreRailOrder) {
      final items = await genreRail(genre);
      if (items.isEmpty) continue;
      rails.add(CuratedRail(title: vodGenreLabel(genre), entries: items));
    }
    return rails;
  }

  // --- Episodes -------------------------------------------------------

  Future<List<Episode>> episodesForSeries(int seriesId) async {
    final rows = await _db.query(
      'episodes',
      where: 'series_id = ?',
      whereArgs: [seriesId],
      orderBy: 'season ASC, episode_num ASC, title COLLATE NOCASE ASC',
    );
    return [
      for (final r in rows)
        Episode(
          name: r['title'].toString(),
          season: _asInt(r['season']),
          episode: _asInt(r['episode_num']),
          logo: '',
          url: r['url'].toString(),
        ),
    ];
  }

  Future<bool> hasEpisodes(int seriesId) async {
    final rows = await _db.rawQuery(
      'SELECT COUNT(*) AS n FROM episodes WHERE series_id = ?',
      [seriesId],
    );
    return _count(rows) > 0;
  }

  /// Atomic replace of a series' episodes (delete + insert in one
  /// transaction — a killed write never leaves half a season).
  Future<void> saveEpisodes(
    int seriesId,
    List<Map<String, Object?>> rows,
  ) async {
    await _db.transaction((txn) async {
      await txn.delete(
        'episodes',
        where: 'series_id = ?',
        whereArgs: [seriesId],
      );
      final batch = txn.batch();
      for (final row in rows) {
        batch.insert('episodes', row,
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  // --- Continue Watching (v3.0) -------------------------------------

  /// Saves (upserts) a resume position. Positions under 5 seconds
  /// are dropped (the user barely started); positions at/over 95%
  /// delete the row (the item is finished — it leaves Continue
  /// Watching). Live channels are never saved here — callers only
  /// ever pass movies/episodes.
  Future<void> saveResume(ResumeEntry entry) async {
    if (entry.positionMs < 5000) return;
    if (entry.isFinished) {
      await deleteResume(entry.kind, entry.itemId);
      return;
    }
    await _db.insert(
      'resume',
      entry.toRow(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Most-recent-first resume list, capped at [limit] (20). Only
  /// rows with a real position and duration are returned.
  Future<List<ResumeEntry>> resumeList({int limit = 20}) async {
    final rows = await _db.query(
      'resume',
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return [
      for (final r in rows)
        if (((r['position_ms'] as num?)?.toInt() ?? 0) > 0)
          ResumeEntry.fromRow(r),
    ];
  }

  Future<void> deleteResume(String kind, String itemId) async {
    await _db.delete(
      'resume',
      where: 'kind = ? AND item_id = ?',
      whereArgs: [kind, itemId],
    );
  }

  Future<void> clearResume() async {
    await _db.delete('resume');
  }

  // --- OMDb cache (v3.0) ---------------------------------------------

  /// Cached IMDb rating for a title key, or null on a miss.
  Future<double?> cachedRating(String titleKey) async {
    final rows = await _db.query(
      'ratings',
      columns: ['rating'],
      where: 'title_key = ?',
      whereArgs: [titleKey],
    );
    if (rows.isEmpty) return null;
    final v = rows.first['rating'];
    if (v is num) return v.toDouble();
    return null;
  }

  /// Cached runtime for a title key, or null on a miss.
  Future<Duration?> cachedRuntime(String titleKey) async {
    final rows = await _db.query(
      'ratings',
      columns: ['runtime_ms'],
      where: 'title_key = ?',
      whereArgs: [titleKey],
    );
    if (rows.isEmpty) return null;
    final v = rows.first['runtime_ms'];
    if (v is num && v.toInt() > 0) {
      return Duration(milliseconds: v.toInt());
    }
    return null;
  }

  /// Stores rating (+ optional runtime) for a title key.
  ///
  /// MERGE, not replace (v3.0.1): a plain `replace` would wipe the
  /// persisted detail columns (plot/director/actors/genre) and the
  /// `has_details` marker. Only rating / runtime / fetched_at are
  /// touched; a null runtime keeps the previously stored one.
  Future<void> saveCachedRating(
    String titleKey,
    double rating, {
    int? runtimeMs,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.rawInsert(
      '''
      INSERT INTO ratings(title_key, rating, runtime_ms, fetched_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(title_key) DO UPDATE SET
        rating = excluded.rating,
        runtime_ms = COALESCE(excluded.runtime_ms, ratings.runtime_ms),
        fetched_at = excluded.fetched_at
      ''',
      [titleKey, rating, runtimeMs, now],
    );
  }

  /// Stores a runtime when no rating came with it. The rating
  /// column stays NULL (not 0) when no rating is known — a stored
  /// 0 would wrongly suppress the panel rating (see [RatingsService]).
  /// MERGE (v3.0.1): only runtime / fetched_at are touched, so a
  /// stored rating and any stored details survive.
  Future<void> saveCachedRuntime(String titleKey, Duration runtime) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.rawInsert(
      '''
      INSERT INTO ratings(title_key, runtime_ms, fetched_at)
      VALUES (?, ?, ?)
      ON CONFLICT(title_key) DO UPDATE SET
        runtime_ms = excluded.runtime_ms,
        fetched_at = excluded.fetched_at
      ''',
      [titleKey, runtime.inMilliseconds, now],
    );
  }

  /// Full persisted OMDb detail payload for a title key, or null.
  /// Returns non-null ONLY when `has_details == 1` — a rating-only
  /// row is never mistaken for a details row. Individual fields
  /// may still be null when OMDb returned "N/A" for them.
  Future<OmdbTitle?> cachedDetails(String titleKey) async {
    final rows = await _db.query(
      'ratings',
      where: 'title_key = ?',
      whereArgs: [titleKey],
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    if ((r['has_details'] as num?)?.toInt() != 1) return null;
    final runtimeMs = r['runtime_ms'];
    return OmdbTitle(
      imdbRating: (r['rating'] as num?)?.toDouble(),
      runtime: runtimeMs is num && runtimeMs.toInt() > 0
          ? Duration(milliseconds: runtimeMs.toInt())
          : null,
      plot: r['plot'] as String?,
      director: r['director'] as String?,
      actors: r['actors'] as String?,
      genre: r['genre'] as String?,
    );
  }

  /// Stores the FULL OMDb payload for a title key and marks the
  /// row as holding details (`has_details = 1`). A null rating /
  /// runtime in the new payload keeps the previously stored value
  /// (OMDb "N/A" must not wipe a known rating); the text fields
  /// are overwritten with the fresh payload (possibly null).
  Future<void> saveCachedDetails(
    String titleKey,
    OmdbTitle details,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.rawInsert(
      '''
      INSERT INTO ratings(
        title_key, rating, runtime_ms, plot, director, actors,
        genre, has_details, fetched_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?)
      ON CONFLICT(title_key) DO UPDATE SET
        rating = COALESCE(excluded.rating, ratings.rating),
        runtime_ms = COALESCE(excluded.runtime_ms, ratings.runtime_ms),
        plot = excluded.plot,
        director = excluded.director,
        actors = excluded.actors,
        genre = excluded.genre,
        has_details = 1,
        fetched_at = excluded.fetched_at
      ''',
      [
        titleKey,
        details.imdbRating,
        details.runtime?.inMilliseconds,
        details.plot,
        details.director,
        details.actors,
        details.genre,
        now,
      ],
    );
  }

  // --- Panel details cache (v3.0.3) ----------------------------------

  /// Cached panel detail for one item, or null on a miss.
  Future<PanelDetail?> cachedPanelDetail(
    String kind,
    String itemId,
  ) async {
    final rows = await _db.query(
      'panel_details',
      where: 'kind = ? AND item_id = ?',
      whereArgs: [kind, itemId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return PanelDetail.fromRow(rows.first);
  }

  /// Stores (upserts) a panel detail for one item.
  ///
  /// v3.0.4 (B1): when the detail carries a genre, it is ALSO
  /// written into the title's vods/series row — that column is
  /// what the tab genre filter and the "ملل" picker read, so a
  /// fetched detail makes the title matchable without a second
  /// lookup. The write is a plain UPDATE (no network).
  Future<void> savePanelDetail(
    String kind,
    String itemId,
    PanelDetail detail,
  ) async {
    final row = detail.toRow();
    row['kind'] = kind;
    row['item_id'] = itemId;
    row['fetched_at'] = DateTime.now().millisecondsSinceEpoch;
    await _db.insert(
      'panel_details',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    final genre = detail.genre?.trim() ?? '';
    if (genre.isEmpty) return;
    final table = switch (kind) {
      'movie' => 'vods',
      'series' => 'series',
      _ => null,
    };
    if (table == null) return;
    final idColumn = kind == 'movie' ? 'stream_id' : 'series_id';
    final id = int.tryParse(itemId);
    if (id == null) return;
    // The title table may not exist in a minimal/old database (the
    // v3 fixture in v303_test has no vods/series tables) — an UPDATE
    // on a missing table throws, while an UPDATE on a missing row is
    // a harmless no-op, so skip when the table is absent.
    final exists = await _db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      [table],
    );
    if (exists.isEmpty) return;
    await _db.rawUpdate(
      'UPDATE $table SET genre = ? WHERE $idColumn = ?',
      [genre, id],
    );
  }

  // --- Favorites (v3.0) ---------------------------------------------

  Future<bool> isFavorite(String kind, String itemId) async {
    final rows = await _db.query(
      'favorites',
      columns: ['item_id'],
      where: 'kind = ? AND item_id = ?',
      whereArgs: [kind, itemId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Toggles the item; returns true when it is a favorite now.
  Future<bool> toggleFavorite(FavoriteItem item) async {
    if (await isFavorite(item.kind, item.itemId)) {
      await _db.delete(
        'favorites',
        where: 'kind = ? AND item_id = ?',
        whereArgs: [item.kind, item.itemId],
      );
      return false;
    }
    await _db.insert(
      'favorites',
      item.toRow(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  /// Most-recently-favorited first.
  Future<List<FavoriteItem>> favoriteList() async {
    final rows = await _db.query(
      'favorites',
      orderBy: 'added_at DESC',
    );
    return [for (final r in rows) FavoriteItem.fromRow(r)];
  }

  // --- Sync state ------------------------------------------------------

  Future<String?> getSyncValue(String key) async {
    final rows = await _db.query(
      'sync_state',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
    );
    if (rows.isEmpty) return null;
    return rows.first['value'].toString();
  }

  Future<void> setSyncValue(String key, String value) async {
    await _db.insert(
      'sync_state',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Set<String>> completeLists() async {
    final rows = await _db.query('sync_state', columns: ['key', 'value']);
    return {
      for (final r in rows)
        if (r['value'].toString().startsWith('complete:'))
          r['key'].toString(),
    };
  }

  /// Latest `complete:<epochMs>` across the 6 catalog lists, or
  /// null when no catalog list has ever completed (v3.0.1 — the
  /// daily auto-refresh decision). The EPG marker is deliberately
  /// excluded: an EPG download must not reset the catalog clock.
  /// `failed:` markers are ignored.
  Future<int?> lastSyncMs() async {
    final rows = await _db.query('sync_state', columns: ['key', 'value']);
    int? latest;
    for (final r in rows) {
      if (!SyncLists.all.contains(r['key'].toString())) continue;
      final v = r['value'].toString();
      if (!v.startsWith('complete:')) continue;
      final ms = int.tryParse(v.substring('complete:'.length));
      if (ms != null && (latest == null || ms > latest)) latest = ms;
    }
    return latest;
  }

  Future<void> clearSyncState() async {
    await _db.delete('sync_state');
  }

  /// Atomically replaces one sync list's rows (delete + insert in a
  /// single transaction) and marks the list complete. A failure
  /// rolls the whole transaction back — the old data stays, the list
  /// stays incomplete, and the next sync retries it (resume, never
  /// restart from 0). Returns the number of rows inserted.
  Future<int> replaceList(
    String listKey,
    List<Map<String, Object?>> rows,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final table = switch (listKey) {
      SyncLists.liveCategories ||
      SyncLists.vodCategories ||
      SyncLists.seriesCategories =>
        'categories',
      SyncLists.liveStreams => 'live_streams',
      SyncLists.vodStreams => 'vods',
      SyncLists.series => 'series',
      _ => throw ArgumentError('Unknown sync list: $listKey'),
    };
    await _db.transaction((txn) async {
      switch (listKey) {
        case SyncLists.liveCategories:
          await txn.delete('categories',
              where: 'kind = ?', whereArgs: ['live']);
        case SyncLists.vodCategories:
          await txn.delete('categories',
              where: 'kind = ?', whereArgs: ['vod']);
        case SyncLists.seriesCategories:
          await txn.delete('categories',
              where: 'kind = ?', whereArgs: ['series']);
        case SyncLists.liveStreams:
          await txn.delete('live_streams');
        case SyncLists.vodStreams:
          await txn.delete('vods');
        case SyncLists.series:
          await txn.delete('series');
      }
      final batch = txn.batch();
      for (final row in rows) {
        batch.insert(table, row,
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
      // v3.0.4 (B1): a catalog sync re-inserts every vods/series
      // row (genre '' from the sync models) — restore the cached
      // panel genres from panel_details so the tab filter and the
      // "ملل" picker keep working after a daily refresh.
      if (listKey == SyncLists.vodStreams ||
          listKey == SyncLists.series) {
        await _backfillGenresFromPanelDetails(txn);
      }
      await txn.insert(
        'sync_state',
        {'key': listKey, 'value': 'complete:$now'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
    return rows.length;
  }

  // --- EPG --------------------------------------------------------------

  /// Epoch ms of the last bulk EPG download, or 0 when never done.
  Future<int> epgDownloadedAtMs() async {
    final v = await getSyncValue(SyncLists.epg);
    if (v == null) return 0;
    return int.tryParse(v.split(':').last) ?? 0;
  }

  Future<void> setEpgDownloadedAtMs(int ms) async {
    await setSyncValue(SyncLists.epg, 'complete:$ms');
  }

  /// Atomic replace of the whole EPG (channels + programmes).
  Future<void> replaceEpg(
    List<Map<String, Object?>> channels,
    List<Map<String, Object?>> programmes,
  ) async {
    await _db.transaction((txn) async {
      await txn.delete('epg_channels');
      await txn.delete('epg_programmes');
      final batch = txn.batch();
      for (final c in channels) {
        batch.insert('epg_channels', c,
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final p in programmes) {
        batch.insert('epg_programmes', p);
      }
      await batch.commit(noResult: true);
    });
  }

  /// Programmes for one channel in a time window (epoch seconds).
  Future<List<Map<String, Object?>>> epgForChannel(
    String channelId,
    int fromSeconds,
    int toSeconds,
  ) async {
    return _db.query(
      'epg_programmes',
      where: 'channel_id = ? AND stop > ? AND start < ?',
      whereArgs: [channelId, fromSeconds, toSeconds],
      orderBy: 'start ASC',
    );
  }

  /// Resolves the EPG channel id to use for [channel] (v3.0.2):
  /// the stored `epg_channel_id` when the row has one, else a
  /// NAME match against `epg_channels.display_name` (trimmed,
  /// case-insensitive — see [resolveEpgChannelId]), else null.
  /// Existing DB rows carry '' until the next daily sync, so the
  /// name fallback is what makes EPG work immediately after the
  /// update. Never throws: a failed lookup reads as "no EPG".
  Future<String?> resolveEpgChannelIdFor(Channel channel) async {
    final stored = channel.epgChannelId.trim();
    if (stored.isNotEmpty) return stored;
    if (channel.name.trim().isEmpty) return null;
    try {
      final rows = await _db.query(
        'epg_channels',
        columns: ['channel_id', 'display_name'],
      );
      return resolveEpgChannelId(
        storedId: '',
        channelName: channel.name,
        epgChannels: rows,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Normalizes an EPG display name for matching: trimmed +
/// lowercased (case-insensitive per the v3.0.2 spec).
String normalizeEpgDisplayName(String name) => name.trim().toLowerCase();

/// Pure EPG channel-id resolver (v3.0.2, unit-tested without a
/// database). [epgChannels] are `epg_channels` rows
/// (`channel_id`, `display_name`).
///
/// - Stored-id path: a non-empty [storedId] wins as-is (it is the
///   panel's own id for this stream).
/// - Name-fallback path: otherwise the channel NAME is matched
///   against `display_name` (normalized: trim + case-insensitive).
/// - No match (or an empty name) → null: the caller shows the
///   standard no-data line and playback is never blocked.
String? resolveEpgChannelId({
  required String storedId,
  required String channelName,
  required List<Map<String, Object?>> epgChannels,
}) {
  final stored = storedId.trim();
  if (stored.isNotEmpty) return stored;
  final want = normalizeEpgDisplayName(channelName);
  if (want.isEmpty) return null;
  for (final row in epgChannels) {
    final id = '${row['channel_id'] ?? ''}'.trim();
    if (id.isEmpty) continue;
    if (normalizeEpgDisplayName('${row['display_name'] ?? ''}') == want) {
      return id;
    }
  }
  return null;
}
