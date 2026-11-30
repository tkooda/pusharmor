package com.pusharmor.app.push

import androidx.test.core.app.ApplicationProvider
import androidx.work.WorkInfo
import androidx.work.WorkManager
import com.pusharmor.app.PaApp
import com.pusharmor.app.TestApp
import com.pusharmor.app.data.Settings
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** A dropped UnifiedPush registration: again at once when it lasted 10 s, else on the 10 s doubling schedule. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = TestApp::class)
class ReRegisterTest {
    private val app = ApplicationProvider.getApplicationContext<PaApp>()
    private val g get() = app.graph
    private val t0 = 1_795_000_000_000L

    private fun queued(): List<WorkInfo> = WorkManager.getInstance(app).getWorkInfosForUniqueWork("up-register").get().filter { it.state == WorkInfo.State.ENQUEUED }

    @Before fun setUp() { g.settings.set(Settings.K.PUSH_TYPE, "unifiedpush") }

    @After fun restore() {
        WorkManager.getInstance(app).cancelAllWork().result.get()
        listOf(Settings.K.PUSH_TYPE, Settings.K.BANNER).forEach { g.settings.set(it, null) }
        g.settings.set(Settings.K.UP_REG_START, null)
        g.settings.set(Settings.K.UP_DROPS, null)
    }

    @Test fun schedule() {
        assertNull(UnifiedPushSupport.reRegisterDelay(null, 4, t0)) // start not known: at once
        assertNull(UnifiedPushSupport.reRegisterDelay(t0, 4, t0 + 10_000)) // lasted 10 s: at once
        assertEquals(10_000L, UnifiedPushSupport.reRegisterDelay(t0, 0, t0 + 9_999))
        assertEquals(20_000L, UnifiedPushSupport.reRegisterDelay(t0, 1, t0))
        assertEquals(2_560_000L, UnifiedPushSupport.reRegisterDelay(t0, 8, t0))
        assertEquals(3_600_000L, UnifiedPushSupport.reRegisterDelay(t0, 9, t0))
        assertEquals(3_600_000L, UnifiedPushSupport.reRegisterDelay(t0, 60, t0))
    }

    /** A drop under 10 s after the start is not registered again at once; each one in a row doubles the wait. */
    @Test fun quickDropWaits() {
        g.settings.set(Settings.K.UP_REG_START, System.currentTimeMillis())
        org.robolectric.Robolectric.buildService(UpService::class.java).create().get().onUnregistered(UnifiedPushSupport.INSTANCE)
        assertEquals(1, g.settings.get(Settings.K.UP_DROPS))
        assertEquals(listOf(10_000L), queued().map { it.initialDelayMillis })
        UnifiedPushSupport.dropped(g, (g.settings.get(Settings.K.UP_REG_START) ?: 0) + 5_000)
        assertEquals(2, g.settings.get(Settings.K.UP_DROPS))
        assertEquals(listOf(20_000L), queued().map { it.initialDelayMillis })
    }

    /** A registration that lasted 10 s is registered again at once, and the schedule starts over. */
    @Test fun longRegistrationAgainAtOnce() {
        g.settings.set(Settings.K.UP_REG_START, t0)
        g.settings.set(Settings.K.UP_DROPS, 5)
        UnifiedPushSupport.dropped(g, t0 + 10_000)
        assertNull(g.settings.get(Settings.K.UP_DROPS))
        assertEquals(t0 + 10_000, g.settings.get(Settings.K.UP_REG_START))
        assertTrue(queued().isEmpty())
    }

    /** After a switch to Google nothing is registered again. */
    @Test fun notActiveDoesNothing() {
        g.settings.set(Settings.K.PUSH_TYPE, "fcm")
        g.settings.set(Settings.K.UP_REG_START, t0)
        UnifiedPushSupport.dropped(g, t0 + 1_000)
        assertNull(g.settings.get(Settings.K.UP_DROPS))
        assertTrue(queued().isEmpty())
    }
}
