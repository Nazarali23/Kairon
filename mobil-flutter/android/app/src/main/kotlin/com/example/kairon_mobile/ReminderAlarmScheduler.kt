package com.example.kairon_mobile

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale

object ReminderAlarmScheduler {
    private const val PREF_ALARMS_JSON = "scheduled_alarms_json"
    private const val PREF_ALARM_IDS = "scheduled_alarm_ids"

    fun syncAlarms(context: Context, alarmsJson: String) {
        val prefs = context.getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        cancelPreviouslyScheduled(context, prefs.getString(PREF_ALARM_IDS, "") ?: "")
        prefs.edit().putString(PREF_ALARMS_JSON, alarmsJson).apply()
        scheduleFromJson(context, alarmsJson)
    }

    fun rescheduleStored(context: Context) {
        val prefs = context.getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        val raw = prefs.getString(PREF_ALARMS_JSON, "") ?: ""
        if (raw.isNotBlank()) {
            cancelPreviouslyScheduled(context, prefs.getString(PREF_ALARM_IDS, "") ?: "")
            scheduleFromJson(context, raw)
        }
    }

    fun advanceAndRescheduleRecurring(context: Context, alarmId: Int, dueStr: String, recurring: String) {
        if (recurring != "daily" && recurring != "weekly") return
        val prefs = context.getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        val raw = prefs.getString(PREF_ALARMS_JSON, "") ?: return
        val fmt = SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.US)
        try {
            val baseDate = fmt.parse(dueStr.trim()) ?: return
            val cal = Calendar.getInstance().apply {
                time = baseDate
                add(Calendar.DAY_OF_YEAR, if (recurring == "daily") 1 else 7)
            }
            val nextDue = fmt.format(cal.time)
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                if (o.optInt("id", -1) == alarmId) {
                    o.put("due", nextDue)
                    break
                }
            }
            val updated = arr.toString()
            prefs.edit().putString(PREF_ALARMS_JSON, updated).apply()
            scheduleFromJson(context, updated)
        } catch (_: Exception) {
        }
    }

    private fun cancelPreviouslyScheduled(context: Context, csvIds: String) {
        if (csvIds.isBlank()) return
        val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        for (tok in csvIds.split(",")) {
            val id = tok.trim().toIntOrNull() ?: continue
            val intent = Intent(context, ReminderAlarmReceiver::class.java)
            val pi = PendingIntent.getBroadcast(
                context,
                requestCodeForId(id),
                intent,
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
            )
            if (pi != null) {
                am.cancel(pi)
                pi.cancel()
            }
        }
    }

    private fun scheduleFromJson(context: Context, alarmsJson: String) {
        val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        val prefs = context.getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        val fmt = SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.US)
        val nowMs = System.currentTimeMillis()
        val activeIds = mutableListOf<String>()

        try {
            val arr = JSONArray(alarmsJson)
            for (i in 0 until arr.length()) {
                val obj: JSONObject = arr.optJSONObject(i) ?: continue
                val id = obj.optInt("id", 0)
                val text = obj.optString("text", "").trim()
                val due = obj.optString("due", "").trim().replace("T", " ").take(16)
                val recurring = obj.optString("recurring", "none").trim()
                if (id <= 0 || text.isBlank() || due.length < 16) continue

                val parsedDate = try {
                    fmt.parse(due)
                } catch (_: Exception) {
                    null
                } ?: continue

                val cal = Calendar.getInstance().apply { time = parsedDate }
                if (recurring == "daily" || recurring == "weekly") {
                    val stepDays = if (recurring == "daily") 1 else 7
                    while (cal.timeInMillis < nowMs - 30_000L) {
                        cal.add(Calendar.DAY_OF_YEAR, stepDays)
                    }
                } else if (cal.timeInMillis < nowMs - 45_000L) {
                    continue
                }

                val triggerAtMs = maxOf(cal.timeInMillis, nowMs + 1500L)
                val effectiveDue = fmt.format(cal.time)
                val reqIntent = Intent(context, ReminderAlarmReceiver::class.java).apply {
                    putExtra(ReminderAlarmReceiver.EXTRA_ALARM_ID, id)
                    putExtra(ReminderAlarmReceiver.EXTRA_TEXT, text)
                    putExtra(ReminderAlarmReceiver.EXTRA_DUE, effectiveDue)
                    putExtra(ReminderAlarmReceiver.EXTRA_RECURRING, recurring)
                }
                val pi = PendingIntent.getBroadcast(
                    context,
                    requestCodeForId(id),
                    reqIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )

                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        if (am.canScheduleExactAlarms()) {
                            am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
                        } else {
                            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
                        }
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
                    } else {
                        am.setExact(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
                    }
                    activeIds.add(id.toString())
                } catch (_: SecurityException) {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
                        } else {
                            am.set(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
                        }
                        activeIds.add(id.toString())
                    } catch (_: Exception) {
                    }
                }
            }
        } catch (_: Exception) {
        }

        prefs.edit().putString(PREF_ALARM_IDS, activeIds.joinToString(",")).apply()
    }

    private fun requestCodeForId(id: Int): Int = 60000 + (kotlin.math.abs(id) % 10000)
}
