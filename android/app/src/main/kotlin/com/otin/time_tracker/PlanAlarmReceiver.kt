package com.otin.time_tracker

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import java.io.File

/**
 * Says that the planned time is up, unless another block runs by now. Works with
 * no Flutter engine, so it asks what the last one cached and what the watch has
 * sent since.
 */
class PlanAlarmReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val plan = PlanAlarm.planIn(intent) ?: return
        if (anotherBlockRuns(context, plan)) return
        notify(context, plan)
    }

    /** A cached `current` of null is no other block: it is also what a multi-activity one looks like. */
    private fun anotherBlockRuns(context: Context, plan: PlanAlarm.Plan): Boolean {
        val cached = CurrentStateCache.read(File(context.filesDir, CurrentStateCache.FILE_NAME))
        val current = cached?.optJSONObject("current")
        if (current != null && current.optString("changeId") != plan.changeId) return true
        return WearQueue.endsBlock(
            File(context.filesDir, WearQueue.FILE_NAME),
            plan.changeId,
            plan.startedAt,
        )
    }

    private fun notify(context: Context, plan: PlanAlarm.Plan) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                context.getString(R.string.plan_alarm_channel),
                NotificationManager.IMPORTANCE_HIGH,
            ),
        )
        manager.notify(
            NOTIFICATION_ID,
            Notification.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_plan_alarm)
                .setContentTitle(plan.title)
                .setContentText(plan.body)
                .setCategory(Notification.CATEGORY_REMINDER)
                .setContentIntent(MainActivity.openAppPendingIntent(context))
                .setAutoCancel(true)
                .build(),
        )
    }

    companion object {
        const val CHANNEL_ID = "plan_alarm"
        const val NOTIFICATION_ID = 1
    }
}
