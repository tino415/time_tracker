package com.otin.time_tracker

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.view.inputmethod.InputMethodManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var wearBridge: WearBridge? = null
    private var windowChannel: MethodChannel? = null
    private var planAlarmChannel: MethodChannel? = null
    private var planAlarmHandler: PlanAlarmCallHandler? = null
    private var viewTopInWindow = 0.0

    private val flutterView: View?
        get() = findViewById(FLUTTER_VIEW_ID)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Phone vs Wear OS detection, consumed by _detectIsWatch() in main.dart.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "time_tracker/platform",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isWatch" -> {
                    val pm = applicationContext.packageManager
                    result.success(pm.hasSystemFeature(PackageManager.FEATURE_WATCH))
                }
                else -> result.notImplemented()
            }
        }

        windowChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "time_tracker/window",
        ).also {
            it.setMethodCallHandler(
                WindowCallHandler(
                    flutterView = { flutterView },
                    viewTopInWindow = { viewTopInWindow },
                    inputMethodManager = { getSystemService(InputMethodManager::class.java) },
                ),
            )
        }

        val planAlarm = PlanAlarmCallHandler(this).also { planAlarmHandler = it }
        planAlarmChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "time_tracker/plan_alarm",
        ).also { it.setMethodCallHandler(planAlarm) }

        // Attached on both form factors: one APK, and the protocol is symmetric
        // enough that the phone side is just a different set of message types.
        wearBridge = WearBridge(this, flutterEngine.dartExecutor.binaryMessenger).also { it.attach() }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val view = flutterView ?: return
        // Ahead of the focusable buttons of a DeX title bar.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) view.isFocusedByDefault = true
        view.viewTreeObserver.addOnGlobalLayoutListener { reportViewTopInWindow(view) }
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            flutterView?.let { focusWhenPressed(it, event) }
        }
        return super.dispatchTouchEvent(event)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) return
        window.decorView.requestApplyInsets()
        if (currentFocus == null) flutterView?.requestFocus()
        flutterView?.let(::reportViewTopInWindow)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        wearBridge?.detach()
        wearBridge = null
        windowChannel?.setMethodCallHandler(null)
        windowChannel = null
        planAlarmHandler?.detach()
        planAlarmHandler = null
        planAlarmChannel?.setMethodCallHandler(null)
        planAlarmChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        planAlarmHandler?.onRequestPermissionsResult(requestCode)
    }

    private fun focusWhenPressed(view: View, event: MotionEvent) {
        if (view.hasFocus() || !view.containsWindowPoint(event.x, event.y)) return
        view.requestFocus()
    }

    private fun reportViewTopInWindow(view: View) {
        val top = view.locationInWindow()[1] / view.resources.displayMetrics.density.toDouble()
        if (top == viewTopInWindow) return
        viewTopInWindow = top
        windowChannel?.invokeMethod("viewTopInWindow", top)
    }

    private fun View.containsWindowPoint(x: Float, y: Float): Boolean {
        val (left, top) = locationInWindow()
        return x >= left && x < left + width && y >= top && y < top + height
    }

    private fun View.locationInWindow(): IntArray = IntArray(2).also(::getLocationInWindow)

    companion object {
        fun openAppPendingIntent(context: Context): PendingIntent =
            PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
    }
}
