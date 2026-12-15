package com.example.kairon_mobile

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.example.kairon_mobile/push"
        private const val REQ_POST_NOTIF = 4102
    }

    private var pushChannel: MethodChannel? = null
    private var pendingPermResult: MethodChannel.Result? = null
    private var pendingLaunchTab: Int = -1

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        PushNotificationHelper.ensureChannels(this)
        PushNotificationHelper.isAppInForeground = true
        extractLaunchTab(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractLaunchTab(intent)
        if (pendingLaunchTab >= 0) {
            pushChannel?.invokeMethod("onNotificationTap", mapOf("tab" to pendingLaunchTab))
            pendingLaunchTab = -1
        }
    }

    private fun extractLaunchTab(intent: Intent?) {
        val tab = intent?.getIntExtra(PushNotificationHelper.EXTRA_TARGET_TAB, -1) ?: -1
        if (tab >= 0) {
            pendingLaunchTab = tab
        }
    }

    override fun onResume() {
        super.onResume()
        PushNotificationHelper.isAppInForeground = true
    }

    override fun onPause() {
        PushNotificationHelper.isAppInForeground = false
        super.onPause()
    }

    override fun onStop() {
        PushNotificationHelper.isAppInForeground = false
        super.onStop()
    }

    override fun onDestroy() {
        PushNotificationHelper.isAppInForeground = false
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pushChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "syncConfig" -> {
                        val url = call.argument<String>("supabaseUrl") ?: ""
                        val anonKey = call.argument<String>("anonKey") ?: ""
                        val accessToken = call.argument<String>("accessToken") ?: ""
                        val refreshToken = call.argument<String>("refreshToken") ?: ""
                        val userId = call.argument<String>("userId") ?: ""
                        val bgEnabled = call.argument<Boolean>("bgEnabled") ?: false
                        val guardActive = call.argument<Boolean>("guardActive") ?: false

                        val prefs = getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
                        val editor = prefs.edit()
                            .putString("supabase_url", url)
                            .putString("anon_key", anonKey)
                            .putString("access_token", accessToken)
                            .putString("refresh_token", refreshToken)
                            .putString("user_id", userId)
                            .putBoolean("bg_enabled", bgEnabled)
                            .putBoolean("guard_active", guardActive)
                        if (prefs.getLong("alert_watermark_ms", 0L) <= 0L) {
                            editor.putLong("alert_watermark_ms", System.currentTimeMillis() - 10_000L)
                        }
                        editor.apply()

                        val hasSession = bgEnabled && url.isNotBlank() && anonKey.isNotBlank() && accessToken.isNotBlank()
                        if (hasSession) {
                            InboxSyncJobService.schedule(this@MainActivity)
                        } else {
                            InboxSyncJobService.cancel(this@MainActivity)
                        }
                        syncBackgroundService(hasSession && guardActive)
                        result.success(true)
                    }
                    "setAppForeground" -> {
                        PushNotificationHelper.isAppInForeground = call.argument<Boolean>("foreground") ?: false
                        result.success(true)
                    }
                    "showNotification" -> {
                        val title = call.argument<String>("title") ?: "Kairon Bildirim"
                        val body = call.argument<String>("body") ?: ""
                        val kind = call.argument<String>("kind") ?: "guard"
                        val dedupKey = call.argument<String>("dedupKey")
                        val shown = PushNotificationHelper.showAlertNotification(this@MainActivity, title, body, kind, dedupKey)
                        result.success(shown)
                    }
                    "syncAlarms" -> {
                        val alarmsJson = call.argument<String>("alarmsJson") ?: "[]"
                        ReminderAlarmScheduler.syncAlarms(this@MainActivity, alarmsJson)
                        result.success(true)
                    }
                    "saveCarePrefs" -> {
                        val waterMin = call.argument<Int>("waterMin") ?: 30
                        val stretchMin = call.argument<Int>("stretchMin") ?: 45
                        val prefs = getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
                        prefs.edit()
                            .putInt("care_water_min", waterMin)
                            .putInt("care_stretch_min", stretchMin)
                            .apply()
                        result.success(true)
                    }
                    "loadCarePrefs" -> {
                        val prefs = getSharedPreferences(PushNotificationHelper.PREFS_NAME, Context.MODE_PRIVATE)
                        result.success(
                            mapOf(
                                "waterMin" to prefs.getInt("care_water_min", 30),
                                "stretchMin" to prefs.getInt("care_stretch_min", 45)
                            )
                        )
                    }
                    "requestNotificationPermission" -> {
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                            result.success(true)
                        } else if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
                            result.success(true)
                        } else {
                            pendingPermResult?.success(false)
                            pendingPermResult = result
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_POST_NOTIF)
                        }
                    }
                    "checkNotificationStatus" -> {
                        val granted = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                            true
                        } else {
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
                        }
                        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                        val batteryIgnored = pm.isIgnoringBatteryOptimizations(packageName)
                        result.success(
                            mapOf(
                                "granted" to granted,
                                "sdkInt" to Build.VERSION.SDK_INT,
                                "batteryIgnored" to batteryIgnored,
                                "serviceRunning" to GuardMonitorService.isRunning
                            )
                        )
                    }
                    "openBatteryOptimizationSettings" -> {
                        try {
                            val i = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                data = Uri.parse("package:$packageName")
                            }
                            startActivity(i)
                        } catch (_: Exception) {
                            try {
                                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            } catch (_: Exception) {
                            }
                        }
                        result.success(true)
                    }
                    "consumeLaunchTab" -> {
                        val t = pendingLaunchTab
                        pendingLaunchTab = -1
                        result.success(t)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun syncBackgroundService(shouldRun: Boolean) {
        try {
            val i = Intent(this, GuardMonitorService::class.java).apply {
                action = if (shouldRun) GuardMonitorService.ACTION_SYNC else GuardMonitorService.ACTION_STOP
            }
            if (shouldRun) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    startForegroundService(i)
                } else {
                    startService(i)
                }
            } else if (GuardMonitorService.isRunning) {
                startService(i)
            }
        } catch (_: Exception) {
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_POST_NOTIF) {
            val ok = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermResult?.success(ok)
            pendingPermResult = null
        }
    }
}
