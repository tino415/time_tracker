package com.otin.time_tracker

import android.view.View
import android.view.inputmethod.InputMethodManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Answers TitleBarInset and InputMethodRestart on the `time_tracker/window` channel. */
class WindowCallHandler(
    private val flutterView: () -> View?,
    private val viewTopInWindow: () -> Double,
    private val inputMethodManager: () -> InputMethodManager,
) : MethodChannel.MethodCallHandler {

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "viewTopInWindow" -> result.success(viewTopInWindow())
            "restartInput" -> {
                flutterView()?.let(::restartInputAfterFlutterClearsItsClient)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun restartInputAfterFlutterClearsItsClient(view: View) {
        view.post { inputMethodManager().restartInput(view) }
    }
}
