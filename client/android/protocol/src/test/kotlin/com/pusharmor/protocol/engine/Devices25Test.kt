package com.pusharmor.protocol.engine

import com.pusharmor.protocol.ContentType
import com.pusharmor.protocol.PairDecide
import com.pusharmor.protocol.PairState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** An account with 25 devices: this one and 24 others, all paired and approved. */
class Devices25Test {
    private val t0 = 1_761_300_000_000L
    private val w = FakeWorker()
    private val n = w.add("N")

    private fun pairAndApprove(x: FakeWorker.Device) {
        n.fetch(); x.fetch()
        assertEquals(PairStart.STARTED, n.pairing.tapPair(x.id, t0))
        n.runPairSends(t0); x.deliver(t0); x.runPairSends(t0); n.deliver(t0); n.runPairSends(t0); x.deliver(t0)
        assertEquals(PairState.SHOWN, n.store.pairing(x.id)!!.state)
        n.approve.approve(x.id); x.approve.approve(n.id); n.deliver(t0)
    }

    private fun others(count: Int): List<FakeWorker.Device> {
        val list = (1..count).map { w.add("X$it") }
        for (x in list) pairAndApprove(x)
        n.fetch(); for (x in list) x.fetch()
        assertEquals(list.map { it.id }.toSet(), n.deleteSync.targets().map { it.id }.toSet())
        return list
    }

    private fun sends() = n.calls.count { it == "send" }

    @Test fun aSendToAll24OthersIsOneCall() {
        val list = others(24)
        val before = sends()
        val r = n.send.send(list.map { it.id }, ContentType.TEXT, "hello", t0)
        assertEquals(24, r.sent)
        assertEquals(before + 1, sends())
        for (x in list) { x.deliver(t0); assertEquals(listOf("hello"), x.store.history.map { it.content }) }
    }

    @Test fun aSyncedDeleteTo24OthersIsOneCall() {
        val list = others(24)
        n.send.send(list.map { it.id }, ContentType.TEXT, "hello", t0)
        for (x in list) x.deliver(t0)
        val before = sends()
        val r = n.deleteSync.send(n.store.history.toList(), sync = true)!!
        assertNull(r.failed)
        assertEquals(before + 1, sends())
        assertEquals(list.map { it.id }.toSet(), r.accepted.values.single())
        for (x in list) { x.deliver(t0); assertEquals(emptyList<String?>(), x.store.history.map { it.content }) }
    }

    @Test fun aSyncedDeleteSplitsAt24PerCall() {
        assertEquals(24, DeleteSync.MAX_TARGETS)
        val list = others(25)
        n.send.send(list.map { it.id }, ContentType.TEXT, "hello", t0)
        val before = sends()
        val r = n.deleteSync.send(n.store.history.toList(), sync = true)!!
        assertNull(r.failed)
        assertEquals(before + 2, sends())
        assertEquals(25, r.accepted.values.single().size)
    }

    @Test fun pairingsFrom255DevicesAtOnceStayOpenAndThe256thIsDropped() {
        assertEquals(255, PairDecide.MAX_OPEN_ENTRIES)
        val senders = (1..256).map { w.add("S$it") }
        n.fetch()
        for (s in senders) { s.fetch(); s.pairing.tapPair(n.id, t0); s.runPairSends(t0); n.deliver(t0) }
        assertEquals(senders.take(255).map { it.id }.toSet(), n.store.pairings().map { it.peerId }.toSet())
        assertEquals(PairDecide.CAP, n.store.capTimestamps().size) // the automatic reply cap still holds
    }

    @Test fun pairingsFrom30DevicesAtOnceAreAllKept() {
        val senders = (1..30).map { w.add("T$it") }
        n.fetch()
        for (s in senders) { s.fetch(); s.pairing.tapPair(n.id, t0); s.runPairSends(t0); n.deliver(t0) }
        assertEquals(senders.map { it.id }.toSet(), n.store.pairings().map { it.peerId }.toSet())
    }

    @Test fun aRenameAcross30DevicesSplitsAt24PerCall() {
        val ids = (1..30).map { "id$it" }
        val sizes = ArrayList<Pair<Int, Int>>()
        val api = object : Api by n.api {
            override fun rename(names: Map<String, String>, messages: Map<String, String>): ApiResult<Map<String, String>> {
                sizes.add(names.size to messages.size)
                return ApiResult.Ok(messages.mapValues { "sent" })
            }
        }
        val r = api.renameChunked(ids.associateWith { "n$it" }, ids.associateWith { "m$it" }) as ApiResult.Ok
        assertEquals(listOf(24 to 24, 6 to 6), sizes)
        assertEquals(ids.toSet(), r.value.keys)
    }

    @Test fun aSendTo30DevicesSplitsAt24PerCallAndMarksALaterFailedCall() {
        val ids = (1..30).map { "id$it" }
        val sizes = ArrayList<Int>()
        val api = object : Api by n.api {
            override fun send(messages: Map<String, String>): ApiResult<Map<String, String>> {
                sizes.add(messages.size)
                return if (sizes.size == 1) ApiResult.Ok(messages.mapValues { "sent" }) else ApiResult.Network
            }
        }
        val r = api.sendChunked(ids.associateWith { "m$it" }) as ApiResult.Ok
        assertEquals(listOf(24, 6), sizes)
        assertEquals(ids.toSet(), r.value.keys)
        assertEquals(24, r.value.values.count { it == "sent" })
        assertEquals(6, r.value.values.count { it == "failed" })
    }
}
