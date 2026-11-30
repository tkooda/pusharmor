package com.pusharmor.app.work

import androidx.work.WorkRequest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A background retry runs once at once, then doubles from 5 s up to 1 hour, waits exactly a stored wait in its place, and stops a set time after the first failure. */
class BackgroundRetryTest {
    private val now = 1_761_300_000_000L

    @Test fun waitDoublesUpToAnHour() {
        assertEquals(listOf(0L, 5, 10, 20, 40, 80, 160, 320, 640, 1280, 2560, 3600, 3600), (0..12).map { Work.backoffMs(it) / 1000 })
        assertEquals(3_600_000L, Work.backoffMs(500))
    }

    @Test fun storedWaitReplacesTheBackoff() {
        assertEquals(600_000L, Work.next(0, 0, now, now + 600_000, Work.GIVE_UP_MS)!!.delayMs)
        // a stored wait shorter than the 10 s step is still the wait
        assertEquals(2_000L, Work.next(now - 5_000, 2, now, now + 2_000, Work.GIVE_UP_MS)!!.delayMs)
        // a stored wait that is over: the first retry runs at once, the next one 5 s later
        assertEquals(0L, Work.next(0, 0, now, now - 5_000, Work.GIVE_UP_MS)!!.delayMs)
        assertEquals(5_000L, Work.next(now, 1, now, now - 5_000, Work.GIVE_UP_MS)!!.delayMs)
    }

    /** A queued delay has no floor (5 s); a Result.retry() backoff starts at the WorkManager minimum. */
    @Test fun backoffStartsAtTheWorkManagerMinimum() {
        assertEquals(5_000L, Work.backoffMs(1))
        assertEquals(WorkRequest.MIN_BACKOFF_MILLIS, Work.BACKOFF_START_MS)
    }

    @Test fun firstFailureTimeIsKeptAndRunsCount() {
        val a = Work.next(0, 0, now, 0, Work.GIVE_UP_MS)!!
        assertEquals(now, a.first); assertEquals(1, a.n)
        val b = Work.next(a.first, a.n, now + 30_000, 0, Work.GIVE_UP_MS)!!
        assertEquals(now, b.first); assertEquals(2, b.n)
    }

    @Test fun stopsAnHourAfterTheFirstFailure() {
        assertNotNull(Work.next(now, 7, now + 3_599_000, 0, Work.GIVE_UP_MS))
        assertNull(Work.next(now, 8, now + 3_600_000, 0, Work.GIVE_UP_MS))
    }

    @Test fun pushAddressUpdateStopsAfterADayAndLogoutAfterSevenDays() {
        assertNotNull(Work.next(now, 30, now + 23 * 3_600_000L, 0, Work.PATCH_GIVE_UP_MS))
        assertNull(Work.next(now, 31, now + 24 * 3_600_000L, 0, Work.PATCH_GIVE_UP_MS))
        assertNotNull(Work.next(now, 30, now + 6 * 86_400_000L, 0, Work.LOGOUT_GIVE_UP_MS))
        assertNull(Work.next(now, 31, now + 7 * 86_400_000L, 0, Work.LOGOUT_GIVE_UP_MS))
    }

    /** The last wait is cut so the last run starts at the mark; a failure there gives up. */
    @Test fun lastRunStartsAtTheMark() {
        for (limit in listOf(Work.GIVE_UP_MS, Work.PATCH_GIVE_UP_MS, Work.LOGOUT_GIVE_UP_MS)) {
            var t = now
            var x = Work.next(0, 0, t, 0, limit)
            val runs = mutableListOf(t)
            while (x != null) { t += x.delayMs; runs += t; x = Work.next(x.first, x.n, t, 0, limit) }
            assertEquals(now + limit, runs.last())
            assertTrue(runs.dropLast(1).all { it < now + limit })
        }
        assertEquals(600_000L, Work.next(now - 3_000_000, 12, now, 0, Work.GIVE_UP_MS)!!.delayMs)
    }

    /** A stored wait that ends after the mark stops at once; one that ends at the mark is waited. */
    @Test fun storedWaitPastTheMarkStops() {
        assertEquals(600_000L, Work.next(now - 3_000_000, 3, now, now + 600_000, Work.GIVE_UP_MS)!!.delayMs)
        assertNull(Work.next(now - 3_000_000, 3, now, now + 600_001, Work.GIVE_UP_MS))
        assertNull(Work.next(0, 0, now, now + Work.GIVE_UP_MS + 1, Work.GIVE_UP_MS))
    }
}
