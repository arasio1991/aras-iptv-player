package com.aras.aras_iptv

import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val tvChannelName = "aras.tv"
    private val dlChannelName = "aras.downloads"
    private val adbChannelName = "aras.adb"

    // One ADB client for the whole activity: connect and shell must
    // share the same socket, so the instance is kept across calls
    // (created lazily in handleAdbCall, never in a field
    // initializer — the base context is not attached yet there).
    private var adbClient: AdbClient? = null

    private var pendingFolderResult: MethodChannel.Result? = null

    // Request code for the SAF folder picker (see onActivityResult).
    private val pickFolderRequestCode = 3102

    // SAF folder picker (v3.1.0): FlutterActivity extends
    // android.app.Activity, NOT ComponentActivity, so the
    // Activity Result API (registerForActivityResult) is NOT
    // available on it — the classic startActivityForResult /
    // onActivityResult pair is used instead. The persistable +
    // prefix flags on the launch intent are what let
    // takePersistableUriPermission keep the folder across
    // restarts (the old contract added them automatically).
    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != pickFolderRequestCode) return
        val result = pendingFolderResult
        pendingFolderResult = null
        val uri = if (resultCode == RESULT_OK) data?.data else null
        if (uri == null) {
            result?.success(null)
            return
        }
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (_: Exception) {
            // Persisting can fail on some file managers; the
            // folder still works for this session.
        }
        val prefs = DownloadPrefs(this)
        prefs.folderTreeUri = uri.toString()
        val label = folderDisplayName(uri) ?: "مجلد مخصص"
        prefs.folderLabel = label
        // v3.1.1: NEVER start the service synchronously from
        // onActivityResult — returning from the picker, the
        // activity may still count as background (Android 12+
        // rejects the start, and the uncaught throw crashed the
        // app on MIUI right after picking a folder in v3.1.0).
        // Post to the main looper so the activity has resumed and
        // the app counts as foreground again, and guard the start
        // so a rejection can never crash the app. The folder
        // result itself is returned immediately, below.
        Handler(Looper.getMainLooper()).post {
            try {
                DownloadService.startIfNeeded(this@MainActivity)
            } catch (_: Exception) {
            }
        }
        result?.success(label)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, tvChannelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "isTelevision") {
                    // v3.0.5 — positive TV detection: only
                    // UI_MODE_TYPE_TELEVISION counts. Anything else
                    // (phone, tablet, car, unknown) is "not TV", so
                    // the phone UI stays the default.
                    val uiModeManager =
                        getSystemService(Context.UI_MODE_SERVICE) as UiModeManager
                    val isTv =
                        uiModeManager.currentModeType ==
                            Configuration.UI_MODE_TYPE_TELEVISION
                    result.success(isTv)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, dlChannelName)
            .setMethodCallHandler { call, result ->
                handleDownloadCall(call, result)
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, adbChannelName)
            .setMethodCallHandler { call, result ->
                handleAdbCall(call, result)
            }
    }

    // ---------------------------------------------------------------
    // Downloads channel (v3.1.0). Mutations of the ACTIVE item go
    // through the service (it owns the copy loop); mutations of
    // idle items are plain DB writes here, so a pause/cancel never
    // pointlessly starts the service. Dart never receives URLs.
    //
    // v3.1.1: every native failure is a STRUCTURED error
    // (result.error with class + message), never a silent null —
    // v3.1.0's generic "failed to add" hid the real cause on
    // device. And no service start may fail a channel call: see
    // [safeStartDownloadService].
    // ---------------------------------------------------------------

    /** Starts the download service when possible. Returns false
     *  when the start itself is rejected (MIUI background
     *  restrictions, Android 12+ background-start rules) — the
     *  caller must treat that as "queued but not started", never
     *  as a failed call. */
    private fun safeStartDownloadService(): Boolean {
        return try {
            DownloadService.startIfNeeded(this)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun handleDownloadCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            handleDownloadCallUnsafe(call, result)
        } catch (e: Exception) {
            // Structured error, not a silent null: Dart surfaces
            // the real class + message in the UI (v3.1.1).
            try {
                result.error(
                    "NATIVE_ERROR",
                    "${e.javaClass.simpleName}: ${e.message}",
                    null,
                )
            } catch (_: Exception) {
                // Result already replied or channel gone.
            }
        }
    }

    private fun handleDownloadCallUnsafe(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val store = DownloadStore(this)
        val prefs = DownloadPrefs(this)
        when (call.method) {
            "restore" -> {
                if (store.hasUnfinished()) safeStartDownloadService()
                result.success(null)
            }
            "enqueue" -> {
                val mediaKey = call.argument<String>("mediaKey") ?: ""
                val url = call.argument<String>("url") ?: ""
                if (mediaKey.isEmpty() || url.isEmpty()) {
                    result.error(
                        "INVALID_ARGS",
                        "enqueue called with empty mediaKey or url",
                        null,
                    )
                    return
                }
                val row = DownloadRow(
                    id = DownloadService.newId(),
                    mediaKey = mediaKey,
                    kind = call.argument<String>("kind") ?: "movie",
                    title = call.argument<String>("title") ?: "",
                    fileName = call.argument<String>("fileName") ?: "",
                    status = DownloadStore.STATUS_QUEUED,
                    reason = "",
                    downloaded = 0,
                    total = 0,
                    enqueuedAt = System.currentTimeMillis(),
                    localUri = "",
                    seriesTitle = call.argument<String>("seriesTitle") ?: "",
                    season = call.argument<Number>("season")?.toInt() ?: 0,
                    episode = call.argument<Number>("episode")?.toInt() ?: 0,
                    url = url,
                )
                val enqueued = DownloadService.enqueue(this, row)
                val map = HashMap<String, Any>()
                map["id"] = enqueued.id
                map["serviceStarted"] = enqueued.serviceStarted
                result.success(map)
            }
            "queue" -> {
                val rows = store.getAll()
                result.success(rows.map { it.toPublicMap() })
            }
            "pause" -> {
                val id = call.argument<String>("id") ?: ""
                val row = store.getById(id)
                if (row == null) {
                    result.success(null)
                    return
                }
                if (row.status == DownloadStore.STATUS_DOWNLOADING) {
                    // Best-effort: if the service cannot be
                    // reached, there is nothing to pause anyway.
                    try {
                        startService(
                            DownloadService.controlIntent(
                                this, DownloadService.ACTION_PAUSE, id,
                            ),
                        )
                    } catch (_: Exception) {
                    }
                } else if (row.status == DownloadStore.STATUS_QUEUED ||
                    row.status == DownloadStore.STATUS_PAUSED
                ) {
                    store.updateStatus(
                        id, DownloadStore.STATUS_PAUSED,
                        DownloadService.REASON_USER,
                    )
                }
                result.success(null)
            }
            "resume" -> {
                val id = call.argument<String>("id") ?: ""
                val row = store.getById(id)
                if (row != null &&
                    (row.status == DownloadStore.STATUS_PAUSED ||
                        row.status == DownloadStore.STATUS_ERROR)
                ) {
                    store.updateStatus(id, DownloadStore.STATUS_QUEUED, "")
                    safeStartDownloadService()
                }
                result.success(null)
            }
            "cancel" -> {
                val id = call.argument<String>("id") ?: ""
                val row = store.getById(id)
                if (row == null) {
                    result.success(null)
                    return
                }
                if (row.status == DownloadStore.STATUS_DOWNLOADING) {
                    try {
                        startService(
                            DownloadService.controlIntent(
                                this, DownloadService.ACTION_CANCEL, id,
                            ),
                        )
                    } catch (_: Exception) {
                    }
                } else {
                    downloadStageFile(this, id).delete()
                    store.deleteRow(id)
                }
                result.success(null)
            }
            "delete" -> {
                val id = call.argument<String>("id") ?: ""
                val row = store.getById(id)
                if (row == null) {
                    result.success(null)
                    return
                }
                if (row.status == DownloadStore.STATUS_DOWNLOADING) {
                    try {
                        startService(
                            DownloadService.controlIntent(
                                this, DownloadService.ACTION_DELETE, id,
                            ),
                        )
                    } catch (_: Exception) {
                    }
                } else {
                    try {
                        if (row.localUri.isNotEmpty()) {
                            contentResolver.delete(
                                Uri.parse(row.localUri), null, null,
                            )
                        }
                    } catch (_: Exception) {
                    }
                    downloadStageFile(this, id).delete()
                    store.deleteRow(id)
                }
                result.success(null)
            }
            "retry" -> {
                val id = call.argument<String>("id") ?: ""
                val row = store.getById(id)
                if (row != null &&
                    (row.status == DownloadStore.STATUS_ERROR ||
                        row.status == DownloadStore.STATUS_PAUSED)
                ) {
                    // v3.1.6: preserve the error reason for ERROR
                    // rows (same rule as DownloadService.retryItem).
                    // Clearing it here (the pre-v3.1.6 behavior, copied
                    // from "resume") made every UI retry re-download
                    // from zero: performDownload's fast-path keys on
                    // "storage" / "folder_permission", "" skips it,
                    // and Range past EOF -> 416 -> stage deleted.
                    // PAUSED rows keep the old behavior (cleared).
                    val reason =
                        if (row.status == DownloadStore.STATUS_ERROR) {
                            row.reason
                        } else {
                            ""
                        }
                    store.updateStatus(id, DownloadStore.STATUS_QUEUED, reason)
                    safeStartDownloadService()
                }
                result.success(null)
            }
            "settings" -> {
                val map = HashMap<String, Any>()
                map["wifiOnly"] = prefs.wifiOnly
                map["folderLabel"] =
                    prefs.folderLabel ?: "Downloads/ArasIPTV"
                map["folderCustom"] = prefs.folderTreeUri != null
                map["networkState"] = currentNetworkState()
                result.success(map)
            }
            "setWifiOnly" -> {
                val v = call.argument<Boolean>("wifiOnly") ?: true
                prefs.wifiOnly = v
                safeStartDownloadService()
                result.success(null)
            }
            "pickFolder" -> {
                if (pendingFolderResult != null) {
                    result.success(null)
                    return
                }
                pendingFolderResult = result
                try {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
                        )
                    }
                    startActivityForResult(intent, pickFolderRequestCode)
                } catch (_: Exception) {
                    pendingFolderResult = null
                    result.success(null)
                }
            }
            "openFolder" -> {
                result.success(openDownloadFolder())
            }
            "batteryOptimized" -> {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                result.success(pm.isIgnoringBatteryOptimizations(packageName))
            }
            "openBatterySettings" -> {
                try {
                    startActivity(
                        Intent(
                            android.provider.Settings
                                .ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS,
                        ),
                    )
                } catch (_: Exception) {
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun currentNetworkState(): String {
        return try {
            val cm =
                getSystemService(Context.CONNECTIVITY_SERVICE)
                    as ConnectivityManager
            val caps = cm.getNetworkCapabilities(cm.activeNetwork)
            when {
                caps == null -> "none"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ->
                    "cellular"
                else -> "other"
            }
        } catch (_: Exception) {
            "none"
        }
    }

    private fun folderDisplayName(treeUri: Uri): String? {
        return try {
            val docUri = DocumentsContract.buildDocumentUriUsingTree(
                treeUri,
                DocumentsContract.getTreeDocumentId(treeUri),
            )
            val c = contentResolver.query(
                docUri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null,
            )
            c?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    /** Best-effort: open the save folder in the system file explorer. */
    private fun openDownloadFolder(): Boolean {
        val prefs = DownloadPrefs(this)
        val treeUri = prefs.folderTreeUri
        // 1. The user's SAF folder, if one was picked.
        if (!treeUri.isNullOrEmpty()) {
            try {
                val intent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(Uri.parse(treeUri), "resource/folder")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(intent)
                return true
            } catch (_: Exception) {
            }
        }
        // 2. The default Downloads/ArasIPTV folder via DocumentsUI.
        for (docId in listOf("primary:Download/ArasIPTV", "primary:Download")) {
            try {
                val docUri = DocumentsContract.buildDocumentUri(
                    "com.android.externalstorage.documents", docId,
                )
                val intent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(docUri, "resource/folder")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(intent)
                return true
            } catch (_: Exception) {
            }
        }
        return false
    }

    private fun DownloadRow.toPublicMap(): Map<String, Any> {
        val map = HashMap<String, Any>()
        map["id"] = id
        map["mediaKey"] = mediaKey
        map["kind"] = kind
        map["title"] = title
        map["fileName"] = fileName
        map["status"] = status
        map["reason"] = reason
        map["downloaded"] = downloaded
        map["total"] = total
        map["enqueuedAt"] = enqueuedAt
        map["localUri"] = localUri
        map["seriesTitle"] = seriesTitle
        map["season"] = season
        map["episode"] = episode
        return map
    }

    // ---------------------------------------------------------------
    // ADB channel (spike for the phone-to-TV install feature).
    // Socket work runs on a worker thread — network on the main
    // thread throws — and results/errors are posted back to the
    // main looper, matching the downloads channel's contract.
    // ---------------------------------------------------------------

    private fun handleAdbCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val adb = adbClient ?: AdbClient(this).also { adbClient = it }
        val main = Handler(Looper.getMainLooper())
        fun reply(block: () -> Unit) {
            main.post {
                try {
                    block()
                } catch (_: Exception) {
                    // Result already replied or channel gone.
                }
            }
        }
        Thread {
            try {
                when (call.method) {
                    "connect" -> {
                        val host = call.argument<String>("host") ?: ""
                        val port =
                            call.argument<Number>("port")?.toInt() ?: 5555
                        if (host.isEmpty()) {
                            reply {
                                result.error(
                                    "INVALID_ARGS",
                                    "connect called with empty host",
                                    null,
                                )
                            }
                            return@Thread
                        }
                        // 60s: the first connect waits for the user
                        // to accept the key dialog on the TV.
                        adb.connect(host, port, 60_000)
                        reply { result.success(null) }
                    }
                    "shell" -> {
                        val command = call.argument<String>("command") ?: ""
                        if (command.isEmpty()) {
                            reply {
                                result.error(
                                    "INVALID_ARGS",
                                    "shell called with empty command",
                                    null,
                                )
                            }
                            return@Thread
                        }
                        val output = adb.shell(command, 30_000)
                        reply { result.success(output) }
                    }
                    "disconnect" -> {
                        adb.disconnect()
                        reply { result.success(null) }
                    }
                    else -> reply { result.notImplemented() }
                }
            } catch (e: Exception) {
                // Structured error, not a silent null — same rule
                // as the downloads channel (v3.1.1).
                reply {
                    result.error(
                        "ADB_ERROR",
                        "${e.javaClass.simpleName}: ${e.message}",
                        null,
                    )
                }
            }
        }.start()
    }
}
