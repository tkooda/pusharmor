package com.pusharmor.app.work

import com.pusharmor.protocol.PairRole
import com.pusharmor.protocol.PairState
import com.pusharmor.protocol.engine.PairingRow
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A pair send that keeps failing on the network or the server gives up about an hour after the first failure. */
class PairSendRetryTest {
    private val now = 1_761_300_000_000L
    private val row = PairingRow(peerId = "C".repeat(40), role = PairRole.X, state = PairState.REPLIED, r = ByteArray(32), cN = ByteArray(32),
        startedAt = now, pendingMessage = "m")

    /** Start of run [k] after the first failure: the retry at once, then the WorkManager backoff 10 s, 20 s, 40 s, ... */
    private fun startMs(k: Int) = Work.BACKOFF_START_MS * ((1L shl k) - 1)

    @Test fun retriesBeforeTheHour() = assertFalse(PairSendWorker.exhausted(row, now, 8)) // run 8 starts about 42 min in

    @Test fun givesUpAfterTheHour() = assertTrue(PairSendWorker.exhausted(row, now, 9)) // run 9 starts about 85 min in

    @Test fun lastRunIsTheFirstToStartAnHourIn() {
        assertTrue(startMs(PairSendWorker.RETRY_TRIES - 1) < Work.GIVE_UP_MS)
        assertTrue(startMs(PairSendWorker.RETRY_TRIES) >= Work.GIVE_UP_MS)
    }

    @Test fun givesUpWithoutRow() = assertTrue(PairSendWorker.exhausted(null, now, 0))
}
