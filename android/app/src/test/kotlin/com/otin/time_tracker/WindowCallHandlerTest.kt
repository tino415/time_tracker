package com.otin.time_tracker

import android.app.Activity
import android.os.Looper
import android.view.View
import android.view.inputmethod.InputMethodManager
import com.otin.time_tracker.support.RecordingResult
import io.flutter.plugin.common.MethodCall
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

@RunWith(RobolectricTestRunner::class)
class WindowCallHandlerTest {

    private lateinit var view: View
    private lateinit var inputMethodManager: InputMethodManager
    private lateinit var handler: WindowCallHandler

    @Before
    fun setUp() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        view = View(activity).also(activity::setContentView)
        inputMethodManager = mockk(relaxed = true)
        handler = WindowCallHandler({ view }, { 12.5 }, { inputMethodManager })
    }

    @Test
    fun `restartInput restarts input once on the Flutter view`() {
        val result = call("restartInput").awaitAnswer()
        shadowOf(Looper.getMainLooper()).idle()

        assertNull(result.errorCode)
        assertFalse(result.notImplemented)
        verify(exactly = 1) { inputMethodManager.restartInput(view) }
    }

    @Test
    fun `restartInput runs after the work queued before it`() {
        var restarts = 0
        every { inputMethodManager.restartInput(any()) } answers { restarts += 1 }
        val restartsSeenByQueuedWork = mutableListOf<Int>()
        view.post { restartsSeenByQueuedWork += restarts }

        call("restartInput")
        assertEquals(0, restarts)
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(listOf(0), restartsSeenByQueuedWork)
        assertEquals(1, restarts)
    }

    @Test
    fun `viewTopInWindow answers the measured top`() {
        assertEquals(12.5, call("viewTopInWindow").successValue)
    }

    @Test
    fun `an unknown method is not implemented`() {
        assertTrue(call("maximize").notImplemented)
    }

    private fun call(method: String): RecordingResult =
        RecordingResult().also { handler.onMethodCall(MethodCall(method, null), it) }
}
