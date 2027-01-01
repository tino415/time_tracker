package com.otin.time_tracker

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * The one alarm a planned block is due. Arming replaces it, and remembers the
 * plans it replaced, so that merging the newer block away can set the older
 * alarm again with no Flutter engine to ask.
 */
class PlanAlarm(private val context: Context) {
    private val alarmManager: AlarmManager = context.getSystemService(AlarmManager::class.java)
    private val notificationManager: NotificationManager =
        context.getSystemService(NotificationManager::class.java)
    private val remembered = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    data class Plan(
        val changeId: String,
        val startedAt: Long,
        val endsAt: Long,
        val title: String,
        val body: String,
    )

    fun arm(plan: Plan) = synchronized(lock) {
        val replaced = rememberedPlans().filter {
            isAhead(it) && it.startedAt < plan.startedAt && it.changeId != plan.changeId
        }
        remember(replaced + plan)
        setAlarm(plan)
    }

    fun cancel() = synchronized(lock) {
        remember(emptyList())
        cancelAlarm()
    }

    /** Arm [plan] when its end is ahead and nothing newer runs or is due. */
    fun armIfNewest(plan: Plan) = synchronized(lock) {
        val armed = rememberedPlans().lastOrNull()
        val olderThanArmed =
            armed != null && armed.changeId != plan.changeId && armed.startedAt >= plan.startedAt
        if (!isAhead(plan) || olderThanArmed || anotherBlockRuns(plan)) return@synchronized
        arm(plan)
    }

    /** The block that [changeId] opened is merged away: the alarm it replaced is due again. */
    fun disarm(changeId: String) = synchronized(lock) {
        val plans = rememberedPlans()
        val left = plans.filterNot { it.changeId == changeId }
        remember(left)
        if (plans.lastOrNull()?.changeId != changeId) return@synchronized
        left.lastOrNull(::isAhead)?.let(::setAlarm) ?: cancelAlarm()
    }

    /**
     * Whether a block other than [plan]'s, and no older than it, runs by now:
     * from what the last engine cached and what the watch has sent since. A
     * cached `current` of null is no other block: it is also what a
     * multi-activity one looks like.
     */
    fun anotherBlockRuns(plan: Plan): Boolean {
        val queue = File(context.filesDir, WearQueue.FILE_NAME)
        val cached = CurrentStateCache.read(File(context.filesDir, CurrentStateCache.FILE_NAME))
        val current = cached?.optJSONObject("current")
        val currentId = current?.optString("changeId")
        if (current != null &&
            currentId != plan.changeId &&
            current.optLong("startedAt") >= plan.startedAt &&
            !WearQueue.mergesAway(queue, currentId!!)
        ) {
            return true
        }
        return WearQueue.endsBlock(queue, plan.changeId, plan.startedAt)
    }

    private fun setAlarm(plan: Plan) {
        dismissShown()
        val firing = firingIntent(plan)
        if (canBeExact()) {
            alarmManager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, plan.endsAt, firing)
        } else {
            alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, plan.endsAt, firing)
        }
    }

    private fun cancelAlarm() {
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

    private fun rememberedPlans(): List<Plan> {
        val stored = JSONArray(remembered.getString(PLANS, null) ?: return emptyList())
        return (0 until stored.length()).map { planFrom(stored.getJSONObject(it)) }
    }

    private fun isAhead(plan: Plan): Boolean = plan.endsAt > System.currentTimeMillis()

    private fun remember(plans: List<Plan>) {
        val stored = JSONArray(plans.map(::jsonOf))
        remembered.edit().putString(PLANS, stored.toString()).apply()
    }

    private fun jsonOf(plan: Plan): JSONObject = JSONObject()
        .put(EXTRA_CHANGE_ID, plan.changeId)
        .put(EXTRA_STARTED_AT, plan.startedAt)
        .put(EXTRA_ENDS_AT, plan.endsAt)
        .put(EXTRA_TITLE, plan.title)
        .put(EXTRA_BODY, plan.body)

    private fun planFrom(json: JSONObject): Plan = Plan(
        changeId = json.getString(EXTRA_CHANGE_ID),
        startedAt = json.getLong(EXTRA_STARTED_AT),
        endsAt = json.getLong(EXTRA_ENDS_AT),
        title = json.getString(EXTRA_TITLE),
        body = json.getString(EXTRA_BODY),
    )

    companion object {
        const val PREFERENCES = "plan_alarm"

        private const val PLANS = "plans"
        private val lock = Any()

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
