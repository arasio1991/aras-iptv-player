package com.aras.aras_iptv

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Boot resume (v3.1.0, best-effort): after a reboot, restart the
 * download service only when the queue actually has unfinished
 * work. BOOT_COMPLETED is one of the exemptions that may start a
 * foreground service from the background on API 34+.
 */
class DownloadReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        try {
            val store = DownloadStore(context)
            if (store.hasUnfinished()) {
                DownloadService.startIfNeeded(context)
            }
        } catch (_: Exception) {
            // Boot resume must never crash the receiver.
        }
    }
}
