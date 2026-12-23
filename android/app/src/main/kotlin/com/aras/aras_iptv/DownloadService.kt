package com.aras.aras_iptv

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.provider.DocumentsContract
import android.provider.MediaStore
import androidx.core.app.NotificationCompat
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.ExecutorService

/**
 * Downloads foreground service (v3.1.0) — the HARD background
 * requirement: a queue must keep running for 10+ hours with the
 * app closed. A foreground service (persistent notification +
 * partial wakelock while actively downloading) survives the app
 * being swiped away; the queue state lives in SQLite, so even a
 * force-stop or OS kill is recovered on next launch (MainActivity
 * `restore`) or on boot ([DownloadReceiver]).
 *
 * STRICTLY SEQUENTIAL: one active download, the rest queued.
 * One HTTP request per item (+ one Range resume request per
 * reconnect) — no request storms near the panel's flood block.
 *
 * RESUME: the stream host honors HTTP Range (proven by a user
 * seek test: an 80% seek resumed in ~5s). A partial stage file +
 * byte offset are kept, and a reconnect sends
 * `Range: bytes=<offset>-`. Defensive fallback: a 200 answer to
 * a Range request (server ignored it) restarts the same file
 * from zero; a 416 does the same. No guessing, no lost progress
 * when 206 works.
 *
 * STAGING: partials live in app-private filesDir (never visible,
 * never playable). Only a clean close (+ size check when the
 * server gave a total) publishes the file — to the user's SAF
 * folder, or to public Downloads/ArasIPTV via MediaStore — so a
 * `.part` never masquerades as a finished movie.
 *
 * SECURITY: stream URLs contain account credentials. They are
 * never logged, never put in notifications, never returned to
 * Dart. Logs carry ids, statuses and byte counts only.
 */
class DownloadService : Service() {

    companion object {
        const val ACTION_NUDGE = "aras.downloads.NUDGE"
        const val ACTION_PAUSE = "aras.downloads.PAUSE"
        const val ACTION_RESUME = "aras.downloads.RESUME"
        const val ACTION_CANCEL = "aras.downloads.CANCEL"
        const val ACTION_DELETE = "aras.downloads.DELETE"
        const val ACTION_RETRY = "aras.downloads.RETRY"
        const val EXTRA_ID = "id"

        const val NOTIF_ID = 3101
        const val CHANNEL_ID = "aras_downloads"

        const val REASON_USER = "user"
        const val REASON_NETWORK = "network"

        fun startIfNeeded(context: Context) {
            val intent = Intent(context, DownloadService::class.java)
                .setAction(ACTION_NUDGE)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun controlIntent(context: Context, action: String, id: String): Intent =
            Intent(context, DownloadService::class.java)
                .setAction(action)
                .putExtra(EXTRA_ID, id)

        fun mimeFor(ext: String): String = when (ext.lowercase()) {
            "mp4" -> "video/mp4"
            "mkv" -> "video/x-matroska"
            "avi" -> "video/x-msvideo"
            "mov" -> "video/quicktime"
            "webm" -> "video/webm"
            else -> "video/*"
        }

        /** Result of [enqueue]: the queue id plus whether the
         *  foreground service actually started. A rejected service
         *  start (MIUI background restrictions, Android 12+
         *  background-start rules) must NEVER fail the enqueue —
         *  the row stays queued and visible, and the UI guides the
         *  user to exempt the app from battery optimization. */
        data class EnqueueResult(val id: String, val serviceStarted: Boolean)

        /** Enqueue helper used by MainActivity (same process).
         *  The row is inserted first; a service-start failure is
         *  reported via [EnqueueResult.serviceStarted], never thrown
         *  — otherwise the UI would report "failed to add" for a row
         *  that was in fact saved (v3.1.0 on-device symptom). */
        fun enqueue(context: Context, row: DownloadRow): EnqueueResult {
            val store = DownloadStore(context)
            val id = store.insertIfAbsent(row)
            val started = try {
                startIfNeeded(context)
                true
            } catch (_: Exception) {
                false
            }
            return EnqueueResult(id, started)
        }

        fun newId(): String = UUID.randomUUID().toString()
    }

    private lateinit var store: DownloadStore
    private lateinit var prefs: DownloadPrefs
    private lateinit var executor: ExecutorService
    private lateinit var wakeLock: PowerManager.WakeLock
    private lateinit var connectivity: ConnectivityManager

    private val loopLock = Any()
    private var loopRunning = false

    // Abort handshake with the copy loop (same process, main
    // thread sets, executor thread reads).
    @Volatile private var abortId: String? = null
    @Volatile private var abortAsCancel: Boolean = false
    @Volatile private var currentId: String? = null

    @Volatile private var transport: String = "none" // wifi|cellular|none

    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onCreate() {
        super.onCreate()
        store = DownloadStore(this)
        prefs = DownloadPrefs(this)
        executor = Executors.newSingleThreadExecutor()
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK, "ArasIPTV:downloads",
        )
        connectivity =
            getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        refreshTransport()
        registerNetworkCallback()
        // Repair: a row stuck in 'downloading' means the process
        // died mid-download — demote it to paused-network so the
        // loop resumes it from the staged partial.
        for (row in store.getAll()) {
            if (row.status == DownloadStore.STATUS_DOWNLOADING) {
                store.updateStatus(
                    row.id, DownloadStore.STATUS_PAUSED, REASON_NETWORK,
                )
            }
        }
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Foreground promptly: Android kills a service that does
        // not foreground quickly after startForegroundService.
        startForeground(NOTIF_ID, waitingNotification("جارٍ تجهيز التحميلات…"))
        when (intent?.action) {
            ACTION_PAUSE -> intent.getStringExtra(EXTRA_ID)?.let { pauseItem(it) }
            ACTION_RESUME -> intent.getStringExtra(EXTRA_ID)?.let { resumeItem(it) }
            ACTION_CANCEL -> intent.getStringExtra(EXTRA_ID)?.let { cancelItem(it) }
            ACTION_DELETE -> intent.getStringExtra(EXTRA_ID)?.let { deleteItem(it) }
            ACTION_RETRY -> intent.getStringExtra(EXTRA_ID)?.let { retryItem(it) }
            else -> Unit
        }
        nudgeLoop()
        return START_STICKY
    }

