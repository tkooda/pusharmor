package com.pusharmor.app.work

import androidx.test.core.app.ApplicationProvider
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.workDataOf
import com.pusharmor.app.PaApp
import com.pusharmor.app.TestApp
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** A failed background run whose server wait ends after the give-up mark stops at once and reports the give-up. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = TestApp::class)
class RetryGiveUpTest {
    private val app = ApplicationProvider.getApplicationContext<PaApp>()

    private fun queued(): List<WorkInfo> = WorkManager.getInstance(app).getWorkInfosForUniqueWork("push-patch").get().filter { it.state == WorkInfo.State.ENQUEUED }

    @After fun restore() { WorkManager.getInstance(app).cancelAllWork().result.get() }

    @Test fun holdPastTheMarkGivesUp() {
        val now = System.currentTimeMillis()
        var gaveUp = false
        Work.again<PushPatchWorker>(app, "push-patch", workDataOf("first" to now - 1000, "n" to 3), Work.PATCH_GIVE_UP_MS, now + Work.PATCH_GIVE_UP_MS) { gaveUp = true }
        assertTrue(gaveUp)
        assertTrue(queued().isEmpty())
    }

    @Test fun holdBeforeTheMarkIsQueued() {
        val now = System.currentTimeMillis()
        var gaveUp = false
        Work.again<PushPatchWorker>(app, "push-patch", workDataOf("first" to now - 1000, "n" to 3), Work.PATCH_GIVE_UP_MS, now + 60_000) { gaveUp = true }
        assertFalse(gaveUp)
        assertEquals(1, queued().size)
    }
}
