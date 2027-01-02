package com.otin.time_tracker

import android.app.AlarmManager
import android.content.Context
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.MessageClient
import com.otin.time_tracker.support.FakeMessageEvent
import com.otin.time_tracker.support.bookmarksPayload
import com.otin.time_tracker.support.envelopeBytes
import io.mockk.every
import io.mockk.mockk
import io.mockk.slot
import io.mockk.verify
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import java.io.File

/**
 * The service that answers when no Flutter engine is running. Everything here
 * is about what it *declines* to do — a message that arrives correctly and is
 * then thrown away fails silently in production.
 */
@RunWith(RobolectricTestRunner::class)
class WearListenerServiceTest {

    /**
     * Robolectric constructs services through the no-arg path, so the mock
     * client travels through a file-level holder instead of the constructor
     * call. Nothing is overridden — the real reply body runs.
     */
    class InjectedListenerService : WearListenerService({ injectedMessageClient })

    private lateinit var service: InjectedListenerService
    private lateinit var messageClient: MessageClient

    private val queueFile: File get() = File(service.filesDir, WearQueue.FILE_NAME)
    private val cacheFile: File get() = File(service.filesDir, CurrentStateCache.FILE_NAME)

    @Before
    fun setUp() {
        messageClient = mockk {
            every { sendMessage(any(), any(), any()) } returns Tasks.forResult(1)
        }
        injectedMessageClient = messageClient
        service = Robolectric.buildService(InjectedListenerService::class.java).create().get()
        queueFile.delete()
        cacheFile.delete()
        WearBridge.isEngineListening = false
    }

    @After
    fun tearDown() {
        // A @Volatile global: left set, it silently disables queueing in every
        // test that runs after this one.
        WearBridge.isEngineListening = false
    }

    private fun queuedTypes() = WearQueue.drain(queueFile).map { it["type"] }

    private fun assertNothingSent() = verify(exactly = 0) { messageClient.sendMessage(any(), any(), any()) }

    @Test
    fun `a message on another path is not ours and is ignored`() {
        service.onMessageReceived(FakeMessageEvent("/something/else", envelopeBytes("switch")))

        assertEquals(emptyList<String>(), queuedTypes())
    }

    @Test
    fun `nothing is queued while an engine is listening - its own listener already has it`() {
        WearBridge.isEngineListening = true

        service.onMessageReceived(FakeMessageEvent(WearBridge.PATH, envelopeBytes("switch")))

        assertEquals(emptyList<String>(), queuedTypes())
    }

    @Test
    fun `a switch arriving with no engine is parked for the next start`() {
        service.onMessageReceived(FakeMessageEvent(WearBridge.PATH, envelopeBytes("switch", """{"n":1}""")))

        assertEquals(listOf("switch"), queuedTypes())
    }

    @Test
    fun `a bookmarks push is parked too - only snapshot_request is special`() {
        service.onMessageReceived(FakeMessageEvent(WearBridge.PATH, envelopeBytes("bookmarks", bookmarksPayload())))

        assertEquals(listOf("bookmarks"), queuedTypes())
    }

    @Test
    fun `an unparseable envelope is dropped rather than parked`() {
        service.onMessageReceived(FakeMessageEvent(WearBridge.PATH, "not json".toByteArray()))

        assertEquals(emptyList<String>(), queuedTypes())
    }

    /**
     * The watch asks while the phone app is dead; answering from the cache is
     * what keeps it from sitting blank until the phone is next opened. The real
     * reply body runs here, so the wire shape is pinned, not just the intent.
     */
    @Test
    fun `a snapshot request is answered from the cache with no engine running`() {
        CurrentStateCache.write(service, cacheFile, bookmarksPayload(name = "Reading"))

        service.onMessageReceived(
            FakeMessageEvent(WearBridge.PATH, envelopeBytes("snapshot_request"), sourceNodeId = "watch-7"),
        )

        val bytes = slot<ByteArray>()
        verify { messageClient.sendMessage("watch-7", WearBridge.PATH, capture(bytes)) }
        val envelope = JSONObject(String(bytes.captured, Charsets.UTF_8))
        assertEquals("bookmarks", envelope.getString("type"))
        assertEquals(
            "Reading",
            envelope.getJSONObject("payload").getJSONObject("current")
                .getJSONObject("activity").getString("name"),
        )
    }

    @Test
    fun `answering a snapshot request queues nothing - it is replied to, not replayed`() {
        CurrentStateCache.write(service, cacheFile, bookmarksPayload())

        service.onMessageReceived(FakeMessageEvent(WearBridge.PATH, envelopeBytes("snapshot_request")))

        assertEquals(emptyList<String>(), queuedTypes())
    }

    @Test
    fun `with nothing cached a snapshot request goes unanswered - silence beats a made-up reply`() {
        service.onMessageReceived(FakeMessageEvent(WearBridge.PATH, envelopeBytes("snapshot_request")))

        assertNothingSent()
        assertEquals(emptyList<String>(), queuedTypes())
    }

    @Test
    fun `a snapshot request is never answered while an engine is running`() {
        CurrentStateCache.write(service, cacheFile, bookmarksPayload())
        WearBridge.isEngineListening = true

        service.onMessageReceived(FakeMessageEvent(WearBridge.PATH, envelopeBytes("snapshot_request")))

        assertNothingSent()
    }

    @Test
    fun `a Back from the watch arms its alarm while the app is closed`() {
        cacheInterruptionStartedAt(now - 60_000)

        bringBack("back", at = now, plannedEnd = now + 30 * MINUTE)

        val plan = armedPlan()!!
        assertEquals("back", plan.changeId)
        assertEquals(now + 30 * MINUTE, plan.endsAt)
        assertEquals("Report · planned time is up", plan.title)
        assertEquals("Planned until 10:05. Still tracking.", plan.body)
        assertEquals(listOf("switch"), queuedTypes())
    }

