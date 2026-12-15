package com.example.kairon_mobile

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class GuardMonitorService : Service() {
    companion object {
        private const val TAG = "KaironGuardSvc"
        const val ACTION_SYNC = "com.example.kairon_mobile.SYNC_GUARD_SERVICE"
        const val ACTION_STOP = "com.example.kairon_mobile.STOP_GUARD_SERVICE"

        @Volatile
        var isRunning: Boolean = false
    }

    private val client by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(25, TimeUnit.SECONDS)
            .build()
    }

    private val scheduler: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor()
    private val stopped = AtomicBoolean(false)
    private var ws: WebSocket? = null

    @Volatile
    private var wsConnected = false

    @Volatile
    private var guardActive = false

    private var reconnectBackoffSec = 3L
    private var tickCount = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        PushNotificationHelper.ensureChannels(this)
        val prefs = getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        guardActive = prefs.getBoolean("guard_active", false)
        startAsForeground()
        startWorkerLoops()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopServiceAndClearNotification()
            return START_NOT_STICKY
        }

        val prefs = getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        guardActive = prefs.getBoolean("guard_active", false)
        val enabled = prefs.getBoolean("bg_enabled", false)
        val anonKey = prefs.getString("anon_key", "") ?: ""
        val url = prefs.getString("supabase_url", "") ?: ""

        // Bekci Modu kapaliysa sabit servis & kalici bildirim calistirilmaz (pil dostu davranis)
        if (!enabled || !guardActive || anonKey.isBlank() || url.isBlank()) {
            stopServiceAndClearNotification()
            return START_NOT_STICKY
        }

        startAsForeground()

        if (intent?.action == ACTION_SYNC) {
            scheduler.execute {
                reconnectRealtime()
                checkAndSyncInbox()
            }
        }

        return START_STICKY
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {
        }
    }

    private fun stopServiceAndClearNotification() {
        stopped.set(true)
        stopForegroundCompat()
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(PushNotificationHelper.SERVICE_NOTIFICATION_ID)
        } catch (_: Exception) {
        }
        stopSelf()
    }

    private fun startAsForeground() {
        val notif = PushNotificationHelper.buildForegroundServiceNotification(
            this,
            guardActive = true,
            connected = wsConnected
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                PushNotificationHelper.SERVICE_NOTIFICATION_ID,
                notif,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            )
        } else {
            startForeground(PushNotificationHelper.SERVICE_NOTIFICATION_ID, notif)
        }
    }

    private fun updateServiceBanner() {
        if (stopped.get() || !guardActive) return
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(
                PushNotificationHelper.SERVICE_NOTIFICATION_ID,
                PushNotificationHelper.buildForegroundServiceNotification(this, true, wsConnected)
            )
        } catch (_: Exception) {
        }
    }

    private fun startWorkerLoops() {
        scheduler.scheduleWithFixedDelay({
            if (stopped.get()) return@scheduleWithFixedDelay
            try {
                tickCount++
                if (!guardActive) {
                    stopServiceAndClearNotification()
                    return@scheduleWithFixedDelay
                }
                if (wsConnected) {
                    ws?.send("""{"topic":"phoenix","event":"heartbeat","payload":{},"ref":"hb"}""")
                } else {
                    connectRealtimeIfNeeded()
                }
                if (!wsConnected || tickCount % 2 == 0) {
                    checkAndSyncInbox()
                }
            } catch (e: Exception) {
                Log.d(TAG, "loop error: ${e.message}")
            }
        }, 1, 20, TimeUnit.SECONDS)
    }

    private fun checkAndSyncInbox() {
        val stillGuard = InboxSyncHelper.pollInboxAndGuardMode(this) { newAccess ->
            if (wsConnected) {
                val tokMsg = JSONObject().apply {
                    put("topic", "realtime:kairon_bg_db")
                    put("event", "access_token")
                    put("payload", JSONObject().put("access_token", newAccess))
                    put("ref", "tok")
                }
                ws?.send(tokMsg.toString())
            }
        }
        if (!stillGuard) {
            guardActive = false
            stopServiceAndClearNotification()
        }
    }

    @Synchronized
    private fun reconnectRealtime() {
        try {
            ws?.close(1000, "resync")
        } catch (_: Exception) {
        }
        ws = null
        wsConnected = false
        connectRealtimeIfNeeded()
    }

    @Synchronized
    private fun connectRealtimeIfNeeded() {
        if (stopped.get() || !guardActive || ws != null) return
        val prefs = getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        val supaUrl = prefs.getString("supabase_url", "") ?: ""
        val anonKey = prefs.getString("anon_key", "") ?: ""
        val token = prefs.getString("access_token", "") ?: ""
        if (supaUrl.isBlank() || anonKey.isBlank()) return

        val host = Uri.parse(supaUrl).host ?: return
        val wsUrl = "wss://$host/realtime/v1/websocket?apikey=${InboxSyncHelper.urlEnc(anonKey)}&vsn=1.0.0"

        val req = Request.Builder().url(wsUrl).build()
        ws = client.newWebSocket(req, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                wsConnected = true
                reconnectBackoffSec = 3L
                updateServiceBanner()

                val liveJoin = JSONObject().apply {
                    put("topic", "realtime:kairon_live")
                    put("event", "phx_join")
                    put("payload", JSONObject().put("config", JSONObject().put("broadcast", JSONObject().put("self", false))))
                    put("ref", "1")
                }
                webSocket.send(liveJoin.toString())

                val pgArr = JSONArray().apply {
                    put(JSONObject().put("event", "INSERT").put("schema", "public").put("table", "app_inbox"))
                    put(JSONObject().put("event", "UPDATE").put("schema", "public").put("table", "robot_state"))
                }
                val dbJoinPayload = JSONObject().apply {
                    put("config", JSONObject().put("postgres_changes", pgArr))
                    if (token.isNotBlank()) put("access_token", token)
                }
                val dbJoin = JSONObject().apply {
                    put("topic", "realtime:kairon_bg_db")
                    put("event", "phx_join")
                    put("payload", dbJoinPayload)
                    put("ref", "2")
                }
                webSocket.send(dbJoin.toString())
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                try {
                    handleRealtimeJson(JSONObject(text))
                } catch (_: Exception) {
                }
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                wsConnected = false
                if (ws === webSocket) ws = null
                updateServiceBanner()
                scheduleReconnect()
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                wsConnected = false
                if (ws === webSocket) ws = null
                updateServiceBanner()
                scheduleReconnect()
            }
        })
    }

    private fun scheduleReconnect() {
        if (stopped.get() || !guardActive) return
        val delay = reconnectBackoffSec
        reconnectBackoffSec = minOf(reconnectBackoffSec * 2L, 30L)
        scheduler.schedule({
            if (!stopped.get() && guardActive) connectRealtimeIfNeeded()
        }, delay, TimeUnit.SECONDS)
    }

    private fun handleRealtimeJson(msg: JSONObject) {
        val prefs = getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        val myUid = prefs.getString("user_id", "") ?: ""
        val ev = msg.optString("event", "")

        if (ev == "broadcast") {
            val outer = msg.optJSONObject("payload") ?: return
            val bEvt = outer.optString("event", "")
            val bData = outer.optJSONObject("payload") ?: return
            val payloadUid = bData.optString("user_id", "")
            if (payloadUid.isNotBlank() && myUid.isNotBlank() && payloadUid != myUid) return

            when (bEvt) {
                "guard_alert" -> {
                    val body = bData.optString("msg", "").ifBlank { "Bekçi modunda hareket algılandı!" }
                    val dist = bData.optInt("dist_cm", -1)
                    val fullBody = if (dist > 0 && !body.contains("cm")) "$body (Mesafe: $dist cm)" else body
                    dispatchBackgroundAlert("Bekçi Güvenlik Alarmı!", fullBody, "guard", null)
                }
                "pc_report_ready" -> {
                    val title = bData.optString("title", "").ifBlank { "PC Rapor & Ekran Özeti" }
                    val body = bData.optString("body", "").ifBlank { "Yeni özet raporu hazır." }
                    dispatchBackgroundAlert(title, body, "report", null)
                }
                "alarm_fired" -> {
                    val id = bData.optInt("id", 0)
                    val due = bData.optString("due", "").trim().take(16)
                    val text = bData.optString("text", "").ifBlank { "Hatırlatıcı zamanı geldi!" }
                    val key = if (id > 0 && due.isNotBlank()) "alarm_${id}_${due}" else null
                    dispatchBackgroundAlert("Hatırlatıcı Zamanı!", text, "alarm", key)
                }
                "care_alert" -> {
                    val txt = bData.optString("msg", "").ifBlank { "Su içme ve esneme molası zamanı!" }
                    dispatchBackgroundAlert("Sağlık & Refakatçi", txt, "care", null)
                }
                "pomodoro_done", "pomodoro_break_done" -> {
                    val txt = bData.optString("msg", "").ifBlank {
                        if (bEvt == "pomodoro_break_done") "Mola bitti! Devam etmek için PIR sensörünü uyandır." else "Çalışma tamamlandı, mola başladı!"
                    }
                    dispatchBackgroundAlert("Odak / Pomodoro", txt, "pomodoro", null)
                }
                "robot_state_live" -> {
                    if (bData.has("active_mode")) {
                        val modeBits = bData.optInt("active_mode", 0)
                        val newGuard = (modeBits and 8) != 0
                        if (!newGuard) {
                            guardActive = false
                            prefs.edit().putBoolean("guard_active", false).apply()
                            stopServiceAndClearNotification()
                        }
                    }
                }
            }
        } else if (ev == "postgres_changes") {
            val data = msg.optJSONObject("payload")?.optJSONObject("data") ?: return
            val table = data.optString("table", "")
            val record = data.optJSONObject("record") ?: return
            if (table == "app_inbox") {
                val recUid = record.optString("user_id", "")
                if (recUid.isNotBlank() && myUid.isNotBlank() && recUid != myUid) return
                val rawKind = record.optString("kind", "")
                if (rawKind == "alert" || rawKind == "report" || rawKind == "summary") {
                    val id = record.optString("id", "")
                    val title = record.optString("title", "").ifBlank {
                        if (rawKind == "alert") "Bekçi Alarmı: Hareket Algılandı!" else "Kairon Rapor & Özet"
                    }
                    val isAlarm = title.startsWith("Hatırlatıcı")
                    val notifKind = if (rawKind == "alert") "guard" else if (isAlarm) "alarm" else "report"
                    val body = record.optString("body", "").ifBlank {
                        if (rawKind == "alert") "Robot alanda hareket tespit etti!" else "Yeni özet raporu hazır."
                    }
                    dispatchBackgroundAlert(title, body, notifKind, if (id.isNotBlank()) "inbox_$id" else null)
                }
            } else if (table == "robot_state") {
                val id = record.optInt("id", 1)
                if (id == 1 && record.has("active_mode")) {
                    val modeBits = record.optInt("active_mode", 0)
                    val newGuard = (modeBits and 8) != 0
                    if (!newGuard) {
                        guardActive = false
                        prefs.edit().putBoolean("guard_active", false).apply()
                        stopServiceAndClearNotification()
                    }
                }
            }
        }
    }

    private fun dispatchBackgroundAlert(title: String, body: String, kind: String, dedupKey: String?) {
        if (PushNotificationHelper.isAppInForeground) return
        acquireShortWakeLock()
        PushNotificationHelper.showAlertNotification(this, title, body, kind, dedupKey)
    }

    private fun acquireShortWakeLock() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            val wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "kairon:guardAlert")
            wl.acquire(4500L)
        } catch (_: Exception) {
        }
    }

    private fun scheduleRestartBroadcast() {
        val prefs = getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        if (!prefs.getBoolean("bg_enabled", false) || !prefs.getBoolean("guard_active", false)) return
        val restartIntent = Intent(this, BootAndRestartReceiver::class.java).apply {
            action = BootAndRestartReceiver.ACTION_RESTART_GUARD
        }
        val pi = PendingIntent.getBroadcast(
            this,
            777,
            restartIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val am = getSystemService(Context.ALARM_SERVICE) as AlarmManager
        am.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + 2500L, pi)
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        PushNotificationHelper.isAppInForeground = false
        scheduleRestartBroadcast()
        super.onTaskRemoved(rootIntent)
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        scheduleRestartBroadcast()
        stopServiceAndClearNotification()
    }

    override fun onDestroy() {
        isRunning = false
        stopped.set(true)
        stopForegroundCompat()
        try {
            ws?.close(1000, "destroyed")
        } catch (_: Exception) {
        }
        ws = null
        wsConnected = false
        scheduler.shutdownNow()
        super.onDestroy()
    }
}
