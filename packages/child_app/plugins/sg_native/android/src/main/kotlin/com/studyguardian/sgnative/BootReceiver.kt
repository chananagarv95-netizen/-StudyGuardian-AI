package com.studyguardian.sgnative

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Restarts the monitoring notification after a reboot, if it was on. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val boot = intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == "android.intent.action.QUICKBOOT_POWERON" ||
            intent.action == "android.intent.action.REBOOT"
        if (boot && MonitoringService.isEnabled(context)) {
            MonitoringService.start(context)
        }
    }
}
