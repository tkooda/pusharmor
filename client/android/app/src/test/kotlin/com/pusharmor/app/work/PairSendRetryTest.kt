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

    @Test fun retriesBeforeTheHour() = assertFalse(PairSendWorker.exhausted(row, now, 6)) // run 6 starts about 31 min in

    @Test fun givesUpAfterTheHour() = assertTrue(PairSendWorker.exhausted(row, now, 7)) // run 7 starts about 63 min in

    @Test fun givesUpWithoutRow() = assertTrue(PairSendWorker.exhausted(null, now, 0))
}
