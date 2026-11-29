package com.pusharmor.app.work

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** A background retry doubles from 30 s up to 1 hour, waits exactly a stored wait in its place, and stops a set time after the first failure. */
class BackgroundRetryTest {
    private val now = 1_761_300_000_000L

    @Test fun waitDoublesUpToAnHour() {
        assertEquals(listOf(30L, 60, 120, 240, 480, 960, 1920, 3600, 3600, 3600), (0..9).map { Work.backoffMs(it) / 1000 })
        assertEquals(3_600_000L, Work.backoffMs(500))
    }

    @Test fun storedWaitReplacesTheBackoff() {
        assertEquals(600_000L, Work.next(0, 0, now, now + 600_000, Work.GIVE_UP_MS)!!.delayMs)
        // a stored wait shorter than the 60 s step is still the wait
        assertEquals(5_000L, Work.next(now - 30_000, 1, now, now + 5_000, Work.GIVE_UP_MS)!!.delayMs)
        assertEquals(30_000L, Work.next(0, 0, now, now - 5_000, Work.GIVE_UP_MS)!!.delayMs)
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
}
