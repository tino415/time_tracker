package com.otin.time_tracker

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build

/** The one alarm a planned block is due. Arming replaces it. */
class PlanAlarm(private val context: Context) {
    private val alarmManager: AlarmManager = context.getSystemService(AlarmManager::class.java)
    private val notificationManager: NotificationManager =
        context.getSystemService(NotificationManager::class.java)

    data class Plan(
        val changeId: String,
        val startedAt: Long,
        val endsAt: Long,
        val title: String,
        val body: String,
    )

    fun arm(plan: Plan) {
        dismissShown()
        val firing = firingIntent(plan)
        if (canBeExact()) {
            alarmManager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, plan.endsAt, firing)
        } else {
            alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, plan.endsAt, firing)
        }
    }

    fun cancel() {
        dismissShown()
        alarmManager.cancel(firingIntent())
    }

    fun canBeExact(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarmManager.canScheduleExactAlarms()

    private fun dismissShown() = notificationManager.cancel(PlanAlarmReceiver.NOTIFICATION_ID)

    private fun firingIntent(plan: Plan? = null): PendingIntent {
        val intent = Intent(context, PlanAlarmReceiver::class.java)
        if (plan != null) {
            intent.putExtra(EXTRA_CHANGE_ID, plan.changeId)
                .putExtra(EXTRA_STARTED_AT, plan.startedAt)
                .putExtra(EXTRA_ENDS_AT, plan.endsAt)
                .putExtra(EXTRA_TITLE, plan.title)
                .putExtra(EXTRA_BODY, plan.body)
        }
        return PendingIntent.getBroadcast(
            context,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        private const val EXTRA_CHANGE_ID = "changeId"
        private const val EXTRA_STARTED_AT = "startedAt"
        private const val EXTRA_ENDS_AT = "endsAt"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_BODY = "body"

        fun planIn(intent: Intent): Plan? {
            return Plan(
                changeId = intent.getStringExtra(EXTRA_CHANGE_ID) ?: return null,
                startedAt = intent.getLongExtra(EXTRA_STARTED_AT, 0),
                endsAt = intent.getLongExtra(EXTRA_ENDS_AT, 0),
                title = intent.getStringExtra(EXTRA_TITLE) ?: return null,
                body = intent.getStringExtra(EXTRA_BODY) ?: return null,
            )
        }
    }
}
