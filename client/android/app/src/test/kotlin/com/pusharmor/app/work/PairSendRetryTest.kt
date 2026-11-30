package com.pusharmor.app.work

import com.pusharmor.protocol.Countdown
import com.pusharmor.protocol.PairRole
import com.pusharmor.protocol.PairState
import com.pusharmor.protocol.engine.PairingEngine
import com.pusharmor.protocol.engine.PairingRow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A pair send that keeps failing on the network or the server gives up an hour after the first failure; the last run starts at the hour mark. */
class PairSendRetryTest {
    private val now = 1_761_300_000_000L
    private val row = PairingRow(peerId = "C".repeat(40), role = PairRole.X, state = PairState.REPLIED, r = ByteArray(32), cN = ByteArray(32),
        startedAt = now, pendingMessage = "m")
    private val day = 86_400_000L

    /** 10 s doubling, the last wait cut so the last run starts at the hour mark; its failure gives up. */
    @Test fun lastRunStartsAtTheHourMark() {
        var t = now
        var n = 0
        val runs = mutableListOf(t)
        while (true) {
            val w = PairSendWorker.retryWaitMs(row, now, n, t) ?: break
            t += w; n++; runs += t
        }
        assertEquals(listOf(0L, 10, 30, 70, 150, 310, 630, 1270, 2550, 3600), runs.map { (it - now) / 1000 })
    }

    @Test fun givesUpWithoutRowOrAfterTheCountdown() {
        assertNull(PairSendWorker.retryWaitMs(null, now, 0, now))
        assertNull(PairSendWorker.retryWaitMs(row, now + Countdown.PAIRING_TIMEOUT_DAYS * day, 0, now + Countdown.PAIRING_TIMEOUT_DAYS * day))
    }

    /** The last wait also ends at the end of the pairing countdown. */
    @Test fun lastWaitEndsAtTheCountdown() {
        val t = now + Countdown.PAIRING_TIMEOUT_DAYS * day - 5_000
        assertEquals(5_000L, PairSendWorker.retryWaitMs(row, t - 100_000, 6, t))
    }

    /** The end of an X reply's resends (an hour after the first) or of the countdown, whichever is first. */
    @Test fun sendEnd() {
        assertEquals(now + 1000 + PairingEngine.REPLY_RETRY_FOR_MS, PairSendWorker.sendEnd(row, now + 1000, now + 2000))
        assertEquals(now + Countdown.PAIRING_TIMEOUT_DAYS * day, PairSendWorker.sendEnd(row, 0, now))
        assertTrue(PairSendWorker.sendEnd(null, 0, now) == Long.MAX_VALUE)
    }
}
