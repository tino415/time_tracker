package com.otin.time_tracker

import android.Manifest
import android.app.Activity
import android.app.AlarmManager
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.Intent
import android.provider.Settings
import androidx.test.core.app.ApplicationProvider
import com.otin.time_tracker.support.RecordingResult
import io.flutter.plugin.common.MethodCall
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowAlarmManager

@RunWith(RobolectricTestRunner::class)
class PlanAlarmCallHandlerTest {

    private val application: Application = ApplicationProvider.getApplicationContext()
    private val alarms = shadowOf(application.getSystemService(AlarmManager::class.java))
    private val notificationManager = application.getSystemService(NotificationManager::class.java)
    private lateinit var activity: Activity
    private lateinit var handler: PlanAlarmCallHandler

    @Before
    fun setUp() {
        activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        handler = PlanAlarmCallHandler(activity)
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
    }

    // --- arm and cancel ------------------------------------------------------

    @Test
    fun `arm sets one exact alarm at the end that fires while idle`() {
        call("arm", plan(endsAt = 2_000))

        val alarm = alarms.scheduledAlarms.single()
        assertEquals(2_000, alarm.triggerAtMs)
        assertEquals(AlarmManager.RTC_WAKEUP, alarm.type)
        assertEquals(0, alarm.windowLengthMs)
        assertTrue(alarm.isAllowWhileIdle)
    }

    @Test
    fun `without exact alarms arm still sets one that may be late`() {
        ShadowAlarmManager.setCanScheduleExactAlarms(false)

        call("arm", plan(endsAt = 2_000))

        val alarm = alarms.scheduledAlarms.single()
        assertEquals(2_000, alarm.triggerAtMs)
        assertTrue(alarm.windowLengthMs != 0L)
    }

    @Test
    fun `arming again replaces the alarm and its text`() {
        call("arm", plan(endsAt = 2_000, title = "first"))
        call("arm", plan(endsAt = 3_000, title = "second"))

        val alarm = alarms.scheduledAlarms.single()
        assertEquals(3_000, alarm.triggerAtMs)
        assertEquals("second", PlanAlarm.planIn(shadowOf(alarm.operation).savedIntent)?.title)
    }

    @Test
    fun `cancel drops the alarm and what was shown`() {
        call("arm", plan(endsAt = 2_000))
        notificationManager.notify(
            PlanAlarmReceiver.NOTIFICATION_ID,
            Notification.Builder(application, "any").build(),
        )

        call("cancel")

        assertTrue(alarms.scheduledAlarms.isEmpty())
        assertTrue(shadowOf(notificationManager).allNotifications.isEmpty())
    }

    @Test
    fun `arm without its arguments is an error`() {
        val result = call("arm", mapOf("changeId" to "c1"))

        assertEquals("invalid_args", result.errorCode)
        assertTrue(alarms.scheduledAlarms.isEmpty())
    }

    // --- access ----------------------------------------------------------------

    @Test
    fun `access is granted with notifications and exact alarms`() {
        allowNotifications(true)

        assertEquals("granted", call("access").successValue)
    }

    @Test
    fun `access is unasked until it is asked for, then refused`() {
        allowNotifications(false)
        assertEquals("unasked", call("access").successValue)

        call("requestAccess")

        assertEquals("refused", call("access").successValue)
    }

    @Test
    fun `access needs exact alarms too`() {
        allowNotifications(true)
        ShadowAlarmManager.setCanScheduleExactAlarms(false)

        assertEquals("unasked", call("access").successValue)
    }

    @Test
    fun `access is refused when the plan's own channel is switched off`() {
        allowNotifications(true)
        call("requestAccess")
        notificationManager.createNotificationChannel(
            android.app.NotificationChannel(
                PlanAlarmReceiver.CHANNEL_ID,
                "Planned time is up",
                NotificationManager.IMPORTANCE_NONE,
            ),
        )

        assertEquals("refused", call("access").successValue)
    }

    @Test
    fun `the first request shows the dialog and answers after it`() {
        allowNotifications(false)

        val result = RecordingResult()
        handler.onMethodCall(MethodCall("requestAccess", null), result)
        val asked = shadowOf(activity).lastRequestedPermission
        assertEquals(listOf(Manifest.permission.POST_NOTIFICATIONS), asked.requestedPermissions.toList())
        assertNull(result.successValue)

        allowNotifications(true)
        handler.onRequestPermissionsResult(asked.requestCode)

        assertEquals("granted", result.awaitAnswer().successValue)
        assertTrue(settingsOpened().isEmpty())
    }

    @Test
    fun `a second request while the dialog is up waits for the same answer`() {
        allowNotifications(false)
        val first = call("requestAccess")

        val second = call("requestAccess")
        assertNull(second.successValue)
        assertTrue(settingsOpened().isEmpty())

        allowNotifications(true)
        handler.onRequestPermissionsResult(PlanAlarmCallHandler.PERMISSION_REQUEST)
        assertEquals("granted", first.awaitAnswer().successValue)
        assertEquals("granted", second.awaitAnswer().successValue)
    }

    @Test
    fun `a device without the settings screen still gets an answer`() {
        shadowOf(application).checkActivities(true)
        allowNotifications(true)
        ShadowAlarmManager.setCanScheduleExactAlarms(false)

        assertEquals("refused", call("requestAccess").successValue)
    }

    @Test
    fun `with notifications allowed the request opens the exact alarm setting`() {
        allowNotifications(true)
        ShadowAlarmManager.setCanScheduleExactAlarms(false)

        call("requestAccess")

        val opened = settingsOpened().single()
        assertEquals(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, opened.action)
        assertEquals("package:${application.packageName}", opened.dataString)
    }

    @Test
    fun `a refused dialog does not go on to the exact alarm setting`() {
        allowNotifications(false)
        ShadowAlarmManager.setCanScheduleExactAlarms(false)

        call("requestAccess")
        handler.onRequestPermissionsResult(PlanAlarmCallHandler.PERMISSION_REQUEST)

        assertTrue(settingsOpened().isEmpty())
    }

    @Test
    fun `once the dialog can no longer show, the request opens the notification settings`() {
        allowNotifications(false)
        call("requestAccess")
        handler.onRequestPermissionsResult(PlanAlarmCallHandler.PERMISSION_REQUEST)

        call("requestAccess")

        assertEquals(Settings.ACTION_APP_NOTIFICATION_SETTINGS, settingsOpened().single().action)
    }

    /** What the handler opened, without the permission dialog, itself an activity. */
    private fun settingsOpened(): List<Intent> =
        generateSequence { shadowOf(activity).nextStartedActivity }
            .filter { it.action?.startsWith("android.settings.") == true }
            .toList()

    private fun allowNotifications(allowed: Boolean) {
        shadowOf(notificationManager).setNotificationsEnabled(allowed)
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (allowed) shadowOf(application).grantPermissions(permission) else shadowOf(application).denyPermissions(permission)
    }

    private fun call(method: String, arguments: Any? = null): RecordingResult =
        RecordingResult().also { handler.onMethodCall(MethodCall(method, arguments), it) }

    private fun plan(endsAt: Long, title: String = "Payout todos · planned time is up") = mapOf(
        "changeId" to "c1",
        "startedAt" to 1_000L,
        "endsAt" to endsAt,
        "title" to title,
        "body" to "Planned until 14:25. Still tracking.",
    )
}
