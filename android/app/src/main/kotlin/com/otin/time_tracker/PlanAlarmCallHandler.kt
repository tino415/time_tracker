package com.otin.time_tracker

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Answers `ChannelPlanAlerts` on the `time_tracker/plan_alarm` channel. */
class PlanAlarmCallHandler(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val alarm = PlanAlarm(activity.applicationContext)
    private val notificationManager = activity.getSystemService(NotificationManager::class.java)
    private val asked = activity.getSharedPreferences(PlanAlarm.PREFERENCES, Context.MODE_PRIVATE)

    private val awaitingPermission = mutableListOf<MethodChannel.Result>()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "arm" -> arm(call, result)
            "cancel" -> {
                alarm.cancel()
                result.success(null)
            }
            "access" -> result.success(access())
            "requestAccess" -> requestAccess(result)
            else -> result.notImplemented()
        }
    }

    fun onRequestPermissionsResult(requestCode: Int) {
        if (requestCode != PERMISSION_REQUEST) return
        if (canNotify()) askForExactAlarms()
        answerAwaiting()
    }

    fun detach() = answerAwaiting()

    private fun arm(call: MethodCall, result: MethodChannel.Result) {
        val changeId = call.argument<String>("changeId")
        val startedAt = call.argument<Number>("startedAt")
        val endsAt = call.argument<Number>("endsAt")
        val title = call.argument<String>("title")
        val body = call.argument<String>("body")
        if (changeId == null || startedAt == null || endsAt == null || title == null || body == null) {
            result.error("invalid_args", "arm requires changeId, startedAt, endsAt, title and body", null)
            return
        }
        alarm.arm(PlanAlarm.Plan(changeId, startedAt.toLong(), endsAt.toLong(), title, body))
        result.success(null)
    }

    private fun access(): String = when {
        canNotify() && alarm.canBeExact() -> "granted"
        asked.getBoolean(ASKED, false) -> "refused"
        else -> "unasked"
    }

    private fun requestAccess(result: MethodChannel.Result) {
        if (awaitingPermission.isNotEmpty()) {
            awaitingPermission += result
            return
        }
        val permissionDialogCanShow = permissionDialogCanShow()
        asked.edit().putBoolean(ASKED, true).apply()
        if (permissionDialogCanShow) {
            awaitingPermission += result
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), PERMISSION_REQUEST)
            return
        }
        if (canNotify()) askForExactAlarms() else openNotificationSettings()
        result.success(access())
    }

    private fun canNotify(): Boolean {
        val channel = notificationManager.getNotificationChannel(PlanAlarmReceiver.CHANNEL_ID)
        return notificationManager.areNotificationsEnabled() &&
            channel?.importance != NotificationManager.IMPORTANCE_NONE
    }

    /** After a refusal Android shows the dialog once more, and never again after a second one. */
    private fun permissionDialogCanShow(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) return false
        return !asked.getBoolean(ASKED, false) || activity.shouldShowRequestPermissionRationale(permission)
    }

    private fun askForExactAlarms() {
        if (alarm.canBeExact() || Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        openIfPresent(
            Intent(
                Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                Uri.fromParts("package", activity.packageName, null),
            ),
        )
    }

    private fun openNotificationSettings() {
        openIfPresent(
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName),
        )
    }

    private fun openIfPresent(settings: Intent) {
        try {
            activity.startActivity(settings)
        } catch (e: ActivityNotFoundException) {
            Log.w("PlanAlarm", "this device has no screen for ${settings.action}")
        }
    }

    private fun answerAwaiting() {
        val access = access()
        awaitingPermission.forEach { it.success(access) }
        awaitingPermission.clear()
    }

    companion object {
        const val PERMISSION_REQUEST = 4201
        private const val ASKED = "asked"
    }
}
