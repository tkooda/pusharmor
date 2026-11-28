package com.pusharmor.app.data

import org.junit.Assert.assertEquals
import org.junit.Test

/** scoped() gives the largest hold the block's own calls met, and nothing outside the block. */
class SettingsHintsTest {
    private var now = 1_000_000L
    private val store = HashMap<String, Long>()
    private val h = SettingsHints({ store[it] ?: 0L }, { k, v -> store[k] = v }, { now })

    @Test fun largestHintSetInTheBlock() {
        val (_, hold) = h.scoped { h.set("/v1/deny/a", now + 5_000); h.set("/v1/deny/b", now + 90_000); h.set("/v1/deny/c", now + 20_000) }
        assertEquals(now + 90_000, hold)
    }

    @Test fun aStoredHoldThatStopsACallCounts() {
        store["wait:/v1/peers"] = now + 600_000
        val (r, hold) = h.scoped { h.until("/v1/peers") }
        assertEquals(now + 600_000, r)
        assertEquals(now + 600_000, hold)
    }

    @Test fun anExpiredHoldIsNotMet() {
        store["wait:/v1/peers"] = now - 1
        assertEquals(0L, h.scoped { h.until("/v1/peers") }.second)
    }

    @Test fun nothingLeaksOutsideTheBlock() {
        h.set("/v1/a", now + 50_000) // before: not in the scope
        assertEquals(0L, h.scoped { }.second)
        h.scoped { h.set("/v1/b", now + 70_000) }
        h.set("/v1/c", now + 80_000) // after: not in the next scope
        assertEquals(now + 10_000, h.scoped { h.set("/v1/d", now + 10_000) }.second)
    }

    @Test fun otherThreadsAreNotCounted() {
        val (_, hold) = h.scoped { Thread { h.set("/v1/x", now + 99_000) }.also { it.start(); it.join() } }
        assertEquals(0L, hold)
    }

    @Test fun scopeEndsEvenWhenTheBlockThrows() {
        try { h.scoped { h.set("/v1/a", now + 5_000); error("x") } } catch (e: IllegalStateException) { }
        assertEquals(0L, h.scoped { }.second)
    }
}
