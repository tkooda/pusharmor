package com.pusharmor.protocol.engine

import com.pusharmor.protocol.ContentType
import com.pusharmor.protocol.Countdown
import com.pusharmor.protocol.PairDecide
import com.pusharmor.protocol.PairRole
import com.pusharmor.protocol.PairState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors

/** Client state-machine tests (CI design section 3: per-platform tests). */
class EngineTest {
    private val t0 = 1_761_300_000_000L
    private val w = FakeWorker()
    private val n = w.add("N")
    private val x = w.add("X")

    init { n.fetch(); x.fetch() }

    /** Pair N -> X up to "shown" on both sides. */
    private fun pairShown(now: Long = t0) {
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, now))
        n.runPairSends(now)
        x.deliver(now)
        x.runPairSends(now)
        n.deliver(now)
        n.runPairSends(now)
        x.deliver(now)
        assertEquals(PairState.SHOWN, n.store.pairing(x.id)!!.state)
        assertEquals(PairState.SHOWN, x.store.pairing(n.id)!!.state)
    }

    private fun approveBoth(now: Long = t0) {
        assertEquals("stored", (n.approve.approve(x.id) as ApiResult.Ok).value.result)
        assertTrue(n.store.peer(x.id)!!.waiting)
        val r = x.approve.approve(n.id) as ApiResult.Ok
        assertEquals("sent", r.value.result)
        assertTrue(x.store.peer(n.id)!!.approveVerified) // the returned c verified
        n.deliver(now)
    }

    /** X's reply reached N but X saw a network failure: N's open still completes X's pairing. */
    @Test fun openIsAcceptedWhileTheReplyIsStillPrompted() {
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        n.runPairSends(t0)
        x.deliver(t0)
        x.relayThenNetworkFail = true
        assertEquals(PairingEngine.SendStep.RETRY, x.pairing.sendPending(n.id, t0))
        // the retries ran out: the reply row shows [Reply] again, still authorized
        x.store.putPairing(x.pairing.promptOnFailure(x.store.pairing(n.id)!!))
        assertTrue(x.store.pairing(n.id)!!.authorized)
        assertEquals(PairState.PROMPTED, x.store.pairing(n.id)!!.state)
        n.deliver(t0)
        n.runPairSends(t0)
        x.deliver(t0)
        val row = x.store.pairing(n.id)!!
        assertEquals(PairState.SHOWN, row.state)
        assertNotNull(row.fingerprint)
        assertNull(row.pendingMessage)
        assertNull(row.pendingKind)
    }

    @Test fun fullPairingThenSend() {
        pairShown()
        assertEquals(n.store.pairing(x.id)!!.fingerprint, x.store.pairing(n.id)!!.fingerprint)
        assertTrue(n.store.peer(x.id)!!.pairingId!!.contentEquals(x.store.peer(n.id)!!.pairingId!!))
        assertTrue(x.effects.log.any { it.startsWith("pair:COMPARE") })
        // the open replaced the commit notice: same pk id
        val pks = x.effects.log.filter { it.startsWith("pair:") }.map { it.split(":")[2] }.toSet()
        assertEquals(1, pks.size)
        approveBoth()
        assertTrue(n.store.peer(x.id)!!.approveVerified)
        assertNull(n.store.pairing(x.id)) // entry ended, r wiped
        assertNull(x.store.pairing(n.id))
        // a returned c raises no notice and no event on X
        assertFalse(x.effects.log.any { it.startsWith("approved") })
        n.fetch(); x.fetch()
        val out = n.send.send(listOf(x.id), ContentType.TEXT, "hello", t0)
        assertEquals(mapOf(x.id to "sent"), out.results)
        x.deliver(t0)
        assertTrue(x.effects.log.contains("show:hello"))
    }

    @Test fun lostApprovePushRecoveredByRefetchSameBytes() {
        pairShown()
        n.approve.approve(x.id)
        val stored = n.store.peer(x.id)!!.storedApprove
        val nAfterApprove = n.store.peer(x.id)!!.lastN
        x.approve.approve(n.id)
        n.deliver(t0, drop = true) // X's approve push lost
        assertTrue(n.store.peer(x.id)!!.waiting)
        assertEquals(PairDecide.Resend.OK_C_VERIFIED, n.approve.refetch(x.id))
        assertEquals(stored, n.store.peer(x.id)!!.storedApprove) // same bytes
        assertEquals(nAfterApprove, n.store.peer(x.id)!!.lastN) // same n
        assertTrue(n.store.peer(x.id)!!.approveVerified)
        // X gets N's relayed approve again: a seen-n duplicate, no state change
        x.deliver(t0)
        assertFalse(x.effects.log.contains("invalid"))
    }

    @Test fun refetchSilentOn429AndFreshAfterRename() {
        pairShown()
        n.approve.approve(x.id)
        n.rateLimitNext = 1
        assertEquals(PairDecide.Resend.RATE_LIMITED, n.approve.refetch(x.id))
        assertTrue(n.store.peer(x.id)!!.waiting)
        val before = n.store.peer(x.id)!!.storedApprove
        n.store.name = "Renamed"
        n.approve.refetch(x.id)
        assertNotEquals(before, n.store.peer(x.id)!!.storedApprove)
        assertEquals("Renamed", n.store.peer(x.id)!!.storedApproveName)
    }

    @Test fun clockSkewRebuildsWithNewCounterAndSecondStops() {
        pairShown(); approveBoth(); n.fetch()
        val last = n.store.peer(x.id)!!.lastN
        n.skewNext = 1
        val ok = n.send.send(listOf(x.id), ContentType.TEXT, "a", t0)
        assertEquals(1, ok.sent)
        assertEquals(last + 2, n.store.peer(x.id)!!.lastN) // discarded build, new n
        n.skewNext = 2
        val bad = n.send.send(listOf(x.id), ContentType.TEXT, "b", t0)
        assertTrue(bad.error!!.isClockSkew)
        x.deliver(t0)
        assertEquals(1, x.effects.log.count { it == "show:a" })
    }

    @Test fun counterReservedConcurrentlyIsDistinct() {
        pairShown()
        val pool = Executors.newFixedThreadPool(8)
        val got = java.util.Collections.synchronizedList(ArrayList<Long>())
        val latch = CountDownLatch(200)
        repeat(200) { pool.execute { got.add(n.store.reserveCounter(x.id)); latch.countDown() } }
        latch.await()
        pool.shutdown()
        assertEquals(200, got.toSet().size)
    }

    @Test fun putPeerWithStaleCopyDoesNotRollBackCounter() {
        pairShown()
        val stale = n.store.peer(x.id)!!
        val reserved = n.store.reserveCounter(x.id)
        n.store.putPeer(stale.copy(hidden = !stale.hidden))
        assertEquals(reserved, n.store.peer(x.id)!!.lastN)
        n.store.resetCounter(x.id)
        assertEquals(0L, n.store.peer(x.id)!!.lastN)
    }

    /** An authorized reply answered 200 with a word other than "sent" is retried by the worker, not dropped. */
    @Test fun replyWithOtherResultWordIsRetried() {
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        n.runPairSends(t0)
        x.deliver(t0)
        x.store.putPairing(x.pairing.promptOnFailure(x.store.pairing(n.id)!!)) // the [Reply] row
        x.pairResultNext = "failed"
        assertEquals(PairingEngine.SendStep.RESEND, x.pairing.sendPending(n.id, t0))
        val kept = x.store.pairing(n.id)!!
        assertEquals(PairState.PROMPTED, kept.state)
        assertTrue(kept.pendingMessage != null)
        assertEquals("failed", kept.lastResult)
        assertEquals(0L, x.pairing.resendDelayMs) // the first resend runs at once
        assertEquals(0L, kept.notBefore) // not a server wait: a [Reply] tap sends at once
        x.pairResultNext = "failed"
        assertEquals(PairingEngine.SendStep.RESEND, x.pairing.sendPending(n.id, t0 + 200))
        assertEquals(5_000L, x.pairing.resendDelayMs) // then 5 s, twice the last wait after that
        x.pairResultNext = "failed"
        assertEquals(PairingEngine.SendStep.RESEND, x.pairing.sendPending(n.id, t0 + 5_200))
        assertEquals(10_000L, x.pairing.resendDelayMs)
        x.pairResultNext = "failed"
        assertEquals(PairingEngine.SendStep.RESEND, x.pairing.sendPending(n.id, t0 + 15_200))
        assertEquals(20_000L, x.pairing.resendDelayMs)
        x.pairResultNext = "failed"
        assertEquals(PairingEngine.SendStep.RESEND, x.pairing.sendPending(n.id, t0 + 2_015_200))
        assertEquals(3_600_000L, x.pairing.resendDelayMs) // capped at an hour
        assertEquals(PairingEngine.SendStep.DONE, x.pairing.sendPending(n.id, t0 + 2_035_200))
        val done = x.store.pairing(n.id)!!
        assertEquals(PairState.REPLIED, done.state)
        assertEquals(null, done.pendingMessage)
        assertEquals("sent", done.lastResult)
    }

    /** Automatic resends of a not-sent reply stop an hour after the first failure; app open or a tap sends it again. */
    @Test fun replyResendStopsAfterAnHour() {
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        n.runPairSends(t0)
        x.deliver(t0)
        x.store.putPairing(x.pairing.promptOnFailure(x.store.pairing(n.id)!!)) // the [Reply] row
        x.pairResultNext = "failed"
        assertEquals(PairingEngine.SendStep.RESEND, x.pairing.sendPending(n.id, t0))
        val since = x.pairing.resendSince
        assertTrue(since > 0)
        x.pairResultNext = "failed"
        assertEquals(PairingEngine.SendStep.RESEND, x.pairing.sendPending(n.id, t0 + 30 * 60_000, since))
        assertEquals(since, x.pairing.resendSince)
        x.pairResultNext = "failed"
        assertEquals(PairingEngine.SendStep.DONE, x.pairing.sendPending(n.id, since + PairingEngine.REPLY_RETRY_FOR_MS, since))
        val kept = x.store.pairing(n.id)!!
        assertTrue(kept.pendingMessage != null)
        assertEquals("failed", kept.lastResult)
        x.rateLimitNext = 1 // a server wait after the hour does not re-arm either
        assertEquals(PairingEngine.SendStep.DONE, x.pairing.sendPending(n.id, since + PairingEngine.REPLY_RETRY_FOR_MS + 1, since))
        assertTrue(x.store.pairing(n.id)!!.pendingMessage != null)
        val open = x.store.pairing(n.id)!!.notBefore // app open / tap: a new chain (since 0)
        assertEquals(PairingEngine.SendStep.DONE, x.pairing.sendPending(n.id, open))
        val done = x.store.pairing(n.id)!!
        assertEquals(PairState.REPLIED, done.state)
        assertEquals(null, done.pendingMessage)
        assertEquals("sent", done.lastResult)
    }

    /** A server wait on a reply inside the hour still re-arms the send. */
    @Test fun replyRateLimitInsideHourWaits() {
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        n.runPairSends(t0)
        x.deliver(t0)
        x.store.putPairing(x.pairing.promptOnFailure(x.store.pairing(n.id)!!))
        x.rateLimitNext = 1
        assertEquals(PairingEngine.SendStep.WAIT_UNTIL, x.pairing.sendPending(n.id, t0))
        assertEquals(t0, x.pairing.resendSince)
    }

    @Test fun pairSendClockSkewIsRetriedNotPermanent() {
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        n.skewNext = 1
        assertEquals(PairingEngine.SendStep.RETRY, n.pairing.sendPending(x.id, t0))
        assertTrue(n.pairing.lastError!!.isClockSkew) // kept for the worker to show when it gives up
        assertEquals(PairingEngine.SendStep.DONE, n.pairing.sendPending(x.id, t0))
        assertEquals("sent", n.store.pairing(x.id)!!.lastResult)
        assertEquals(null, n.pairing.lastError)
    }

    @Test fun allowReconcile() {
        pairShown()
        n.approve.approve(x.id) // allow has X (pinned)
        n.store.addAllow("orphan-not-pinned")
        n.reconcile.run()
        assertEquals(listOf("withdraw:orphan-not-pinned"), n.calls.filter { it.startsWith("withdraw") })
        assertTrue(x.id in n.store.allowSet()) // pinned never withdrawn
        // Cancel pairing: local only, then the reconcile withdraws X
        n.calls.clear()
        n.pairing.cancelPairing(x.id)
        assertTrue(n.calls.isEmpty())
        assertTrue(n.effects.log.contains("reconcile"))
        n.reconcile.run()
        assertEquals(listOf("withdraw:${x.id}"), n.calls)
        assertFalse(x.id in n.allow)
    }

    @Test fun messagesMissingWithdrawsThenRetriesAndLogoutWorksWhileLoggedOutWithdraw() {
        pairShown()
        n.approve.approve(x.id)
        n.pairing.cancelPairing(x.id) // approve lost reply case: allow holds X, no pin
        n.store.replaceAllowSet(emptyList()) // stale local set: the Worker still has X
        val logout = LogoutFlow(n.store, n.me, n.api, n.reconcile)
        val r = logout.logout()
        assertTrue(r is ApiResult.Ok)
        assertEquals(listOf("logout", "withdraw:${x.id}", "logout"), n.calls.filter { it == "logout" || it.startsWith("withdraw") })
        assertTrue(n.loggedOut)
        // a withdraw passes the logout gate
        n.allow.add("y"); n.store.addAllow("y")
        n.reconcile.run()
        assertFalse("y" in n.allow)
    }

    /** a pending logout stays pending on no reply, 429, 5xx, and clock skew; it settles on any other answer. */
    @Test fun pendingLogoutRetriesUntilTheRelayServerAnswers() {
        val logout = LogoutFlow(n.store, n.me, n.api, n.reconcile)
        n.offline = true
        assertFalse(logout.sendPending())
        assertFalse(n.loggedOut)
        n.offline = false
        n.rateLimitNext = 1
        assertFalse(logout.sendPending())
        n.skewNext = 2
        assertFalse(logout.sendPending())
        assertFalse(n.loggedOut)
        assertFalse(LogoutFlow.settled(ApiResult.Http(503, "busy")))
        assertTrue(logout.sendPending())
        assertTrue(n.loggedOut)
        assertTrue(logout.sendPending()) // already logged out on the relay server (401 "logged out"): settled
        assertTrue(LogoutFlow.settled(ApiResult.Http(401, "unknown peer")))
    }

    @Test fun capElevenThPromptedAndSurvivesRestart() {
        val senders = (1..9).map { w.add("S$it") }
        x.fetch()
        for (s in senders) { s.fetch(); s.pairing.tapPair(x.id, t0); s.runPairSends(t0) }
        x.deliver(t0)
        val rows = x.store.pairings()
        assertEquals(9, rows.size) // one open entry per sender
        assertEquals(9, x.store.capTimestamps().size)
        // close entries, then more commits: the cap counts across ids and survives a new engine
        for (r in rows) x.pairing.cancelPairing(r.peerId)
        val x2 = PairingEngine(x.store, x.me, x.api, x.effects) { ByteArray(it) { 7 } }
        val more = (1..2).map { w.add("T$it") }
        x.fetch()
        for (s in more) { s.fetch(); s.pairing.tapPair(x.id, t0 + 1000); s.runPairSends(t0 + 1000) }
        for (m in x.inbox.toList()) x2.onPush(m, t0 + 1000) { true }
        x.inbox.clear()
        val states = more.map { x.store.pairing(it.id)!! }
        assertEquals(PairState.REPLIED, states[0].state) // 10th automatic reply
        assertEquals(PairState.PROMPTED, states[1].state) // 11th: prompted, needs [Reply]
        assertFalse(states[1].authorized)
        assertTrue(x2.tapReply(more[1].id, t0))
        assertTrue(x.store.pairing(more[1].id)!!.authorized)
        assertEquals(10, x.store.capTimestamps().size) // tapped reply not counted
    }

    @Test fun twoConcurrentCommitsAtCapMinusOneGiveOneAutomaticReply() {
        repeat(9) { x.store.addCapTimestamp(t0 / 1000 - 10) }
        val a = w.add("A"); val b = w.add("B")
        x.fetch(); a.fetch(); b.fetch()
        a.pairing.tapPair(x.id, t0); a.runPairSends(t0)
        b.pairing.tapPair(x.id, t0); b.runPairSends(t0)
        val msgs = x.inbox.toList(); x.inbox.clear()
        val pool = Executors.newFixedThreadPool(2)
        val latch = CountDownLatch(2)
        for (m in msgs) pool.execute { x.pairing.onPush(m, t0) { true }; latch.countDown() }
        latch.await(); pool.shutdown()
        val states = listOf(a, b).map { x.store.pairing(it.id)!!.state }.sorted()
        assertEquals(listOf(PairState.PROMPTED, PairState.REPLIED), states)
        assertEquals(10, x.store.capTimestamps().size)
    }

    @Test fun duplicateCommitResendsSameReplyOnlyWhenAuthorized() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0)
        val commit = x.inbox.first()
        x.deliver(t0)
        val rX = x.store.pairing(n.id)!!.r.copyOf()
        x.runPairSends(t0)
        x.inbox.add(commit); x.deliver(t0)
        assertTrue(x.store.pairing(n.id)!!.r.contentEquals(rX))
        assertNotNull(x.store.pairing(n.id)!!.pendingMessage) // re-send queued
        assertEquals(1, x.store.capTimestamps().size) // not counted again
    }

    @Test fun differentCommitEndsOldEntryThenIsDecided() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0); x.deliver(t0)
        n.pairing.cancelPairing(x.id)
        n.pairing.tapPair(x.id, t0 + 1); n.runPairSends(t0 + 1)
        x.deliver(t0 + 1)
        val e = x.store.pairing(n.id)!!
        assertEquals(PairRole.X, e.role)
        assertTrue(e.cN!!.contentEquals(n.store.pairing(x.id)!!.cN))
        assertNull(x.store.peer(n.id)!!.note)
        assertFalse(x.effects.log.contains("couldNotRead"))
    }

    @Test fun crossingLowerIdStaysN() {
        n.pairing.tapPair(x.id, t0); x.pairing.tapPair(n.id, t0)
        n.runPairSends(t0); x.runPairSends(t0)
        n.deliver(t0); x.deliver(t0)
        val lowerIsN = com.pusharmor.crypto.Ids.compareUnsigned(n.me.idRaw, x.me.idRaw) < 0
        val (low, high) = if (lowerIsN) n to x else x to n
        assertEquals(PairRole.N, low.store.pairing(high.id)!!.role)
        assertEquals(PairRole.X, high.store.pairing(low.id)!!.role)
        assertTrue(low.effects.log.any { it.startsWith("pair:IN_PROGRESS") })
        // finish: both shown, one pairing
        high.runPairSends(t0); low.deliver(t0); low.runPairSends(t0); high.deliver(t0)
        assertEquals(PairState.SHOWN, low.store.pairing(high.id)!!.state)
        assertEquals(PairState.SHOWN, high.store.pairing(low.id)!!.state)
        assertEquals(low.store.pairing(high.id)!!.fingerprint, high.store.pairing(low.id)!!.fingerprint)
    }

    /** N committed with no answer: plain waiting before 2 minutes, the no-reply error at 2 minutes; Try again skips the 60 s wait. */
    @Test fun noReplyOnTheCommitSideAndTryAgain() {
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        n.runPairSends(t0)
        x.deliver(t0, drop = true)
        val mark = t0 + PairingEngine.NO_REPLY_MS
        assertFalse(PairingEngine.noReply(n.store.pairing(x.id)!!, mark - 1000))
        // an automatic resend (app open, Refresh) does not move the window
        val auto = t0 + 100_000
        n.pairing.resendWaiting(auto); n.runPairSends(auto); x.deliver(auto, drop = true)
        assertEquals(2, commits(n))
        val row = n.store.pairing(x.id)!!
        assertEquals(auto, row.lastSendAt)
        assertNull(row.waitFrom)
        assertTrue(PairingEngine.noReply(row, mark))
        // inside the 60 s Send again wait: Send again refuses, Try again sends the same commit now
        assertFalse(n.pairing.sendAgain(x.id, mark))
        assertTrue(n.pairing.tryAgain(x.id, mark))
        n.runPairSends(mark)
        assertEquals(3, commits(n))
        val after = n.store.pairing(x.id)!!
        assertTrue(after.cN!!.contentEquals(row.cN))
        assertEquals(mark, after.waitFrom)
        assertFalse(PairingEngine.noReply(after, mark))
        assertTrue(PairingEngine.noReply(after, mark + PairingEngine.NO_REPLY_MS))
        // the commit gets through: shown waits on a person, never the no-reply error
        x.deliver(mark); x.runPairSends(mark); n.deliver(mark)
        assertEquals(PairState.SHOWN, n.store.pairing(x.id)!!.state)
        assertFalse(PairingEngine.noReply(n.store.pairing(x.id)!!, mark + 10 * PairingEngine.NO_REPLY_MS))
    }

    /** X replied (automatic reply) with no open: the window starts at the reply; Try again sends the same reply. */
    @Test fun noReplyOnTheReplySideAndTryAgain() {
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        n.runPairSends(t0)
        x.deliver(t0)
        x.runPairSends(t0)
        n.deliver(t0, drop = true)
        val r = x.store.pairing(n.id)!!
        assertEquals(PairState.REPLIED, r.state)
        assertEquals(t0, r.waitFrom)
        val mark = t0 + PairingEngine.NO_REPLY_MS
        assertFalse(PairingEngine.noReply(r, mark - 1000))
        // automatic resends on X (Refresh) and the reply to N's resent commit leave the window alone
        val auto = t0 + 100_000
        x.pairing.resendWaiting(auto); x.runPairSends(auto)
        n.pairing.resendWaiting(auto); n.runPairSends(auto); x.deliver(auto); x.runPairSends(auto); n.deliver(auto, drop = true)
        assertEquals(t0, x.store.pairing(n.id)!!.waitFrom)
        assertTrue(PairingEngine.noReply(x.store.pairing(n.id)!!, mark))
        val replies = x.calls.count { it == "pair:reply" }
        assertTrue(x.pairing.tryAgain(n.id, mark))
        x.runPairSends(mark)
        assertEquals(replies + 1, x.calls.count { it == "pair:reply" })
        val after = x.store.pairing(n.id)!!
        assertEquals(mark, after.waitFrom)
        assertFalse(PairingEngine.noReply(after, mark))
        n.deliver(mark); n.runPairSends(mark); x.deliver(mark)
        assertEquals(PairState.SHOWN, x.store.pairing(n.id)!!.state)
    }

    // Crossing commits: any timing of Pair taps on both sides ends at compare codes on both.
    private val lowIsN get() = com.pusharmor.crypto.Ids.compareUnsigned(n.me.idRaw, x.me.idRaw) < 0
    private val low get() = if (lowIsN) n else x
    private val high get() = if (lowIsN) x else n

    private fun pump(now: Long) = repeat(4) { n.runPairSends(now); x.runPairSends(now); n.deliver(now); x.deliver(now) }

    private fun commits(d: FakeWorker.Device) = d.calls.count { it == "pair:commit" }

    private fun assertCompare() {
        val a = n.store.pairing(x.id)!!
        val b = x.store.pairing(n.id)!!
        assertEquals(PairState.SHOWN, a.state)
        assertEquals(PairState.SHOWN, b.state)
        assertNotEquals(a.role, b.role)
        assertNotNull(a.fingerprint)
        assertEquals(a.fingerprint, b.fingerprint)
        for (d in listOf(n, x)) {
            assertFalse(d.effects.log.contains("couldNotRead"))
            assertNull(d.store.peer(if (d === n) x.id else n.id)!!.note)
        }
    }

    @Test fun crossingSimultaneousTapsBothDelivered() {
        low.pairing.tapPair(high.id, t0); high.pairing.tapPair(low.id, t0)
        n.runPairSends(t0); x.runPairSends(t0)
        n.deliver(t0); x.deliver(t0)
        assertTrue(low.effects.log.any { it.startsWith("pair:IN_PROGRESS") })
        pump(t0)
        assertCompare()
        // the lower side's re-send reached the higher side as a duplicate; its second reply was dropped quietly
        assertEquals(2, commits(low))
        assertEquals(2, high.calls.count { it == "pair:reply" })
    }

    @Test fun crossingLowerTapsThenHigherTapsBeforeTheCommitIsRead() {
        low.pairing.tapPair(high.id, t0); low.runPairSends(t0)
        high.pairing.tapPair(low.id, t0 + 1000); high.runPairSends(t0 + 1000)
        low.deliver(t0 + 1000); high.deliver(t0 + 1000)
        pump(t0 + 1000)
        assertCompare()
    }

    @Test fun crossingHigherTapsThenLowerTaps() {
        high.pairing.tapPair(low.id, t0); high.runPairSends(t0)
        low.pairing.tapPair(high.id, t0 + 1000); low.runPairSends(t0 + 1000)
        high.deliver(t0 + 1000); low.deliver(t0 + 1000)
        pump(t0 + 1000)
        assertCompare()
    }

    @Test fun crossingStaleRequestOnTheLowerSide() {
        low.pairing.tapPair(high.id, t0); low.runPairSends(t0)
        high.deliver(t0, drop = true) // the higher side never got it
        val t1 = t0 + 5 * 3600_000L
        high.pairing.tapPair(low.id, t1); high.runPairSends(t1)
        low.deliver(t1) // crossing: the lower side sends its old commit again
        assertEquals(PairState.COMMITTED, low.store.pairing(high.id)!!.state)
        pump(t1)
        assertCompare()
        assertEquals(PairRole.N, low.store.pairing(high.id)!!.role)
    }

    @Test fun crossingStaleRequestOnTheHigherSide() {
        high.pairing.tapPair(low.id, t0); high.runPairSends(t0)
        low.deliver(t0, drop = true)
        val t1 = t0 + 5 * 3600_000L
        low.pairing.tapPair(high.id, t1); low.runPairSends(t1)
        pump(t1)
        assertCompare()
        assertEquals(PairRole.N, low.store.pairing(high.id)!!.role)
    }

    @Test fun crossingWithSendAgainOnBothSides() {
        low.pairing.tapPair(high.id, t0); high.pairing.tapPair(low.id, t0)
        n.runPairSends(t0); x.runPairSends(t0)
        n.deliver(t0, drop = true); x.deliver(t0, drop = true)
        val t1 = t0 + PairingEngine.SEND_AGAIN_MS
        assertTrue(low.pairing.sendAgain(high.id, t1))
        assertTrue(high.pairing.sendAgain(low.id, t1))
        pump(t1)
        assertCompare()
    }

    @Test fun crossingLostFirstCommitIsRecoveredByTheResend() {
        low.pairing.tapPair(high.id, t0); high.pairing.tapPair(low.id, t0)
        low.runPairSends(t0); high.deliver(t0, drop = true) // the lower side's first commit is lost
        high.runPairSends(t0); low.deliver(t0)
        pump(t0)
        assertCompare()
    }

    @Test fun crossingLostResendIsRecoveredBySendAgain() {
        low.pairing.tapPair(high.id, t0); high.pairing.tapPair(low.id, t0)
        low.runPairSends(t0); high.deliver(t0, drop = true)
        high.runPairSends(t0); low.deliver(t0)
        low.runPairSends(t0); high.deliver(t0, drop = true) // the re-send is lost too
        assertEquals(PairState.COMMITTED, low.store.pairing(high.id)!!.state)
        val t1 = t0 + PairingEngine.SEND_AGAIN_MS
        assertTrue(low.pairing.sendAgain(high.id, t1))
        pump(t1)
        assertCompare()
    }

    @Test fun crossingResendIsOneSameCommitWithoutTheSendAgainWait() {
        low.pairing.tapPair(high.id, t0); low.runPairSends(t0); high.deliver(t0, drop = true)
        val cN = low.store.pairing(high.id)!!.cN!!
        val t1 = t0 + 1000
        assertFalse(low.pairing.sendAgain(high.id, t1)) // inside the 60 s Send again wait
        high.pairing.tapPair(low.id, t1); high.runPairSends(t1)
        low.deliver(t1)
        assertEquals(1, commits(low))
        low.runPairSends(t1)
        assertEquals(2, commits(low))
        low.runPairSends(t1)
        assertEquals(2, commits(low)) // exactly one re-send
        val row = low.store.pairing(high.id)!!
        assertTrue(row.cN!!.contentEquals(cN))
        assertEquals(t1, row.lastSendAt)
        assertEquals("sent", row.lastResult)
        high.deliver(t1)
        assertTrue(high.store.pairing(low.id)!!.cN!!.contentEquals(cN)) // the higher side replies to the same c_N
    }

    @Test fun crossingResendHonorsNotBefore() {
        low.pairing.tapPair(high.id, t0); low.runPairSends(t0); high.deliver(t0, drop = true)
        val nb = t0 + 30_000
        low.store.putPairing(low.store.pairing(high.id)!!.copy(notBefore = nb))
        high.pairing.tapPair(low.id, t0 + 1000); high.runPairSends(t0 + 1000)
        low.deliver(t0 + 1000)
        assertEquals(PairingEngine.SendStep.WAIT_UNTIL, low.pairing.sendPending(high.id, t0 + 1000))
        assertEquals(1, commits(low))
        assertEquals(PairingEngine.SendStep.DONE, low.pairing.sendPending(high.id, nb))
        assertEquals(2, commits(low))
        pump(nb)
        assertCompare()
    }

    // Devices refresh: each waiting entry sends its current message again (60 s gap, notBefore).
    @Test fun refreshResendsALostCommitAfterTheGap() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0); x.deliver(t0, drop = true)
        n.pairing.resendWaiting(t0 + 1000)
        n.runPairSends(t0 + 1000)
        assertEquals(1, commits(n)) // inside 60 s of the last send
        val t1 = t0 + PairingEngine.SEND_AGAIN_MS
        n.pairing.resendWaiting(t1)
        n.runPairSends(t1)
        assertEquals(2, commits(n))
        pump(t1)
        assertCompare()
    }

    @Test fun refreshResendsALostReply() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0); x.deliver(t0)
        x.runPairSends(t0); n.deliver(t0, drop = true)
        val t1 = t0 + PairingEngine.SEND_AGAIN_MS
        n.pairing.resendWaiting(t1) // N is still committed: its commit again, which X answers by 3a
        x.pairing.resendWaiting(t1)
        pump(t1)
        assertCompare()
    }

    @Test fun refreshResendsALostOpenUntilApproveVerifies() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0); x.deliver(t0)
        x.runPairSends(t0); n.deliver(t0)
        n.runPairSends(t0); x.deliver(t0, drop = true)
        assertEquals(PairState.REPLIED, x.store.pairing(n.id)!!.state)
        val t1 = t0 + PairingEngine.SEND_AGAIN_MS
        n.pairing.resendWaiting(t1)
        pump(t1)
        assertCompare()
        assertEquals(2, n.calls.count { it == "pair:open" })
        n.store.putPeer(n.store.peer(x.id)!!.copy(approveVerified = true))
        n.pairing.resendWaiting(t1 + PairingEngine.SEND_AGAIN_MS)
        n.runPairSends(t1 + PairingEngine.SEND_AGAIN_MS)
        assertEquals(2, n.calls.count { it == "pair:open" })
    }

    @Test fun refreshResendHonorsNotBefore() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0); x.deliver(t0, drop = true)
        val t1 = t0 + PairingEngine.SEND_AGAIN_MS
        n.store.putPairing(n.store.pairing(x.id)!!.copy(notBefore = t1 + 30_000))
        n.pairing.resendWaiting(t1)
        assertEquals(PairingEngine.SendStep.WAIT_UNTIL, n.pairing.sendPending(x.id, t1))
        assertEquals(1, commits(n))
        assertEquals(PairingEngine.SendStep.DONE, n.pairing.sendPending(x.id, t1 + 30_000))
        assertEquals(2, commits(n))
    }

    @Test fun persistedStateValidAtDay13AndTimeoutAtDay14() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0)
        val day = 24 * 3600_000L
        val restarted = PairingEngine(n.store, n.me, n.api, n.effects) { ByteArray(it) }
        assertNull(restarted.checkTimeout(x.id, t0 + 13 * day) { error("no") })
        assertEquals("1 days", Countdown.format(n.store.pairing(x.id)!!.startedAt, t0 + 13 * day))
        assertEquals(PairDecide.Timeout.DROP_PIN, restarted.checkTimeout(x.id, t0 + 14 * day) { error("no") })
        assertNull(n.store.pairing(x.id))
        assertEquals(PairingEngine.TIMED_OUT, n.store.peer(x.id)!!.note)
        assertTrue(n.effects.log.contains("reconcile"))
    }

    @Test fun pairingStartedAheadOfTheClockStillTimesOutAfter14Days() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0)
        val day = 24 * 3600_000L
        n.store.putPairing(n.store.pairing(x.id)!!.copy(startedAt = t0 + 365 * day))
        assertNull(n.pairing.checkTimeout(x.id, t0) { error("no") })
        assertEquals(t0, n.store.pairing(x.id)!!.startedAt)
        assertEquals(PairDecide.Timeout.DROP_PIN, n.pairing.checkTimeout(x.id, t0 + 14 * day) { error("no") })
        assertNull(n.store.pairing(x.id))
    }

    /** A store whose first pairing read runs [hook] right after it, like a pair message on another thread. */
    private class HookStore(val inner: LocalStore, var hook: (() -> Unit)?) : LocalStore by inner {
        override fun pairing(peerId: String): PairingRow? = inner.pairing(peerId).also { hook?.let { h -> hook = null; h() } }
    }

    @Test fun clampOfAStartAheadKeepsAPairingDeletedMeanwhileDeleted() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0)
        val day = 24 * 3600_000L
        n.store.putPairing(n.store.pairing(x.id)!!.copy(startedAt = t0 + 365 * day))
        val store = HookStore(n.store) { n.store.deletePairing(x.id) }
        val engine = PairingEngine(store, n.me, n.api, n.effects) { ByteArray(it) }
        assertNull(engine.checkTimeout(x.id, t0) { error("no") })
        assertNull(n.store.pairing(x.id))
    }

    @Test fun clampOfAStartAheadKeepsAPairingMovedOnMeanwhile() {
        n.pairing.tapPair(x.id, t0); n.runPairSends(t0)
        val day = 24 * 3600_000L
        val ahead = n.store.pairing(x.id)!!.copy(startedAt = t0 + 365 * day)
        n.store.putPairing(ahead)
        val store = HookStore(n.store) { n.store.putPairing(ahead.copy(state = PairState.SHOWN, startedAt = t0 - day)) }
        val engine = PairingEngine(store, n.me, n.api, n.effects) { ByteArray(it) }
        assertNull(engine.checkTimeout(x.id, t0) { error("no") })
        assertEquals(PairState.SHOWN, n.store.pairing(x.id)!!.state)
        assertEquals(t0 - day, n.store.pairing(x.id)!!.startedAt)
    }

    @Test fun timeoutCheckLeavesAPairingStartedAgainDuringTheResend() {
        pairShown()
        n.approve.approve(x.id)
        x.approve.approve(n.id)
        n.deliver(t0, drop = true)
        val day = 24 * 3600_000L
        val now = t0 + 15 * day
        val fresh = n.store.pairing(x.id)!!.copy(r = ByteArray(32) { 7 }, startedAt = now)
        val t = n.pairing.checkTimeout(x.id, now) { n.store.putPairing(fresh); PairDecide.Resend.OK_C_VERIFIED }
        assertEquals(PairDecide.Timeout.COMPLETE, t)
        assertEquals(now, n.store.pairing(x.id)!!.startedAt)
    }

    @Test fun timeoutWhileLoggedOutKeepsWaitingThenRefetchCompletes() {
        pairShown()
        n.approve.approve(x.id)
        x.approve.approve(n.id)
        n.deliver(t0, drop = true)
        n.loggedOut = true
        val day = 24 * 3600_000L
        assertEquals(PairDecide.Timeout.KEEP_WAITING, n.pairing.checkTimeout(x.id, t0 + 31 * day, n.approve::refetch))
        assertTrue(n.store.peer(x.id)!!.pinned)
        n.loggedOut = false
        assertEquals(PairDecide.Timeout.COMPLETE, n.pairing.checkTimeout(x.id, t0 + 31 * day, n.approve::refetch))
        assertTrue(n.store.peer(x.id)!!.approveVerified)
        assertNull(n.store.pairing(x.id))
    }

    @Test fun twoPairingsOpenAtOnceHaveOwnFingerprintAndCountdown() {
        val o = w.add("O"); n.fetch(); o.fetch(); x.fetch()
        n.pairing.tapPair(x.id, t0); n.pairing.tapPair(o.id, t0 + 3600_000)
        n.runPairSends(t0 + 3600_000); x.deliver(t0); o.deliver(t0)
        x.runPairSends(t0); o.runPairSends(t0); n.deliver(t0)
        val a = n.store.pairing(x.id)!!; val b = n.store.pairing(o.id)!!
        assertNotEquals(a.fingerprint, b.fingerprint)
        assertNotEquals(Countdown.format(a.startedAt, t0 + 3600_000), Countdown.format(b.startedAt, t0 + 3600_000))
    }

    @Test fun afterCancelNextPairingIsFresh() {
        pairShown(); approveBoth()
        val oldPid = n.store.peer(x.id)!!.pairingId!!
        n.pairing.cancelPairing(x.id)
        x.pairing.cancelPairing(n.id)
        n.fetch(); x.fetch()
        pairShown(t0 + 1000)
        assertFalse(oldPid.contentEquals(n.store.peer(x.id)!!.pairingId!!))
        assertEquals(0L, n.store.peer(x.id)!!.lastN)
        assertEquals(0L, n.store.window(x.id)!!.h)
    }

    @Test fun commitFromPinnedHalfStateGivesPairAgainNotice() {
        pairShown()
        n.approve.approve(x.id) // N waiting; X never approves
        x.pairing.cancelPairing(n.id); x.fetch()
        x.pairing.tapPair(n.id, t0); x.runPairSends(t0)
        n.deliver(t0)
        assertTrue(n.effects.log.any { it.startsWith("pair:PAIR_AGAIN") })
        assertEquals(PairRole.N, n.store.pairing(x.id)!!.role) // unchanged
    }

    @Test fun pairAgainMarkerOnlyFromHalfStateCommitAndClearedByCancelOrPair() {
        pairShown()
        n.approve.approve(x.id)
        assertTrue(n.store.peer(x.id)!!.waiting)
        assertFalse(n.store.peer(x.id)!!.offersPairAgain) // plain waiting row keeps Cancel pairing
        assertNotEquals(PairStart.STARTED, n.pairing.pairAgain(x.id, t0) {})
        x.pairing.cancelPairing(n.id); x.fetch()
        x.pairing.tapPair(n.id, t0); x.runPairSends(t0)
        n.deliver(t0)
        assertTrue(n.store.peer(x.id)!!.offersPairAgain)
        n.pairing.cancelPairing(x.id)
        assertFalse(n.store.peer(x.id)!!.pairAgain) // cleared by Cancel pairing
        n.store.putPeer(n.store.peer(x.id)!!.copy(pairAgain = true))
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0 + 1))
        assertFalse(n.store.peer(x.id)!!.pairAgain) // cleared by starting a pair
    }

    /** A rejected device shows again once it sends a new pairing request, and the pairing completes on both sides. */
    @Test fun newPairingRequestClearsReject() {
        assertTrue(x.approve.deny(n.id) is ApiResult.Ok)
        assertTrue(x.store.peer(n.id)!!.deniedByMe)
        pairShown()
        assertFalse(x.store.peer(n.id)!!.deniedByMe)
        approveBoth()
        assertTrue(n.store.peer(x.id)!!.approvesMe && x.store.peer(n.id)!!.approvesMe)
    }

    /** Both devices rejected each other: Pair under Rejected devices ends the rejection and the pairing completes. */
    @Test fun pairAfterMutualRejectCompletes() {
        assertTrue(x.approve.deny(n.id) is ApiResult.Ok)
        assertTrue(n.approve.deny(x.id) is ApiResult.Ok)
        assertTrue(n.store.peer(x.id)!!.deniedByMe && x.store.peer(n.id)!!.deniedByMe)
        pairShown()
        assertFalse(n.store.peer(x.id)!!.deniedByMe)
        assertFalse(x.store.peer(n.id)!!.deniedByMe)
        approveBoth()
        assertTrue(n.store.peer(x.id)!!.approvesMe && x.store.peer(n.id)!!.approvesMe)
    }

    /** History holds no device status: a reject shows its notice and stores no row. */
    @Test fun rejectStoresNoHistoryRow() {
        pairShown(); approveBoth(); n.fetch()
        assertTrue(x.approve.deny(n.id) is ApiResult.Ok)
        n.deliver(t0)
        assertTrue(n.effects.log.contains("denied"))
        assertTrue(n.store.history.toString(), n.store.history.none { it.type == "denied" })
    }

    /** Pair on a rejected device clears the reject, so its row shows again. */
    @Test fun ownPairClearsReject() {
        n.store.putPeer(n.store.peer(x.id)!!.copy(deniedByMe = true))
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        assertFalse(n.store.peer(x.id)!!.deniedByMe)
    }

    @Test fun pairTapSaysWhyItCannotStart() {
        // each refusal carries its reason, so the app can say what to do.
        assertEquals(PairStart.NO_DEVICE, n.pairing.tapPair("not-on-this-account", t0))
        val listed = n.store.peer(x.id)!!
        n.store.putPeer(listed.copy(listEncPub = null))
        assertEquals(PairStart.NOT_READY, n.pairing.tapPair(x.id, t0))
        assertNull(n.store.pairing(x.id))
        n.store.putPeer(listed)
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        assertEquals(PairStart.IN_PROGRESS, n.pairing.tapPair(x.id, t0))
        n.store.pairing(x.id)?.let { n.store.deletePairing(x.id) }
        n.store.putPeer(n.store.peer(x.id)!!.copy(signPub = listed.listSignPub, encPub = listed.listEncPub, pairingId = ByteArray(16)))
        assertEquals(PairStart.PAIRED, n.pairing.tapPair(x.id, t0))
        assertEquals(PairStart.NO_DEVICE, n.pairing.pairAgain("not-on-this-account", t0) {})
    }

    @Test fun approveWithUnreadableNameFailsThePairing() {
        pairShown()
        n.approve.approve(x.id) // N waiting for X
        // X's approve carries a name entry whose signature does not verify.
        val xp = x.store.peer(n.id)!!
        val c = x.store.reserveCounter(n.id)
        val bad = com.pusharmor.protocol.NameEntryClear(com.pusharmor.crypto.B64url.encode("Laptop".toByteArray()), c, com.pusharmor.crypto.B64url.encode(ByteArray(64)))
        val msg = com.pusharmor.protocol.InnerMessage.build(x.me.keys, x.me.idRaw, n.id, com.pusharmor.crypto.B64url.decode(xp.encPub!!), xp.pairingId!!, c,
            com.pusharmor.protocol.MessageBody.Approve(bad))
        n.receive.onMessage(msg, t0)
        val p = n.store.peer(x.id)!!
        assertFalse(p.pinned) // the pairing did not complete
        assertNull(p.name)
        assertNull(n.store.pairing(x.id))
        assertEquals(PairingEngine.NAME_UNREADABLE, p.note)
        assertTrue(n.effects.log.contains("nameUnreadable"))
        assertFalse(n.effects.log.contains("couldNotRead"))
    }

    /** Pair on a row this device rejected while it was pinned (Rejected devices section) drops the old pin and starts a fresh pairing. */
    @Test fun pairOnPinnedRowThisDeviceRejectedStartsFreshPairing() {
        pairShown()
        n.approve.deny(x.id) // Codes differ
        val p0 = n.store.peer(x.id)!!
        assertTrue(p0.pinned && p0.deniedByMe)
        assertNull(n.store.pairing(x.id))
        assertEquals(PairStart.STARTED, n.pairing.pairAgain(x.id, t0 + 1000) { n.reconcile.run() })
        val p = n.store.peer(x.id)!!
        assertFalse(p.pinned) // old pin dropped
        assertFalse(p.deniedByMe) // the rejection ends
        assertEquals(PairState.COMMITTED, n.store.pairing(x.id)!!.state)
    }

    @Test fun pairOnRowTheOtherDeviceRejectedStartsFreshPairing() {
        pairShown()
        n.approve.approve(x.id) // N waiting
        x.approve.deny(n.id) // X rejects N
        n.deliver(t0); n.fetch()
        val p0 = n.store.peer(x.id)!!
        assertTrue(p0.rejectsMe)
        assertFalse(p0.offersPairAgain)
        assertEquals(PairStart.STARTED, n.pairing.pairAgain(x.id, t0 + 1000) { n.reconcile.run() })
        assertFalse(n.store.peer(x.id)!!.pinned) // old pin dropped
        assertEquals(PairState.COMMITTED, n.store.pairing(x.id)!!.state)
    }

    @Test fun pairAgainOnHalfStateCancelsThenStartsFreshPairing() {
        pairShown()
        n.approve.approve(x.id) // N waiting; X never approves
        x.pairing.cancelPairing(n.id); x.fetch()
        x.pairing.tapPair(n.id, t0); x.runPairSends(t0)
        n.deliver(t0)
        assertTrue(n.store.peer(x.id)!!.waiting) // the half state row
        assertTrue(n.store.peer(x.id)!!.offersPairAgain) // marker set with the notice
        val oldPid = n.store.peer(x.id)!!.pairingId!!
        val oldCommit = n.store.pairing(x.id)!!.cN!!.copyOf()
        var reconciled = false
        assertEquals(PairStart.STARTED, n.pairing.pairAgain(x.id, t0 + 1000) { n.reconcile.run(); reconciled = true })
        assertTrue(reconciled) // the cancel's reconcile lands before the new pairing starts
        assertFalse(x.id in n.allow)
        val p = n.store.peer(x.id)!!
        assertFalse(p.pairAgain) // marker cleared
        assertFalse(p.pinned) // old pin and pairing id dropped
        assertNull(p.pairingId)
        val row = n.store.pairing(x.id)!!
        assertEquals(PairRole.N, row.role)
        assertEquals(PairState.COMMITTED, row.state) // new pairing started
        assertFalse(row.cN!!.contentEquals(oldCommit))
        assertEquals(PairStart.IN_PROGRESS, n.pairing.pairAgain(x.id, t0 + 1000) {}) // not a half state now
        // it completes as a fresh pairing. The two commits cross; lower id stays N. When X is the
        // lower id it already sent its commit, so the crossing sends that commit again.
        val t1 = t0 + 1000
        repeat(4) { n.runPairSends(t1); x.runPairSends(t1); x.deliver(t1); n.deliver(t1) }
        assertEquals(PairState.SHOWN, n.store.pairing(x.id)!!.state)
        assertEquals(PairState.SHOWN, x.store.pairing(n.id)!!.state)
        assertEquals(n.store.pairing(x.id)!!.fingerprint, x.store.pairing(n.id)!!.fingerprint)
        assertFalse(oldPid.contentEquals(n.store.peer(x.id)!!.pairingId!!))
    }

    @Test fun replayGivesInvalidAndHistoryDuplicateRepresents() {
        pairShown(); approveBoth(); n.fetch()
        n.send.send(listOf(x.id), ContentType.TEXT, "once", t0)
        val m = x.inbox.first()
        x.deliver(t0)
        x.inbox.add(m); x.deliver(t0)
        assertTrue(x.effects.log.any { it.startsWith("represent:") })
        assertFalse(x.effects.log.contains("invalid"))
    }

    @Test fun cliPeerNotListeningIsSendOnly() {
        pairShown(); approveBoth(); n.fetch()
        x.platform = "cli"; x.listening = false
        // the relay result clears listening and asks for a GET /peers
        val out = n.send.send(listOf(x.id), ContentType.TEXT, "a", t0)
        assertEquals(mapOf(x.id to "not listening"), out.results)
        assertFalse(n.store.peer(x.id)!!.listening)
        assertTrue(n.effects.log.contains("fetch"))
        // GET /peers keeps platform "cli" and listening false: out of All
        n.fetch()
        assertEquals("cli", n.store.peer(x.id)!!.platform)
        assertFalse(n.store.peer(x.id)!!.inAll)
        assertTrue(com.pusharmor.protocol.allSet(n.store.peers()).none { it.id == x.id })
        x.listening = true
        n.fetch()
        assertTrue(n.store.peer(x.id)!!.inAll)
    }

    // ---- sync deletions ----

    /** Paired N and X; N sent "a" to X and X sent "b" to N, so each side has one out row and one in row with an id. */
    private fun pairedWithMessages() {
        pairShown(); approveBoth(); n.fetch(); x.fetch()
        n.send.send(listOf(x.id), ContentType.TEXT, "a", t0); x.deliver(t0)
        x.send.send(listOf(n.id), ContentType.TEXT, "b", t0); n.deliver(t0)
    }

    private fun sends(d: FakeWorker.Device) = d.calls.count { it == "send" }

    @Test fun sendAddsAMessageIdStoredOnTheOutAndInRows() {
        pairedWithMessages()
        val out = n.store.history.single { it.content == "a" }
        val inRow = x.store.history.single { it.content == "a" }
        assertEquals(Direction.SENT, out.direction)
        assertEquals(Direction.RECEIVED, inRow.direction)
        assertEquals(22, out.msgId!!.length)
        assertEquals(out.msgId, inRow.msgId)
    }

    @Test fun delRemovesMatchingInAndOutRowsAndCancelsTheirNotifications() {
        pairedWithMessages()
        x.store.insertHistory(HistoryRow(direction = Direction.RECEIVED, peerId = n.id, type = "text", content = "old", at = t0)) // no id
        val before = sends(n)
        assertNull(n.deleteSync.send(n.store.history.toList(), sync = true)!!.failed)
        assertEquals(before + 1, sends(n))
        val gone = x.store.history.filter { it.content == "a" || it.content == "b" }.map { it.id }
        x.deliver(t0)
        assertEquals(listOf("old"), x.store.history.map { it.content })
        assertTrue(x.effects.log.contains("deleted:$gone:2"))
    }

    /** The receive path has no setting: a del always applies, whatever the receiver's own Sync deletions switch says. */
    @Test fun delMatchingNothingIsFineAndMakesNoHistoryRow() {
        pairedWithMessages()
        val keep = x.store.history.toList()
        assertNull(n.deleteSync.send(listOf(HistoryRow(direction = Direction.SENT, peerId = null, type = "text", at = t0, msgId = "zzz")), sync = true)!!.failed)
        x.deliver(t0)
        assertEquals(keep, x.store.history)
        assertTrue(x.effects.log.contains("deleted:[]:0"))
    }

    @Test fun settingOffOrRowsWithoutIdSendNothing() {
        pairedWithMessages()
        val before = sends(n)
        assertNull(n.deleteSync.send(n.store.history.toList(), sync = false))
        assertNull(n.deleteSync.send(listOf(HistoryRow(direction = Direction.SENT, peerId = null, type = "text", at = t0)), sync = true))
        assertEquals(before, sends(n))
        assertTrue(x.inbox.isEmpty())
    }

    @Test fun workerFailureIsReturnedSoTheRowsAreKept() {
        pairedWithMessages()
        n.offline = true
        assertEquals(ApiResult.Network, n.deleteSync.send(n.store.history.toList(), sync = true)!!.failed)
        assertTrue(x.inbox.isEmpty())
        n.offline = false
        n.rateLimitNext = 1
        assertTrue(n.deleteSync.send(n.store.history.toList(), sync = true)!!.failed is ApiResult.Http)
    }

    /** Delete all: every row with an id is named, split over several del messages under the wire cap. */
    @Test fun deleteAllSendsEveryIdInSeveralDels() {
        pairedWithMessages()
        val ids = (1..300).map { _ -> com.pusharmor.crypto.B64url.encode(ByteArray(48).also { b -> java.security.SecureRandom().nextBytes(b) }) }
        for (id in ids) { n.store.insertHistory(HistoryRow(direction = Direction.SENT, peerId = null, type = "text", at = t0, msgId = id)); x.store.insertHistory(HistoryRow(direction = Direction.RECEIVED, peerId = n.id, type = "text", at = t0, msgId = id)) }
        val before = sends(n)
        assertNull(n.deleteSync.send(n.store.history.toList(), sync = true)!!.failed)
        assertTrue(sends(n) - before > 1)
        x.deliver(t0)
        assertTrue(x.store.history.isEmpty())
        assertFalse(x.effects.log.contains("couldNotRead"))
    }

    @Test fun cliDevicesAreNoTargets() {
        pairedWithMessages()
        n.store.peer(x.id)!!.let { n.store.putPeer(it.copy(platform = "cli")) }
        val before = sends(n)
        assertNull(n.deleteSync.send(n.store.history.toList(), sync = true))
        assertEquals(before, sends(n))
    }

    private fun manyIds(k: Int): List<String> {
        val ids = (1..k).map { _ -> com.pusharmor.crypto.B64url.encode(ByteArray(48).also { b -> java.security.SecureRandom().nextBytes(b) }) }
        for (id in ids) n.store.insertHistory(HistoryRow(direction = Direction.SENT, peerId = null, type = "text", at = t0, msgId = id))
        return ids
    }

    /** One del call fails: the others are still made, only the failed one's ids are not accepted. */
    @Test fun aFailedCallDoesNotStopTheOthers() {
        pairedWithMessages()
        manyIds(300)
        val chunks = com.pusharmor.protocol.InnerMessage.delChunks(n.store.history.mapNotNull { it.msgId })
        assertTrue(chunks.size > 2)
        val before = sends(n)
        n.failSends = setOf(before + 2)
        val accepted = ArrayList<List<String>>()
        val r = n.deleteSync.send(n.store.history.toList(), sync = true) { accepted.add(it) }!!
        assertEquals(ApiResult.Network, r.failed)
        assertEquals(before + chunks.size, sends(n))
        assertEquals(chunks.filterIndexed { i, _ -> i != 1 }, accepted)
        assertTrue(r.missed.isEmpty())
    }

    /** A push the push service did not take is sent again to that device only; a later "sent" means no notice. */
    @Test fun aFailedPushIsSentAgainAndThenNotReported() {
        pairedWithMessages()
        x.pushFailNext = 1
        val before = sends(n)
        val r = n.deleteSync.send(n.store.history.toList(), sync = true)!!
        assertNull(r.failed)
        assertTrue(r.missed.isEmpty())
        assertEquals(listOf(1000L), n.sleeps)
        assertEquals(before + 2, sends(n))
        x.deliver(t0)
        assertTrue(x.store.history.none { it.content == "a" || it.content == "b" })
    }

    @Test fun aPushStillFailingAfterThreeTriesIsReported() {
        pairedWithMessages()
        x.pushFailNext = 3
        val r = n.deleteSync.send(n.store.history.toList(), sync = true)!!
        assertEquals(mapOf(x.id to "failed:fcm-500"), r.missed)
        assertEquals(listOf(1000L, 3000L), n.sleeps)
    }

    /** A final word (logged out) is not sent again. */
    @Test fun aFinalWordIsNotRetried() {
        pairedWithMessages()
        x.loggedOut = true
        val before = sends(n)
        val r = n.deleteSync.send(n.store.history.toList(), sync = true)!!
        assertEquals(mapOf(x.id to "logged out"), r.missed)
        assertEquals(before + 1, sends(n))
        assertTrue(n.sleeps.isEmpty())
    }

    /** The relay server took the del, a push failed, and the retry call fails: no relay failure, the device is named. */
    @Test fun aFailedRetryCallIsNotARelayFailure() {
        pairedWithMessages()
        x.pushFailNext = 1
        val before = sends(n)
        n.failSends = setOf(before + 2, before + 3)
        val r = n.deleteSync.send(n.store.history.toList(), sync = true)!!
        assertNull(r.failed)
        assertEquals(mapOf(x.id to "failed:fcm-500"), r.missed)
    }

    /** A device that logged out is no target: no del is sent, so it is not named as a device that missed it. */
    @Test fun loggedOutDevicesAreNoTargets() {
        pairedWithMessages()
        n.store.peer(x.id)!!.let { n.store.putPeer(it.copy(loggedOut = true)) }
        val before = sends(n)
        assertNull(n.deleteSync.send(n.store.history.toList(), sync = true))
        assertEquals(before, sends(n))
    }
}
