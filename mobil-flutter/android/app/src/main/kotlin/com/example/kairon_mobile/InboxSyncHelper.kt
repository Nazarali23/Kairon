package com.example.kairon_mobile

import android.content.Context
import android.content.Intent
import android.os.Build
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.TimeUnit

object InboxSyncHelper {
    val httpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(12, TimeUnit.SECONDS)
            .build()
    }

    fun execRestGet(url: String, anonKey: String, bearer: String): Pair<Int, String> {
        val req = Request.Builder()
            .url(url)
            .addHeader("apikey", anonKey)
            .addHeader("Authorization", "Bearer $bearer")
            .get()
            .build()
        return try {
            httpClient.newCall(req).execute().use { resp ->
                resp.code to (resp.body?.string() ?: "")
            }
        } catch (_: Exception) {
            0 to ""
        }
    }

    fun refreshSessionToken(context: Context, supaUrl: String, anonKey: String): String? {
        val prefs = context.getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        val rt = prefs.getString("refresh_token", "") ?: ""
        if (rt.isBlank()) return null

        val payload = JSONObject().put("refresh_token", rt).toString()
        val req = Request.Builder()
            .url("$supaUrl/auth/v1/token?grant_type=refresh_token")
            .addHeader("apikey", anonKey)
            .addHeader("Content-Type", "application/json")
            .post(payload.toRequestBody("application/json".toMediaType()))
            .build()
        return try {
            httpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return null
                val json = JSONObject(resp.body?.string() ?: return null)
                val newAccess = json.optString("access_token", "")
                val newRefresh = json.optString("refresh_token", rt)
                if (newAccess.isNotBlank()) {
                    prefs.edit()
                        .putString("access_token", newAccess)
                        .putString("refresh_token", newRefresh)
                        .apply()
                    newAccess
                } else null
            }
        } catch (_: Exception) {
            null
        }
    }

    /** Okunmamis app_inbox bildirimlerini (alert/report/summary) ve uzaktan bekci modunu kontrol eder. */
    fun pollInboxAndGuardMode(
        context: Context,
        onTokenRefreshed: ((String) -> Unit)? = null
    ): Boolean {
        val prefs = context.getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
        val supaUrl = prefs.getString("supabase_url", "") ?: ""
        val anonKey = prefs.getString("anon_key", "") ?: ""
        var token = prefs.getString("access_token", "") ?: ""
        val myUid = prefs.getString("user_id", "") ?: ""
        val bgEnabled = prefs.getBoolean("bg_enabled", false)
        var guardActive = prefs.getBoolean("guard_active", false)
        if (!bgEnabled || supaUrl.isBlank() || anonKey.isBlank() || token.isBlank()) return guardActive

        var watermarkMs = prefs.getLong("alert_watermark_ms", 0L)
        if (watermarkMs <= 0L) {
            watermarkMs = System.currentTimeMillis() - 10_000L
            prefs.edit().putLong("alert_watermark_ms", watermarkMs).apply()
        }
        val sdf = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        val sinceIso = sdf.format(Date(watermarkMs))

        var endpoint = "$supaUrl/rest/v1/app_inbox?select=id,title,body,kind,created_at,user_id" +
            "&kind=in.(alert,report,summary)&is_read=eq.false&created_at=gte.${urlEnc(sinceIso)}&order=created_at.desc&limit=8"
        if (myUid.isNotBlank()) {
            endpoint += "&or=${urlEnc("(user_id.eq.$myUid,user_id.is.null)")}"
        }

        var codeAndBody = execRestGet(endpoint, anonKey, token)
        if (codeAndBody.first == 401) {
            val newTok = refreshSessionToken(context, supaUrl, anonKey)
            if (!newTok.isNullOrBlank()) {
                token = newTok
                onTokenRefreshed?.invoke(newTok)
                codeAndBody = execRestGet(endpoint, anonKey, token)
            }
        }
        if (codeAndBody.first in 200..299 && codeAndBody.second.isNotBlank()) {
            try {
                val arr = JSONArray(codeAndBody.second)
                for (i in (arr.length() - 1) downTo 0) {
                    val obj = arr.getJSONObject(i)
                    val id = obj.optString("id", "")
                    val rawKind = obj.optString("kind", "summary")
                    val title = obj.optString("title", "").ifBlank {
                        if (rawKind == "alert") "Bekçi Alarmı: Hareket Algılandı!" else "Kairon Rapor & Özet"
                    }
                    val isAlarm = title.startsWith("Hatırlatıcı")
                    val notifKind = if (rawKind == "alert") "guard" else if (isAlarm) "alarm" else "report"
                    val body = obj.optString("body", "").ifBlank {
                        if (rawKind == "alert") "Robot alanda hareket tespit etti!" else "Yeni özet raporu hazır."
                    }
                    if (!PushNotificationHelper.isAppInForeground) {
                        PushNotificationHelper.showAlertNotification(
                            context,
                            title,
                            body,
                            notifKind,
                            if (id.isNotBlank()) "inbox_$id" else null
                        )
                    }
                }
                if (arr.length() > 0) {
                    prefs.edit().putLong("alert_watermark_ms", System.currentTimeMillis() - 2000L).apply()
                }
            } catch (_: Exception) {
            }
        }

        // Bekci aktiflik durumunu tazele (uzaktan robottan acilmis/kapatilmis olabilir)
        val modeUrl = "$supaUrl/rest/v1/robot_state?select=active_mode&id=eq.1&limit=1"
        val modeRes = execRestGet(modeUrl, anonKey, token)
        if (modeRes.first in 200..299 && modeRes.second.isNotBlank()) {
            try {
                val arr = JSONArray(modeRes.second)
                if (arr.length() > 0) {
                    val modeBits = arr.getJSONObject(0).optInt("active_mode", 0)
                    val newGuard = (modeBits and 8) != 0
                    if (newGuard != guardActive) {
                        guardActive = newGuard
                        prefs.edit().putBoolean("guard_active", newGuard).apply()
                        if (newGuard && !GuardMonitorService.isRunning) {
                            val svc = Intent(context, GuardMonitorService::class.java).apply {
                                action = GuardMonitorService.ACTION_SYNC
                            }
                            try {
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                    context.startForegroundService(svc)
                                } else {
                                    context.startService(svc)
                                }
                            } catch (_: Exception) {
                            }
                        }
                    }
                }
            } catch (_: Exception) {
            }
        }
        return guardActive
    }

    fun urlEnc(s: String): String = URLEncoder.encode(s, "UTF-8")
}