    @Test
    fun `a block named on the watch arms the alarm it took on`() {
        receive(
            "assign",
            """{"changeSyncId":"walk","activityId":"a2","version":2,"planLineId":"line","at":$now,
              "plannedEnd":${now + 20 * MINUTE},"alarmTitle":"Walk","alarmBody":"Planned"}""",
        )

        assertEquals("walk", armedPlan()?.changeId)
        assertEquals(now + 20 * MINUTE, armedPlan()?.endsAt)
        assertEquals(listOf("assign"), queuedTypes())
    }

    @Test
    fun `a block named on the watch without a planned end arms nothing`() {
        receive("assign", """{"changeSyncId":"walk","activityId":"a2","version":2}""")

        assertNull(armedPlan())
    }

    @Test
    fun `a Back from the watch arms its alarm while the app is in the background`() {
        cacheInterruptionStartedAt(now - 60_000)
        WearBridge.isEngineListening = true

        bringBack("back", at = now, plannedEnd = now + 30 * MINUTE)

        assertEquals("back", armedPlan()?.changeId)
        assertEquals(emptyList<String>(), queuedTypes())
    }

    @Test
    fun `an older Back does not replace a newer alarm`() {
        bringBack("newer", at = now, plannedEnd = now + 30 * MINUTE)

        bringBack("older", at = now - 60_000, plannedEnd = now + 20 * MINUTE)

        assertEquals("newer", armedPlan()?.changeId)
    }

    @Test
    fun `a Back older than the cached block arms nothing`() {
        cacheInterruptionStartedAt(now)

        bringBack("older", at = now - 60_000, plannedEnd = now + 20 * MINUTE)

        assertNull(armedPlan())
    }

    @Test
    fun `a Back older than a parked switch arms nothing`() {
        receive("switch", """{"changeSyncId":"walk","activityId":"a2","at":$now,"plannedEnd":null,"alarmTitle":null}""")

        bringBack("older", at = now - 60_000, plannedEnd = now + 20 * MINUTE)

        assertNull(armedPlan())
    }

    @Test
    fun `a Back whose time is already up arms nothing`() {
        bringBack("late", at = now - 30 * MINUTE, plannedEnd = now - MINUTE)

        assertNull(armedPlan())
    }

    @Test
    fun `merging the Back away brings the old alarm back`() {
        PlanAlarm(service).arm(plan("report", startedAt = now - 20 * MINUTE, endsAt = now + 10 * MINUTE))
        bringBack("back", at = now, plannedEnd = now + 30 * MINUTE)

        receive("merge", """{"changeSyncId":"back","version":2}""")

        assertEquals("report", armedPlan()?.changeId)
        assertEquals(now + 10 * MINUTE, armedPlan()?.endsAt)
    }

    @Test
    fun `merging a Back that replaced no alarm cancels its own`() {
        bringBack("back", at = now, plannedEnd = now + 30 * MINUTE)

        receive("merge", """{"changeSyncId":"back","version":2}""")

        assertNull(armedPlan())
    }

    @Test
    fun `merging another block leaves the alarm alone`() {
        bringBack("back", at = now, plannedEnd = now + 30 * MINUTE)

        receive("merge", """{"changeSyncId":"walk","version":2}""")

        assertEquals("back", armedPlan()?.changeId)
    }

    @Test
    fun `an older alarm armed again forgets the newer block it takes over from`() {
        PlanAlarm(service).arm(plan("report", startedAt = now - 20 * MINUTE, endsAt = now + 10 * MINUTE))
        PlanAlarm(service).arm(plan("merged", startedAt = now - 5 * MINUTE, endsAt = now + 30 * MINUTE))
        PlanAlarm(service).arm(plan("report", startedAt = now - 20 * MINUTE, endsAt = now + 10 * MINUTE))

        receive("merge", """{"changeSyncId":"report","version":2}""")

        assertNull(armedPlan())
    }

    @Test
    fun `a Back whose alarm cannot be set is parked all the same`() {
        service.getSharedPreferences(PlanAlarm.PREFERENCES, Context.MODE_PRIVATE)
            .edit().putString("plans", "torn").commit()

        bringBack("back", at = now, plannedEnd = now + 30 * MINUTE)

        assertEquals(listOf("switch"), queuedTypes())
    }

    private val now = System.currentTimeMillis()

    private fun receive(type: String, payload: String) =
        service.onMessageReceived(FakeMessageEvent(WearBridge.PATH, envelopeBytes(type, payload)))

    private fun bringBack(changeId: String, at: Long, plannedEnd: Long) = receive(
        "switch",
        """
        {
          "changeSyncId":"$changeId","activityId":"a1","at":$at,"resumes":"report","plannedEnd":$plannedEnd,
          "alarmTitle":"Report · planned time is up","alarmBody":"Planned until 10:05. Still tracking."
        }
        """,
    )

    private fun plan(changeId: String, startedAt: Long, endsAt: Long) =
        PlanAlarm.Plan(changeId, startedAt, endsAt, title = "Report", body = "Planned")

    private fun cacheInterruptionStartedAt(startedAt: Long) = CurrentStateCache.write(
        service,
        cacheFile,
        """{"current":{"changeId":"interruption","startedAt":$startedAt}}""",
    )

    private fun armedPlan(): PlanAlarm.Plan? =
        shadowOf(service.getSystemService(AlarmManager::class.java)).peekNextScheduledAlarm()
            ?.let { PlanAlarm.planIn(shadowOf(it.operation).savedIntent) }

    private companion object {
        const val MINUTE = 60_000L

        lateinit var injectedMessageClient: MessageClient
    }
}
