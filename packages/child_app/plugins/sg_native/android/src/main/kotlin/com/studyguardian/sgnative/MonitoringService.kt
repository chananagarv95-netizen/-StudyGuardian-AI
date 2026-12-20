package com.studyguardian.sgnative

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Persistent "monitoring active" notification. It keeps the child aware that
 * the device is monitored and makes the process less likely to be killed;
 * the data itself is collected by the Dart sync (app + WorkManager).
 */
class MonitoringService : Service() {

    companion object {
        private const val TAG = "MonitoringService"
        private const val NOTIFICATION_ID = 1001
        private const val CHANNEL_ID = "studyguardian_monitoring_channel"
        private const val PREFS = "sg_native"
        private const val KEY_ENABLED = "monitoring_enabled"

        @Volatile
        var isRunning = false
            private set

        fun start(context: Context) {
            prefs(context).edit().putBoolean(KEY_ENABLED, true).apply()
            ContextCompat.startForegroundService(context, Intent(context, MonitoringService::class.java))
        }

        fun stop(context: Context) {
            prefs(context).edit().putBoolean(KEY_ENABLED, false).apply()
            context.stopService(Intent(context, MonitoringService::class.java))
        }

        /** True once the app has started monitoring (survives reboots). */
        fun isEnabled(context: Context) = prefs(context).getBoolean(KEY_ENABLED, false)

        private fun prefs(context: Context) =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    }

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL_ID, "StudyGuardian Monitoring",
                NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shows that study-time monitoring is active"
            }
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        isRunning = true
        Log.i(TAG, "Monitoring service started")
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        isRunning = false
        super.onDestroy()
    }

    private fun buildNotification(): Notification {
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val pending = launch?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("StudyGuardian is active")
            .setContentText("Study time on this device is shared with your family.")
            .setSmallIcon(applicationInfo.icon)
            .setContentIntent(pending)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true)
            .build()
    }
}
