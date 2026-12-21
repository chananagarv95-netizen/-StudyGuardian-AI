package com.studyguardian.sgnative

import android.app.ActivityManager
import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.os.Process
import android.os.StatFs
import android.os.SystemClock
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Native services for the child app, exposed on `com.studyguardian.child/native`.
 *
 * Being a plugin (not code in MainActivity) means Flutter registers it in
 * every engine, including the one WorkManager starts for background sync.
 */
class SgNativePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "com.studyguardian.child/native")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "getUsageStats" -> {
                    val start = call.argument<Number>("startTime")?.toLong() ?: 0L
                    val end = call.argument<Number>("endTime")?.toLong() ?: System.currentTimeMillis()
                    result.success(getUsage(start, end))
                }
                "hasUsagePermission" -> result.success(hasUsagePermission())
                "requestUsagePermission" -> {
                    openSettings(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
                    result.success(null)
                }
                "getDeviceStatus" -> result.success(getDeviceStatus())
                "getForegroundApp" -> result.success(getForegroundApp())
                "startForegroundService" -> {
                    MonitoringService.start(context)
                    result.success(null)
                }
                "stopForegroundService" -> {
                    MonitoringService.stop(context)
                    result.success(null)
                }
                "isForegroundServiceRunning" -> result.success(MonitoringService.isRunning)
                "isBatteryOptimizationDisabled" -> result.success(isBatteryOptimizationDisabled())
                "requestDisableBatteryOptimization" -> {
                    requestDisableBatteryOptimization()
                    result.success(null)
                }
                "getInstalledApps" -> result.success(getInstalledApps())
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("native_error", e.message, null)
        }
    }

    // ── Usage ────────────────────────────────────────────────────────────────

    private fun hasUsagePermission(): Boolean {
        val appOps = context.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            appOps.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), context.packageName)
        } else {
            @Suppress("DEPRECATION")
            appOps.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), context.packageName)
        }
        return mode == AppOpsManager.MODE_ALLOWED
    }

    /** StudyGuardian's own apps (child, parent, debug variants) never count as usage. */
    private fun isIgnored(pkg: String, ignored: Set<String>) =
        pkg in ignored || pkg.startsWith("com.studyguardian.")

    /** Packages that are not "apps the child used": ourselves, launchers, system UI. */
    private fun ignoredPackages(): Set<String> {
        val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        val launchers = context.packageManager.queryIntentActivities(home, 0)
            .map { it.activityInfo.packageName }
        return (launchers + context.packageName + "com.android.systemui").toSet()
    }

    /**
     * Replays UsageEvents for [start, end) and returns
     * `{apps: [{packageName, appName, foregroundTime, openCount, longestSession,
     * backgroundTime}], unlockCount, appSwitchCount}` with times in minutes.
     *
     * Events, unlike queryUsageStats(INTERVAL_DAILY), are not bucketed, so a
     * package is never counted twice and opens / sessions are real.
     */
    private fun getUsage(start: Long, end: Long): Map<String, Any> {
        if (!hasUsagePermission()) {
            throw IllegalStateException("Usage Access is unavailable")
        }
        val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        // Replay earlier events to recover the activity already foreground at start.
        val events = usm.queryEvents(maxOf(0L, start - 24 * 60 * 60_000L), end)
            ?: throw IllegalStateException("Usage events are unavailable")
        val ev = UsageEvents.Event()
        val ignored = ignoredPackages()

        val totalMs = HashMap<String, Long>()
        val opens = HashMap<String, Int>()
        val longestMs = HashMap<String, Long>()
        var unlocks = 0
        var switches = 0
        var curPkg: String? = null      // package currently in the foreground
        var curClass: String? = null    // its activity that is currently resumed
        var curStart = 0L               // when its current stretch began
        var sessionStart = 0L           // when its session began (stretches merged)
        var lastPkg: String? = null     // last package that was in the foreground
        var lastPauseAt = 0L
        var screenInteractive: Boolean? = null
        var pendingContinuation: Triple<String, String?, Long>? = null
        var lastRealResumeAt = -1L

        fun close(at: Long) {
            val p = curPkg ?: return
            val clippedEnd = minOf(at, end)
            totalMs[p] = (totalMs[p] ?: 0L) + maxOf(0L, clippedEnd - maxOf(curStart, start))
            longestMs[p] = maxOf(longestMs[p] ?: 0L,
                maxOf(0L, clippedEnd - maxOf(sessionStart, start)))
            lastPkg = p
            lastPauseAt = at
            curPkg = null
            curClass = null
        }

        fun continueActivity(marker: Triple<String, String?, Long>) {
            val (pkg, activity, t) = marker
            if (screenInteractive == false || isIgnored(pkg, ignored) || curPkg == pkg) return
            close(t)
            curPkg = pkg
            curClass = activity
            curStart = t
            sessionStart = t
        }

        while (events.hasNextEvent()) {
            events.getNextEvent(ev)
            val t = ev.timeStamp
            if (pendingContinuation != null && pendingContinuation!!.third != t) {
                continueActivity(pendingContinuation!!)
                pendingContinuation = null
            }
            when (ev.eventType) {
                // ACTIVITY_RESUMED (== MOVE_TO_FOREGROUND on older APIs)
                1 -> {
                    // A real resume at this timestamp supersedes a rollover marker.
                    pendingContinuation = null
                    lastRealResumeAt = t
                    val pkg = ev.packageName ?: continue
                    if (isIgnored(pkg, ignored)) { close(t); continue }
                    if (curPkg == pkg) { curClass = ev.className; continue }
                    close(t)
                    // Switching activities inside one app pauses then resumes
                    // within a moment: treat that as the same session.
                    val sameSession = lastPkg == pkg && t - lastPauseAt < 2000
                    if (!sameSession) {
                        if (t >= start) {
                            opens[pkg] = (opens[pkg] ?: 0) + 1
                            if (lastPkg != null && lastPkg != pkg) switches++
                        }
                        sessionStart = t
                    }
                    curPkg = pkg
                    curClass = ev.className
                    curStart = t
                }
                // ACTIVITY_PAUSED (== MOVE_TO_BACKGROUND). Only the activity that
                // is in front ends the stretch: when an app moves between its own
                // screens, the previous activity's late pause/stop must not cut
                // the session (Chrome launcher -> first-run lost 74 s this way).
                // ACTIVITY_STOPPED is ignored; it always follows a PAUSED.
                2 -> {
                    val pkg = ev.packageName ?: continue
                    // UsageEvents.Event has no public activity-instance ID, even on API 29+.
                    if (curPkg == pkg && (curClass == null || curClass == ev.className)) {
                        close(t)
                    }
                }
                // END_OF_DAY (3) is only a rollover marker; continuation (4)
                // carries the foreground package when its resume predates the lookback.
                4 -> {
                    val pkg = ev.packageName ?: continue
                    if (screenInteractive != false && t != lastRealResumeAt) {
                        pendingContinuation = Triple(pkg, ev.className, t)
                    }
                }
                15 -> screenInteractive = true
                // SCREEN_NON_INTERACTIVE: screen off ends the session
                16 -> {
                    pendingContinuation = null
                    screenInteractive = false
                    close(t)
                }
                26 -> {
                    pendingContinuation = null
                    close(t)
                    lastPkg = null
                    screenInteractive = false
                }
                27 -> {
                    pendingContinuation = null
                    curPkg = null
                    curClass = null
                    lastPkg = null
                    screenInteractive = null
                }
                // KEYGUARD_HIDDEN (API 28+): the device was unlocked
                18 -> if (t >= start) unlocks++
            }
        }
        pendingContinuation?.let { continueActivity(it) }
        close(minOf(end, System.currentTimeMillis()))

        val pm = context.packageManager
        val apps = totalMs.filter { it.value > 0 }.map { (pkg, ms) ->
            val name = try {
                pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
            } catch (_: Exception) { pkg }
            mapOf<String, Any>(
                "packageName" to pkg,
                "appName" to name,
                "foregroundTime" to toMinutes(ms),
                "backgroundTime" to 0,
                "openCount" to (opens[pkg] ?: 0),
                "longestSession" to toMinutes(longestMs[pkg] ?: 0L),
            )
        }
        return mapOf("apps" to apps, "unlockCount" to unlocks, "appSwitchCount" to switches)
    }

    private fun toMinutes(ms: Long): Int = ((ms + 30_000) / 60_000).toInt()

    private fun getForegroundApp(): String {
        if (!hasUsagePermission()) return ""
        val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val now = System.currentTimeMillis()
        val events = usm.queryEvents(now - 10 * 60_000, now)
        val ev = UsageEvents.Event()
        var current = ""
        while (events.hasNextEvent()) {
            events.getNextEvent(ev)
            if (ev.eventType == 1) current = ev.packageName ?: current
        }
        return current
    }

    // ── Device status ────────────────────────────────────────────────────────

    private fun getDeviceStatus(): Map<String, Any> {
        val r = mutableMapOf<String, Any>()
        val bm = context.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        r["battery"] = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        r["isCharging"] = bm.isCharging

        val stat = StatFs(Environment.getDataDirectory().path)
        r["storageTotal"] = stat.totalBytes
        r["storageUsed"] = stat.totalBytes - stat.availableBytes

        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val mem = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
        r["ramTotal"] = mem.totalMem
        r["ramUsed"] = mem.totalMem - mem.availMem

        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.activeNetwork?.let { cm.getNetworkCapabilities(it) }
        val wifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ?: false
        r["wifiConnected"] = wifi
        r["networkType"] = when {
            caps == null -> "none"
            wifi -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            else -> "other"
        }
        // The SSID needs location permission on Android 8.1+; without it the
        // system returns "<unknown ssid>", which we report as empty.
        r["wifiSSID"] = try {
            val wm = context.getSystemService(Context.WIFI_SERVICE) as WifiManager
            @Suppress("DEPRECATION")
            val ssid = wm.connectionInfo?.ssid?.trim('"') ?: ""
            if (ssid == "<unknown ssid>") "" else ssid
        } catch (_: Exception) { "" }

        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        r["screenOn"] = pm.isInteractive
        r["deviceUptime"] = (SystemClock.elapsedRealtime() / 1000).toInt()
        r["foregroundApp"] = getForegroundApp()

        val batteryIntent = context.registerReceiver(null, android.content.IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val tenths = batteryIntent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0
        r["temperature"] = tenths / 10.0
        r["batteryHealth"] = when (batteryIntent?.getIntExtra(BatteryManager.EXTRA_HEALTH, 0)) {
            BatteryManager.BATTERY_HEALTH_GOOD -> "good"
            BatteryManager.BATTERY_HEALTH_OVERHEAT -> "overheat"
            BatteryManager.BATTERY_HEALTH_DEAD -> "dead"
            BatteryManager.BATTERY_HEALTH_COLD -> "cold"
            BatteryManager.BATTERY_HEALTH_OVER_VOLTAGE -> "over_voltage"
            else -> "unknown"
        }
        r["signalStrength"] = 0 // ponytail: needs READ_PHONE_STATE; add if parents ask for it
        return r
    }

    // ── Battery optimization ─────────────────────────────────────────────────

    private fun isBatteryOptimizationDisabled(): Boolean {
        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        return pm.isIgnoringBatteryOptimizations(context.packageName)
    }

    @Suppress("BatteryLife")
    private fun requestDisableBatteryOptimization() {
        val direct = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
            Uri.parse("package:${context.packageName}"))
        if (!openSettings(direct)) {
            openSettings(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }
    }

    /** Starts a settings screen from the application context. */
    private fun openSettings(intent: Intent): Boolean = try {
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (_: Exception) { false }

    // ── Installed apps ───────────────────────────────────────────────────────

    private fun getInstalledApps(): List<Map<String, Any>> {
        val pm = context.packageManager
        return pm.getInstalledApplications(0).map { info ->
            mapOf<String, Any>(
                "packageName" to info.packageName,
                "appName" to pm.getApplicationLabel(info).toString(),
                "isSystemApp" to ((info.flags and android.content.pm.ApplicationInfo.FLAG_SYSTEM) != 0),
            )
        }
    }
}
