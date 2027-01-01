package com.otin.time_tracker

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.otin.time_tracker.support.bookmarksPayload
import com.otin.time_tracker.support.envelope
import com.otin.time_tracker.support.idlePayload
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import java.io.File

/** The cache of [bookmarksPayload] names `c1`, started at [STARTED_AT]. */
@RunWith(RobolectricTestRunner::class)
class PlanAlarmReceiverTest {

    private val context: Context = ApplicationProvider.getApplicationContext()
    private val notificationManager = context.getSystemService(NotificationManager::class.java)

    @Test
    fun `notifies when the cache names the alarm's change`() {
        cache(bookmarksPayload())

        fire(plan(changeId = "c1"))

        val shown = shownNotification()!!
        assertEquals("Payout todos · planned time is up", shown.extras.getString(Notification.EXTRA_TITLE))
        assertEquals("Planned until 14:25. Still tracking.", shown.extras.getString(Notification.EXTRA_TEXT))
        assertEquals(
            MainActivity::class.java.name,
            shadowOf(shown.contentIntent).savedIntent.component?.className,
        )
    }

    @Test
    fun `its channel is high importance`() {
        cache(bookmarksPayload())

        fire(plan(changeId = "c1"))

        val channel = notificationManager.getNotificationChannel("plan_alarm")
        assertEquals(NotificationManager.IMPORTANCE_HIGH, channel.importance)
    }

    @Test
    fun `is silent when the cache names another change`() {
        cache(bookmarksPayload())

        fire(plan(changeId = "c0"))

        assertNull(shownNotification())
    }

    @Test
    fun `notifies when the cache has no single activity to name`() {
        cache(idlePayload())

        fire(plan(changeId = "c1"))

        assertTrue(shownNotification() != null)
    }

    @Test
    fun `is silent when the watch switched while the app was closed`() {
        cache(bookmarksPayload())
        park("switch", """{"changeSyncId":"c2","activityId":"a2","at":${STARTED_AT + 60_000}}""")

        fire(plan(changeId = "c1"))

        assertNull(shownNotification())
    }

    @Test
    fun `is silent when the watch merged the block away while the app was closed`() {
        cache(bookmarksPayload())
        park("merge", """{"changeSyncId":"c1","version":4}""")

        fire(plan(changeId = "c1"))

        assertNull(shownNotification())
    }

    @Test
    fun `notifies when the watch merged its own switch back while the app was closed`() {
        cache(bookmarksPayload())
        park("switch", """{"changeSyncId":"c2","activityId":"a2","at":${STARTED_AT + 60_000}}""")
        park("merge", """{"changeSyncId":"c2","version":2}""")

        fire(plan(changeId = "c1"))

        assertTrue(shownNotification() != null)
    }

    @Test
    fun `notifies when what the watch parked is about an earlier block`() {
        cache(bookmarksPayload())
        park("switch", """{"changeSyncId":"c0","activityId":"a2","at":${STARTED_AT - 60_000}}""")
        park("merge", """{"changeSyncId":"c0","version":4}""")

        fire(plan(changeId = "c1"))

        assertTrue(shownNotification() != null)
    }

    @Test
    fun `sounds over an older cached block`() {
        cache(bookmarksPayload())

        fire(plan(changeId = "back").copy(startedAt = STARTED_AT + 60_000))

        assertTrue(shownNotification() != null)
    }

    @Test
    fun `sounds over a newer cached block that the watch merged away`() {
        cache(bookmarksPayload())
        park("merge", """{"changeSyncId":"c1","version":4}""")

        fire(plan(changeId = "c0").copy(startedAt = STARTED_AT - 60_000))

        assertTrue(shownNotification() != null)
    }

    private fun plan(changeId: String) = PlanAlarm.Plan(
        changeId = changeId,
        startedAt = STARTED_AT,
        endsAt = STARTED_AT + 25 * 60_000,
        title = "Payout todos · planned time is up",
        body = "Planned until 14:25. Still tracking.",
    )

    private fun cache(payload: String) =
        CurrentStateCache.write(context, File(context.filesDir, CurrentStateCache.FILE_NAME), payload)

    private fun park(type: String, payload: String) =
        WearQueue.append(File(context.filesDir, WearQueue.FILE_NAME), envelope(type, payload))

    private fun fire(plan: PlanAlarm.Plan) {
        PlanAlarm(context).arm(plan)
        val alarm = shadowOf(context.getSystemService(android.app.AlarmManager::class.java)).peekNextScheduledAlarm()!!
        PlanAlarmReceiver().onReceive(context, shadowOf(alarm.operation).savedIntent)
    }

    private fun shownNotification(): Notification? =
        shadowOf(notificationManager).getNotification(PlanAlarmReceiver.NOTIFICATION_ID)

    private companion object {
        const val STARTED_AT = 1_756_400_000_000
    }
}
