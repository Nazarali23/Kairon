package com.example.kairon_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

class BootAndRestartReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_RESTART_GUARD = "com.example.kairon_mobile.RESTART_GUARD_MONITOR"
    }

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED &&
            action != ACTION_RESTART_GUARD
        ) {
            return
        }

        val prefs = context.getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        val bgEnabled = prefs.getBoolean("bg_enabled", false)
        val guardActive = prefs.getBoolean("guard_active", false)
        val url = prefs.getString("supabase_url", "") ?: ""
        val anonKey = prefs.getString("anon_key", "") ?: ""
        if (!bgEnabled || url.isBlank() || anonKey.isBlank()) return

        InboxSyncJobService.schedule(context)
        ReminderAlarmScheduler.rescheduleStored(context)

        // Yalnizca Bekci Modu aktifse kalici dinleyiciyi baslat (bosta sabit bildirim olusturma)
        if (!guardActive) return

        val svcIntent = Intent(context, GuardMonitorService::class.java)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(svcIntent)
            } else {
                context.startService(svcIntent)
            }
        } catch (_: Exception) {
        }
    }
}