    override fun onDestroy() {
        try {
            networkCallback?.let { connectivity.unregisterNetworkCallback(it) }
        } catch (_: Exception) {
        }
        if (wakeLock.isHeld) {
            try { wakeLock.release() } catch (_: Exception) {}
        }
        try { executor.shutdownNow() } catch (_: Exception) {}
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    // ---------------------------------------------------------------
    // Control intents (main thread) — all state changes funnel here.
    // ---------------------------------------------------------------

    private fun pauseItem(id: String) {
        val row = store.getById(id) ?: return
        when (row.status) {
            DownloadStore.STATUS_DOWNLOADING -> {
                abortId = id
                abortAsCancel = false
            }
            DownloadStore.STATUS_QUEUED -> {
                store.updateStatus(id, DownloadStore.STATUS_PAUSED, REASON_USER)
                showIdleNotification()
            }
            // A network-paused item that the user pauses must NOT
            // auto-resume later: pin it as user-paused.
            DownloadStore.STATUS_PAUSED -> {
                store.updateStatus(id, DownloadStore.STATUS_PAUSED, REASON_USER)
                showIdleNotification()
            }
            else -> Unit
        }
    }

    private fun resumeItem(id: String) {
        val row = store.getById(id) ?: return
        if (row.status == DownloadStore.STATUS_PAUSED ||
            row.status == DownloadStore.STATUS_ERROR
        ) {
            store.updateStatus(id, DownloadStore.STATUS_QUEUED, "")
            nudgeLoop()
        }
    }

    private fun cancelItem(id: String) {
        val row = store.getById(id) ?: return
        when (row.status) {
            DownloadStore.STATUS_DOWNLOADING -> {
                abortId = id
                abortAsCancel = true
            }
            DownloadStore.STATUS_QUEUED, DownloadStore.STATUS_PAUSED,
            DownloadStore.STATUS_ERROR -> {
                stageFile(id).delete()
                store.deleteRow(id)
                showIdleNotification()
            }
            DownloadStore.STATUS_COMPLETED -> deleteItem(id)
        }
    }

    private fun deleteItem(id: String) {
        val row = store.getById(id) ?: return
        if (row.status == DownloadStore.STATUS_DOWNLOADING) {
            abortId = id
            abortAsCancel = true
            return
        }
        // Best-effort published-file delete, then the row.
        try {
            if (row.localUri.isNotEmpty()) {
                contentResolver.delete(Uri.parse(row.localUri), null, null)
            }
        } catch (_: Exception) {
        }
        stageFile(id).delete()
        store.deleteRow(id)
        showIdleNotification()
    }

    private fun retryItem(id: String) {
        val row = store.getById(id) ?: return
        if (row.status == DownloadStore.STATUS_ERROR ||
            row.status == DownloadStore.STATUS_PAUSED
        ) {
            // v3.1.5: preserve the error reason for ERROR rows. A
            // row that failed at publish ("storage" or
            // "folder_permission") has a complete stage file, and
            // performDownload's fast-path keys on that reason —
            // clearing it here would make the retry re-download
            // from zero (Range past EOF -> 416 -> stage deleted).
            // PAUSED rows keep the old behavior (reason cleared);
            // no UI path sends RETRY for a paused row anyway
            // (paused rows use RESUME via resumeItem).
            val reason =
                if (row.status == DownloadStore.STATUS_ERROR) row.reason
                else ""
            store.updateStatus(id, DownloadStore.STATUS_QUEUED, reason)
            nudgeLoop()
        }
    }

    // ---------------------------------------------------------------
    // Queue loop (executor thread, strictly one download at a time).
    // ---------------------------------------------------------------

    private fun nudgeLoop() {
        synchronized(loopLock) {
            if (loopRunning) return
            loopRunning = true
        }
        executor.execute {
            try {
                runLoop()
            } finally {
                synchronized(loopLock) { loopRunning = false }
                stopIfIdle()
            }
        }
    }

    /**
     * Network-paused items auto-resume the moment connectivity
     * returns (and the Wi-Fi policy allows) — this is the
     * pause-then-resume behavior, with no user action and no
     * setting. User-paused items (reason 'user') are never
     * touched here; only an explicit resume restarts them.
     */
    private fun resumeNetworkPausedIfAllowed() {
        refreshTransport()
        if (transport == "none") return
        if (prefs.wifiOnly && transport != "wifi") return
        for (row in store.getAll()) {
            if (row.status == DownloadStore.STATUS_PAUSED &&
                row.reason == REASON_NETWORK
            ) {
                store.updateStatus(row.id, DownloadStore.STATUS_QUEUED, "")
            }
        }
    }

    private enum class Outcome { DONE, PAUSED_USER, CANCELED, NETWORK_FAILED, ERROR }

    private fun runLoop() {
        while (true) {
            resumeNetworkPausedIfAllowed()
            val heldForWifi = prefs.wifiOnly && transport != "wifi"
            if (heldForWifi) {
                showWaitingNotification(
                    "بانتظار Wi-Fi — التحميلات متوقفة مؤقتاً",
                )
                return
            }
            // No route at all: do not cascade one failed attempt
            // per queued item — the NetworkCallback nudges the
            // loop when connectivity returns.
            if (transport == "none") return
            val next = store.nextQueued() ?: return
            when (downloadItem(next)) {
                // A user pause or a network loss halts the queue:
                // the next item must NOT start behind a paused one
                // (bandwidth the user just freed stays freed).
                Outcome.PAUSED_USER, Outcome.NETWORK_FAILED -> return
                // Done / canceled / failed: the next item starts.
                Outcome.DONE, Outcome.CANCELED, Outcome.ERROR -> Unit
            }
        }
    }

    private fun stopIfIdle() {
        if (!store.hasUnfinished()) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(Service.STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            stopSelf()
        }
    }

    private fun downloadItem(row: DownloadRow): Outcome {
        val id = row.id
        currentId = id
        abortId = null
        abortAsCancel = false
        store.updateStatus(id, DownloadStore.STATUS_DOWNLOADING, "")
        try {
            if (!wakeLock.isHeld) {
                wakeLock.acquire(10 * 60 * 60 * 1000L) // 10 h cap, re-acquired per item
            }
        } catch (_: Exception) {
        }
        try {
            return performDownload(row)
        } finally {
            currentId = null
            if (wakeLock.isHeld) {
                try { wakeLock.release() } catch (_: Exception) {}
            }
        }
    }

    private fun performDownload(row: DownloadRow): Outcome {
        val id = row.id
        val stage = stageFile(id)
        var downloaded = if (stage.exists()) stage.length() else 0L
        if (downloaded != row.downloaded) {
            store.updateProgress(id, downloaded, row.total)
        }
        // v3.1.4 fast-path: fully downloaded but unpublished (a
        // publish failure re-queued by retry) — publish from the
        // stage directly. No network, no Range request, and the
        // stage is NEVER deleted here, so the old 416-delete-
        // restart path cannot trigger. Only exact equality
        // qualifies; every other state keeps the resume logic
        // below byte-for-byte.
        if (downloaded > 0 && row.total > 0 && downloaded == row.total) {
            return if (publish(id, row, stage)) Outcome.DONE else Outcome.ERROR
        }
        // v3.1.5 fast-path extension: publish-failed rows with
        // unknown total. A row whose reason is "storage" or
        // "folder_permission" necessarily reached publish() after
        // a clean close (the size_mismatch path returns before
        // publish, read errors produce "error"), so its stage
        // file is complete even when the total was never known
        // (row.total == 0, e.g. chunked responses). Publish
        // directly: no network, no Range header, and the stage
        // is NEVER deleted here. NOTE: downloadItem() clears the
        // reason in the DB when starting an item, but
        // performDownload receives the pre-update row snapshot
        // from nextQueued(), so row.reason here is still the
        // reason preserved by retryItem. A paused mid-download
        // row can never take this path: its reason is "" (or
        // "user"/"network"), never a publish-failure reason.
        // If the stage is missing or empty, downloaded == 0 and
        // execution falls through to the normal resume logic.
        if (downloaded > 0 &&
            (row.reason == "storage" ||
                row.reason == "folder_permission")
        ) {
            return if (publish(id, row, stage)) Outcome.DONE else Outcome.ERROR
        }
        var attempt = 0
        while (attempt < 2) {
            attempt++
            var conn: HttpURLConnection? = null
            try {
                val url = URL(row.url)
                conn = url.openConnection() as HttpURLConnection
                conn.requestMethod = "GET"
                conn.connectTimeout = 15_000
                conn.readTimeout = 30_000
                conn.instanceFollowRedirects = true
                if (downloaded > 0) {
                    conn.setRequestProperty("Range", "bytes=$downloaded-")
                }
                conn.connect()
                val code = conn.responseCode
                var total = row.total
                when (code) {
                    HttpURLConnection.HTTP_PARTIAL -> {
                        // 206: true resume — append only the tail.
                        // When neither Content-Range nor a positive
                        // Content-Length is present, the total stays
                        // unknown (0 = indeterminate) — it must NOT
                        // default to the current offset, or the
                        // end-of-file size check would false-fail.
                        val remaining = conn.contentLengthLong
                        total = parseTotal(conn)
                            ?: if (remaining > 0) downloaded + remaining
                            else row.total
                        store.updateProgress(id, downloaded, total)
                    }
                    HttpURLConnection.HTTP_OK -> {
                        if (downloaded > 0) {
                            // Defensive: server ignored Range — restart
                            // the same file from zero, do not append
                            // a full file after a partial one.
                            stage.delete()
                            downloaded = 0
                        }
                        total = conn.contentLengthLong.coerceAtLeast(0)
                        store.updateProgress(id, downloaded, total)
                    }
                    416 -> {
                        // Offset beyond EOF (file shrank server-side):
                        // restart from zero once.
                        stage.delete()
                        downloaded = 0
                        continue
                    }
                    else -> {
                        store.updateStatus(
                            id, DownloadStore.STATUS_ERROR, "http_$code",
                            downloaded, total,
                        )
                        showIdleNotification()
                        return Outcome.ERROR
                    }
                }
                val input = conn.inputStream
                val out = FileOutputStream(stage, true)
                val buf = ByteArray(64 * 1024)
                var lastProgressMs = 0L
                var lastNotifMs = 0L
                var lastNotifPct = -1
                try {
                    while (true) {
                        if (abortId == id) {
                            // Pause or cancel requested mid-copy.
                            val wasCancel = abortAsCancel
                            abortId = null
                            if (wasCancel) {
                                stage.delete()
                                store.deleteRow(id)
                                showIdleNotification()
                                return Outcome.CANCELED
                            } else {
                                store.updateStatus(
                                    id, DownloadStore.STATUS_PAUSED, REASON_USER,
                                    stage.length(), total,
                                )
                                showIdleNotification()
                                return Outcome.PAUSED_USER
                            }
                        }
                        val read = input.read(buf)
                        if (read < 0) break
                        out.write(buf, 0, read)
                        downloaded += read
                        val now = System.currentTimeMillis()
                        if (now - lastProgressMs >= 500) {
                            lastProgressMs = now
                            store.updateProgress(id, downloaded, total)
                        }
                        val pct = if (total > 0) (downloaded * 100 / total).toInt() else -1
                        if (now - lastNotifMs >= 1000 || pct != lastNotifPct) {
                            lastNotifMs = now
                            lastNotifPct = pct
                            showProgressNotification(row.title, downloaded, total)
                        }
                    }
                    out.flush()
                } finally {
                    try { out.close() } catch (_: Exception) {}
                    try { input.close() } catch (_: Exception) {}
                }
                // Clean close: size check only when a total is known.
                if (total > 0 && stage.length() != total) {
                    store.updateStatus(
                        id, DownloadStore.STATUS_ERROR, "size_mismatch",
                        stage.length(), total,
                    )
                    showIdleNotification()
                    return Outcome.ERROR
                }
                return if (publish(id, row, stage)) Outcome.DONE else Outcome.ERROR
            } catch (e: IOException) {
                // Network loss (or a killed socket): keep the stage
                // + offset, pause, and wait for the NetworkCallback
                // to nudge the loop when connectivity returns.
                store.updateStatus(
                    id, DownloadStore.STATUS_PAUSED, REASON_NETWORK,
                    stage.length(), row.total,
                )
                showPausedNotification(row.title)
                return Outcome.NETWORK_FAILED
            } catch (e: Exception) {
                store.updateStatus(
                    id, DownloadStore.STATUS_ERROR, "error",
                    stage.length(), row.total,
                )
                showIdleNotification()
                return Outcome.ERROR
            } finally {
                try { conn?.disconnect() } catch (_: Exception) {}
            }
        }
        // Both attempts exhausted on 416 restarts: fail cleanly
        // rather than leaving the row stuck in 'downloading'.
        store.updateStatus(id, DownloadStore.STATUS_ERROR, "error")
        showIdleNotification()
        return Outcome.ERROR
    }

    /** Moves a finished stage file to its final location. True on success. */
    private fun publish(id: String, row: DownloadRow, stage: File): Boolean {
        val ext = row.fileName.substringAfterLast('.', "mp4")
        val treeUri = prefs.folderTreeUri
        // v3.1.4: a missing folder grant gets its own error code
        // ("folder_permission") so the UI can offer re-picking the
        // folder from the failed item, instead of a bare "storage"
        // failure that hides the real cause.
        if (!treeUri.isNullOrEmpty() && !hasFolderGrant(treeUri)) {
            store.updateStatus(
                id, DownloadStore.STATUS_ERROR, "folder_permission",
                stage.length(), row.total,
            )
            showIdleNotification()
            return false
        }
        var published: Uri?
        try {
            published = if (!treeUri.isNullOrEmpty()) {
                publishToSaf(Uri.parse(treeUri), row.fileName, ext, stage)
            } else {
                publishToDownloads(row.fileName, ext, stage)
            }
        } catch (_: Exception) {
            published = null
        }
        if (published == null) {
            // v3.1.7: downloads are confirmed working on-device, so
            // the v3.1.6 native-detail suffix is removed — a publish
            // failure is a plain "storage" again (generic message).
            store.updateStatus(
                id, DownloadStore.STATUS_ERROR, "storage",
                stage.length(), row.total,
            )
            showIdleNotification()
            return false
        }
        val finalSize = stage.length()
        stage.delete()
        store.updateStatus(
            id, DownloadStore.STATUS_COMPLETED, "",
            row.total.takeIf { it > 0 } ?: finalSize, row.total,
            published.toString(),
        )
        showCompletedNotification(row.title)
        return true
    }

    // v3.1.4: true when the persistable SAF grant for the chosen
    // folder is still held with write access. The stored tree URI
    // is exactly the URI passed to takePersistableUriPermission
    // at pick time, so an exact string match is correct; a grant
    // lost to folder deletion, move, or revocation simply is not
    // in the list anymore. Never throws.
    private fun hasFolderGrant(treeUri: String): Boolean {
        return try {
            contentResolver.persistedUriPermissions.any {
                it.uri.toString() == treeUri && it.isWritePermission
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun publishToSaf(
        treeUri: Uri, fileName: String, ext: String, stage: File,
    ): Uri? {
        // v3.1.6: createDocument needs the tree's ROOT DOCUMENT as
        // parent, not the raw tree URI. Some providers reject the
        // raw tree form even though the folder itself opens fine
        // (this app's own folderDisplayName already converts the
        // same way). Fall back to the raw URI if conversion fails.
        val parent = try {
            DocumentsContract.buildDocumentUriUsingTree(
                treeUri, DocumentsContract.getTreeDocumentId(treeUri),
            )
        } catch (_: Exception) {
            treeUri
        }
        val doc = DocumentsContract.createDocument(
            contentResolver, parent, mimeFor(ext), fileName,
        ) ?: throw Exception("createDocument returned null")
        contentResolver.openOutputStream(doc, "w")?.use { out ->
            FileInputStream(stage).use { input -> input.copyTo(out) }
        } ?: throw Exception("openOutputStream returned null")
        return doc
    }

    private fun publishToDownloads(
        fileName: String, ext: String, stage: File,
    ): Uri? {
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, fileName)
            put(MediaStore.Downloads.MIME_TYPE, mimeFor(ext))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(MediaStore.Downloads.RELATIVE_PATH, "Download/ArasIPTV")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
        }
        val uri = contentResolver.insert(
            MediaStore.Downloads.EXTERNAL_CONTENT_URI, values,
        ) ?: return null
        try {
            contentResolver.openOutputStream(uri, "w")?.use { out ->
                FileInputStream(stage).use { input -> input.copyTo(out) }
            } ?: return null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val done = ContentValues().apply {
                    put(MediaStore.Downloads.IS_PENDING, 0)
                }
                contentResolver.update(uri, done, null, null)
            }
        } catch (_: Exception) {
            try { contentResolver.delete(uri, null, null) } catch (_: Exception) {}
            return null
        }
        return uri
    }

    private fun stageFile(id: String): File = downloadStageFile(this, id)

    private fun parseTotal(conn: HttpURLConnection): Long? {
        // Prefer Content-Range ("bytes 100-199/12345"); fall back
        // to Content-Length + the resumed offset.
        val range = conn.getHeaderField("Content-Range")
        if (range != null) {
            val slash = range.lastIndexOf('/')
            if (slash >= 0) {
                return range.substring(slash + 1).trim().toLongOrNull()
            }
        }
        return null
    }

    // ---------------------------------------------------------------
    // Network tracking
    // ---------------------------------------------------------------

    private fun refreshTransport() {
        transport = try {
            val caps = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
            when {
                caps == null -> "none"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                else -> "other"
            }
        } catch (_: Exception) {
            "none"
        }
    }

    private fun registerNetworkCallback() {
        try {
            val request = NetworkRequest.Builder().build()
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    resumeNetworkPausedIfAllowed()
                    nudgeLoop()
                }

                override fun onLost(network: Network) {
                    refreshTransport()
                }

                override fun onCapabilitiesChanged(
                    network: Network,
                    caps: NetworkCapabilities,
                ) {
                    resumeNetworkPausedIfAllowed()
                    nudgeLoop()
                }
            }
            networkCallback = cb
            connectivity.registerNetworkCallback(request, cb)
        } catch (_: Exception) {
            // Network tracking is best-effort; the loop also
            // re-checks transport on every start, and app-launch
            // restore covers a killed service.
        }
    }

    // ---------------------------------------------------------------
    // Notifications (progress bar + percent + pause/cancel — the
    // user asked for these explicitly; the notification is also
    // what keeps the service alive for hours).
    // ---------------------------------------------------------------

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE)
                as NotificationManager
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID, "التحميلات",
                        NotificationManager.IMPORTANCE_LOW,
                    ).apply { description = "تقدم تحميل الأفلام والمسلسلات" },
                )
            }
        }
    }

    private fun baseBuilder(): NotificationCompat.Builder =
        NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setOngoing(true)
            .setOnlyAlertOnce(true)

    private fun actionIntent(action: String, id: String, icon: Int, title: String):
        NotificationCompat.Action {
        val pi = PendingIntent.getService(
            this, action.hashCode() + id.hashCode(),
            controlIntent(this, action, id),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Action(icon, title, pi)
    }

    private fun foreground(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIF_ID, notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }

    private fun waitingNotification(text: String): Notification =
        baseBuilder()
            .setContentTitle("Aras IPTV — التحميلات")
            .setContentText(text)
            .build()

    private fun showWaitingNotification(text: String) {
        foreground(waitingNotification(text))
    }

    private fun showIdleNotification() {
        val unfinished = store.hasUnfinished()
        if (!unfinished) {
            // Nothing left: the loop's stopIfIdle ends the service.
            return
        }
        val paused = store.getAll().firstOrNull {
            it.status == DownloadStore.STATUS_PAUSED
        }
        if (paused != null) {
            showPausedNotification(paused.title, paused.id)
        } else {
            showWaitingNotification("التحميلات في الانتظار")
        }
    }

    private fun showPausedNotification(title: String, id: String? = null) {
        val target = id ?: currentId ?: store.getAll().firstOrNull {
            it.status == DownloadStore.STATUS_PAUSED
        }?.id
        val builder = baseBuilder()
            .setContentTitle("تحميل متوقف مؤقتاً")
            .setContentText(title)
        if (target != null) {
            builder.addAction(
                actionIntent(
                    ACTION_RESUME, target,
                    android.R.drawable.ic_media_play, "استئناف",
                ),
            )
            builder.addAction(
                actionIntent(
                    ACTION_CANCEL, target,
                    android.R.drawable.ic_delete, "إلغاء",
                ),
            )
        }
        foreground(builder.build())
    }

    private fun showProgressNotification(title: String, done: Long, total: Long) {
        val pct = if (total > 0) (done * 100 / total).toInt() else -1
        val text = if (total > 0) {
            "$pct% • ${humanSize(done)} / ${humanSize(total)}"
        } else {
            humanSize(done)
        }
        val builder = baseBuilder()
            .setContentTitle("جارٍ تحميل: $title")
            .setContentText(text)
        if (total > 0) {
            builder.setProgress(100, pct, false)
        } else {
            builder.setProgress(0, 0, true)
        }
        currentId?.let { id ->
            builder.addAction(
                actionIntent(
                    ACTION_PAUSE, id,
                    android.R.drawable.ic_media_pause, "إيقاف مؤقت",
                ),
            )
            builder.addAction(
                actionIntent(
                    ACTION_CANCEL, id,
                    android.R.drawable.ic_delete, "إلغاء",
                ),
            )
        }
        foreground(builder.build())
    }

    private fun showCompletedNotification(title: String) {
        val n = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle("اكتمل التحميل")
            .setContentText(title)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            .build()
        // A transient completion note on top of the ongoing
        // foreground notification: post it as a separate id so
        // the foreground notification itself is untouched.
        val nm = getSystemService(Context.NOTIFICATION_SERVICE)
            as NotificationManager
        nm.notify(NOTIF_ID + 1, n)
        // Return the foreground slot to the queue state.
        if (store.hasUnfinished()) {
            showIdleNotification()
        }
    }

    private fun humanSize(bytes: Long): String {
        if (bytes <= 0) return "0 B"
        val units = arrayOf("B", "KB", "MB", "GB")
        var v = bytes.toDouble()
        var i = 0
        while (v >= 1024 && i < units.size - 1) {
            v /= 1024
            i++
        }
        val text = if (v >= 100) "%.0f".format(v) else "%.1f".format(v)
        return "$text ${units[i]}"
    }

}
