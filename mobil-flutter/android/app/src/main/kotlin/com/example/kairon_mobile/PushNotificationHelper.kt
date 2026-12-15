package com.example.kairon_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build

object PushNotificationHelper {
    const val CHANNEL_GUARD = "kairon_guard_alerts"
    const val CHANNEL_GENERAL = "kairon_general_alerts"
    const val CHANNEL_SERVICE = "kairon_guard_service"
    const val SERVICE_NOTIFICATION_ID = 1001
    const val EXTRA_TARGET_TAB = "kairon_target_tab"

    const val PREFS_NAME = "kairon_push_prefs"
    private const val KEY_SEEN_KEYS = "seen_alert_keys"
    private const val KEY_LAST_KIND_AT = "last_kind_alert_ms_"
    private const val KEY_LAST_MSG_HASH = "last_msg_hash_"

    @Volatile
    var isAppInForeground: Boolean = false

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val alarmSound = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        val notifSound = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)

        val guardAttrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION_EVENT)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()

        if (nm.getNotificationChannel(CHANNEL_GUARD) == null) {
            val ch = NotificationChannel(
                CHANNEL_GUARD,
                "Bekçi & Güvenlik Alarmları",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Bekçi modunda hareket algılandığında anlık sesli ve titreşimli uyarılar"
                enableLights(true)
                lightColor = Color.RED
                enableVibration(true)
                vibrationPattern = longArrayOf(0L, 350L, 150L, 450L, 150L, 450L)
                setSound(alarmSound, guardAttrs)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            nm.createNotificationChannel(ch)
        }

        if (nm.getNotificationChannel(CHANNEL_GENERAL) == null) {
            val genAttrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            val ch = NotificationChannel(
                CHANNEL_GENERAL,
                "Kairon Uyarı & Özet Bildirimleri",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Alarmlar, sağlık hatırlatmaları, Pomodoro ve özet rapor bildirimleri"
                enableLights(true)
                lightColor = Color.CYAN
                enableVibration(true)
                vibrationPattern = longArrayOf(0L, 250L, 120L, 250L)
                setSound(notifSound, genAttrs)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            nm.createNotificationChannel(ch)
        }

        if (nm.getNotificationChannel(CHANNEL_SERVICE) == null) {
            val ch = NotificationChannel(
                CHANNEL_SERVICE,
                "Kairon Arka Plan İzleme",
                NotificationManager.IMPORTANCE_MIN
            ).apply {
                description = "Uygulama kapalıyken Bekçi ve alarm bildirimlerini dinler"
                setShowBadge(false)
                enableVibration(false)
                setSound(null, null)
            }
            nm.createNotificationChannel(ch)
        }
    }

    fun buildForegroundServiceNotification(
        context: Context,
        guardActive: Boolean,
        connected: Boolean
    ): Notification {
        ensureChannels(context)
        val openIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(EXTRA_TARGET_TAB, if (guardActive) 1 else 0)
        }
        val pi = PendingIntent.getActivity(
            context,
            901,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val title = if (guardActive) "Kairon Bekçi Nöbeti Aktif" else "Kairon Bildirim Servisi Hazır"
        val text = if (guardActive) {
            if (connected) "PIR hareket alarmları anlık dinleniyor"
            else "Bağlantı yenileniyor (arka plan koruması açık)"
        } else {
            if (connected) "Uygulama kapalıyken anlık push bildirimler açık"
            else "Arka plan push dinleyicisi bağlanıyor..."
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_SERVICE)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }

        return builder
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setContentIntent(pi)
            .setCategory(Notification.CATEGORY_SERVICE)
            .build()
    }

    @Synchronized
    fun showAlertNotification(
        context: Context,
        title: String,
        body: String,
        kind: String,
        dedupKey: String? = null
    ): Boolean {
        ensureChannels(context)
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()

        // 1. Kesin ID tekrari engeli (app_inbox id vb.)
        if (!dedupKey.isNullOrBlank()) {
            val seenRaw = prefs.getString(KEY_SEEN_KEYS, "") ?: ""
            val seenList = seenRaw.split("|").filter { it.isNotBlank() }.toMutableList()
            if (seenList.contains(dedupKey)) {
                return false
            }
            seenList.add(dedupKey)
            while (seenList.size > 40) seenList.removeAt(0)
            prefs.edit().putString(KEY_SEEN_KEYS, seenList.joinToString("|")).apply()
        }

        // 2. Broadcast ve DB Insert/AlarmManager cift dusmesini engelle
        val normHash = if (kind == "alarm") {
            body.trim().hashCode()
        } else {
            (title.trim() + "|" + body.trim()).hashCode()
        }
        val windowMs = if (kind == "alarm") 25000L else 12000L
        val lastAt = prefs.getLong(KEY_LAST_KIND_AT + kind, 0L)
        val lastHash = prefs.getInt(KEY_LAST_MSG_HASH + kind, 0)
        if (lastAt > 0L && (now - lastAt) < windowMs && lastHash == normHash) {
            return false
        }
        prefs.edit()
            .putLong(KEY_LAST_KIND_AT + kind, now)
            .putInt(KEY_LAST_MSG_HASH + kind, normHash)
            .apply()

        val isHighSecurity = (kind == "guard" || kind == "alarm")
        val channelId = if (isHighSecurity) CHANNEL_GUARD else CHANNEL_GENERAL
        val targetTab = when (kind) {
            "alarm" -> 2
            "guard", "care", "office", "report", "summary" -> 4
            else -> 4
        }

        val tapIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_TARGET_TAB, targetTab)
        }
        val pi = PendingIntent.getActivity(
            context,
            2000 + targetTab,
            tapIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
                .setPriority(if (isHighSecurity) Notification.PRIORITY_MAX else Notification.PRIORITY_HIGH)
                .setDefaults(Notification.DEFAULT_ALL)
        }

        builder
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setSmallIcon(R.mipmap.ic_launcher)
            .setColor(if (kind == "guard") Color.rgb(255, 61, 61) else Color.rgb(0, 229, 255))
            .setAutoCancel(true)
            .setWhen(now)
            .setShowWhen(true)
            .setCategory(if (kind == "guard" || kind == "alarm") Notification.CATEGORY_ALARM else Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setContentIntent(pi)

        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val notifId = 3000 + ((now and 0x7FFF).toInt())
        nm.notify(notifId, builder.build())
        return true
    }
}
