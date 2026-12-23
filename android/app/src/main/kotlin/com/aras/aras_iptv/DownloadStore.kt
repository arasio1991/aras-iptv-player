package com.aras.aras_iptv

import android.content.ContentValues
import android.content.Context
import android.content.SharedPreferences
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper

/**
 * Downloads persistence (v3.1.0).
 *
 * The native foreground service owns this database — Dart NEVER
 * opens it directly; it reads snapshots through the MethodChannel.
 * That keeps all queue mutations in one place (the service) and
 * avoids SQLite contention between the Flutter engine and the
 * service thread.
 *
 * SECURITY: the `url` column holds the panel stream URL, which
 * contains the account credentials. It is never logged and never
 * returned to Dart — [allPublic] strips it.
 */
data class DownloadRow(
    val id: String,
    val mediaKey: String,
    val kind: String,
    val title: String,
    val fileName: String,
    val status: String,
    val reason: String,
    val downloaded: Long,
    val total: Long,
    val enqueuedAt: Long,
    val localUri: String,
    val seriesTitle: String,
    val season: Int,
    val episode: Int,
    // Credentials-bearing; native-side only, never exposed.
    val url: String,
)

class DownloadStore(context: Context) :
    SQLiteOpenHelper(context, "aras_downloads.db", null, 1) {

    companion object {
        const val STATUS_QUEUED = "queued"
        const val STATUS_DOWNLOADING = "downloading"
        const val STATUS_PAUSED = "paused"
        const val STATUS_COMPLETED = "completed"
        const val STATUS_ERROR = "error"
    }

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        // MainActivity and the service hold SEPARATE helper
        // instances on the same file: a busy timeout (instead of
        // the default fail-fast lock) makes short cross-instance
        // contention resolve instead of throwing SQLITE_BUSY.
        //
        // v3.1.2: this PRAGMA must NOT go through execSQL. On the
        // user's device every database open in v3.1.0/v3.1.1 failed
        // with "Queries can be performed using SQLiteDatabase query
        // or rawQuery methods only" before any SELECT ran, and this
        // execSQL PRAGMA is the only non-query statement in the
        // shared open path (every SELECT already uses rawQuery).
        // Apply it through the query API instead, and never let a
        // best-effort PRAGMA failure break database access: if the
        // query API rejects a setter PRAGMA on some device, the
        // timeout simply does not apply and contention reverts to
        // the default fail-fast lock, surfacing as a diagnosable
        // SQLITE_BUSY instead of a total failure.
        try {
            val c = db.rawQuery("PRAGMA busy_timeout = 5000", null)
            c?.close()
        } catch (_: Exception) {
            // Best-effort only; see comment above.
        }
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """CREATE TABLE downloads(
                id TEXT PRIMARY KEY,
                media_key TEXT NOT NULL UNIQUE,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                file_name TEXT NOT NULL,
                status TEXT NOT NULL,
                reason TEXT NOT NULL DEFAULT '',
                downloaded INTEGER NOT NULL DEFAULT 0,
                total INTEGER NOT NULL DEFAULT 0,
                enqueued_at INTEGER NOT NULL,
                local_uri TEXT NOT NULL DEFAULT '',
                series_title TEXT NOT NULL DEFAULT '',
                season INTEGER NOT NULL DEFAULT 0,
                episode INTEGER NOT NULL DEFAULT 0,
                url TEXT NOT NULL DEFAULT ''
            )"""
        )
        db.execSQL("CREATE INDEX idx_dl_status ON downloads(status, enqueued_at)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // v1 — nothing to migrate yet.
    }

    /** Inserts, or returns the existing id when [mediaKey] is already queued. */
    @Synchronized
    fun insertIfAbsent(row: DownloadRow): String {
        val db = writableDatabase
        val existing = db.rawQuery(
            "SELECT id FROM downloads WHERE media_key = ?",
            arrayOf(row.mediaKey),
        )
        existing.use {
            if (it.moveToFirst()) return it.getString(0)
        }
        val values = ContentValues().apply {
            put("id", row.id)
            put("media_key", row.mediaKey)
            put("kind", row.kind)
            put("title", row.title)
            put("file_name", row.fileName)
            put("status", row.status)
            put("reason", row.reason)
            put("downloaded", row.downloaded)
            put("total", row.total)
            put("enqueued_at", row.enqueuedAt)
            put("local_uri", row.localUri)
            put("series_title", row.seriesTitle)
            put("season", row.season)
            put("episode", row.episode)
            put("url", row.url)
        }
        db.insertWithOnConflict(
            "downloads", null, values, SQLiteDatabase.CONFLICT_IGNORE,
        )
        return row.id
    }

    @Synchronized
    fun getById(id: String): DownloadRow? {
        val db = readableDatabase
        val c = db.rawQuery("SELECT * FROM downloads WHERE id = ?", arrayOf(id))
        c.use {
            if (!it.moveToFirst()) return null
            return rowFromCursor(it)
        }
    }

    @Synchronized
    fun getByMediaKey(mediaKey: String): DownloadRow? {
        val db = readableDatabase
        val c = db.rawQuery(
            "SELECT * FROM downloads WHERE media_key = ?",
            arrayOf(mediaKey),
        )
        c.use {
            if (!it.moveToFirst()) return null
            return rowFromCursor(it)
        }
    }

    /** All rows, oldest first. [includeUrl] is false for Dart snapshots. */
    @Synchronized
    fun getAll(includeUrl: Boolean = false): List<DownloadRow> {
        val db = readableDatabase
        val c = db.rawQuery(
            "SELECT * FROM downloads ORDER BY enqueued_at ASC",
            null,
        )
        c.use {
            val out = ArrayList<DownloadRow>()
            while (it.moveToNext()) {
                val row = rowFromCursor(it)
                out.add(if (includeUrl) row else row.copy(url = ""))
            }
            return out
        }
    }

    /** Next item to start: oldest queued row. */
    @Synchronized
    fun nextQueued(): DownloadRow? {
        val db = readableDatabase
        val c = db.rawQuery(
            "SELECT * FROM downloads WHERE status = ? ORDER BY enqueued_at ASC LIMIT 1",
            arrayOf(STATUS_QUEUED),
        )
        c.use {
            if (!it.moveToFirst()) return null
            return rowFromCursor(it)
        }
    }

    @Synchronized
    fun activeRow(): DownloadRow? {
        val db = readableDatabase
        val c = db.rawQuery(
            "SELECT * FROM downloads WHERE status = ? LIMIT 1",
            arrayOf(STATUS_DOWNLOADING),
        )
        c.use {
            if (!it.moveToFirst()) return null
            return rowFromCursor(it)
        }
    }

    @Synchronized
    fun hasUnfinished(): Boolean {
        val db = readableDatabase
        val c = db.rawQuery(
            "SELECT COUNT(*) FROM downloads WHERE status IN (?,?,?)",
            arrayOf(STATUS_QUEUED, STATUS_DOWNLOADING, STATUS_PAUSED),
        )
        c.use {
            if (!it.moveToFirst()) return false
            return it.getLong(0) > 0
        }
    }

    @Synchronized
    fun updateStatus(
        id: String,
        status: String,
        reason: String = "",
        downloaded: Long? = null,
        total: Long? = null,
        localUri: String? = null,
    ) {
        val values = ContentValues().apply {
            put("status", status)
            put("reason", reason)
            if (downloaded != null) put("downloaded", downloaded)
            if (total != null) put("total", total)
            if (localUri != null) put("local_uri", localUri)
        }
        writableDatabase.update("downloads", values, "id = ?", arrayOf(id))
    }

    @Synchronized
    fun updateProgress(id: String, downloaded: Long, total: Long) {
        val values = ContentValues().apply {
            put("downloaded", downloaded)
            put("total", total)
        }
        writableDatabase.update("downloads", values, "id = ?", arrayOf(id))
    }

    @Synchronized
    fun deleteRow(id: String) {
        writableDatabase.delete("downloads", "id = ?", arrayOf(id))
    }

    private fun rowFromCursor(
        c: android.database.Cursor,
    ): DownloadRow {
        fun s(name: String): String {
            val i = c.getColumnIndex(name)
            return if (i < 0 || c.isNull(i)) "" else c.getString(i)
        }
        fun l(name: String): Long {
            val i = c.getColumnIndex(name)
            return if (i < 0 || c.isNull(i)) 0L else c.getLong(i)
        }
        fun n(name: String): Int {
            val i = c.getColumnIndex(name)
            return if (i < 0 || c.isNull(i)) 0 else c.getInt(i)
        }
        return DownloadRow(
            id = s("id"),
            mediaKey = s("media_key"),
            kind = s("kind"),
            title = s("title"),
            fileName = s("file_name"),
            status = s("status"),
            reason = s("reason"),
            downloaded = l("downloaded"),
            total = l("total"),
            enqueuedAt = l("enqueued_at"),
            localUri = s("local_uri"),
            seriesTitle = s("series_title"),
            season = n("season"),
            episode = n("episode"),
            url = s("url"),
        )
    }
}

/** Stage file for a queue id (shared by the service and the activity). */
fun downloadStageFile(context: Context, id: String): java.io.File {
    val dir = java.io.File(context.filesDir, "downloads_stage")
    if (!dir.exists()) dir.mkdirs()
    return java.io.File(dir, "$id.part")
}

/** Download settings: owned natively, read/written via the channel. */
class DownloadPrefs(context: Context) {
    private val prefs: SharedPreferences =
        context.getSharedPreferences("aras_downloads_prefs", Context.MODE_PRIVATE)

    var wifiOnly: Boolean
        get() = prefs.getBoolean("wifi_only", true)
        set(v) { prefs.edit().putBoolean("wifi_only", v).apply() }

    var folderTreeUri: String?
        get() = prefs.getString("folder_tree_uri", null)
        set(v) {
            if (v == null) prefs.edit().remove("folder_tree_uri").apply()
            else prefs.edit().putString("folder_tree_uri", v).apply()
        }

    var folderLabel: String?
        get() = prefs.getString("folder_label", null)
        set(v) {
            if (v == null) prefs.edit().remove("folder_label").apply()
            else prefs.edit().putString("folder_label", v).apply()
        }
}
