package com.example.kairon_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager

class ReminderAlarmReceiver : BroadcastReceiver() {
    companion object {
        const val EXTRA_ALARM_ID = "alarm_id"
        const val EXTRA_TEXT = "alarm_text"
        const val EXTRA_DUE = "alarm_due"
        const val EXTRA_RECURRING = "alarm_recurring"
    }

    override fun onReceive(context: Context, intent: Intent?) {
        if (intent == null) return
        val id = intent.getIntExtra(EXTRA_ALARM_ID, 0)
        val text = intent.getStringExtra(EXTRA_TEXT)?.trim().orEmpty()
        val due = intent.getStringExtra(EXTRA_DUE)?.trim().orEmpty()
        val recurring = intent.getStringExtra(EXTRA_RECURRING)?.trim().orEmpty().ifBlank { "none" }
        if (text.isBlank()) return

        var wl: PowerManager.WakeLock? = null
        try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
            wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "kairon:reminderAlarm")
            wl.acquire(4500L)
        } catch (_: Exception) {
        }

        try {
            val prefs = context.getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
            val bgEnabled = prefs.getBoolean("bg_enabled", true)
            if (bgEnabled && !PushNotificationHelper.isAppInForeground) {
                val key = if (id > 0 && due.isNotBlank()) "alarm_${id}_${due}" else null
                PushNotificationHelper.showAlertNotification(
                    context = context,
                    title = "Hatırlatıcı Zamanı!",
                    body = text,
                    kind = "alarm",
                    dedupKey = key
                )
            }
            if (id > 0 && due.isNotBlank() && (recurring == "daily" || recurring == "weekly")) {
                ReminderAlarmScheduler.advanceAndRescheduleRecurring(context, id, due, recurring)
            }
        } finally {
            try {
                if (wl?.isHeld == true) wl.release()
            } catch (_: Exception) {
            }
        }
    }
}
