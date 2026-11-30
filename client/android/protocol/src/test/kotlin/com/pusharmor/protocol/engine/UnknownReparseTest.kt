package com.pusharmor.protocol.engine

import com.pusharmor.crypto.B64url
import com.pusharmor.crypto.Hpke
import com.pusharmor.protocol.DeflateRaw
import com.pusharmor.protocol.InnerMessage
import com.pusharmor.protocol.ReplayWindow
import com.pusharmor.protocol.TestPeer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Unknown rows keep their message JSON; after an app update the rows this version reads become normal rows. */
class UnknownReparseTest {
    private val me = TestPeer()
    private val a = TestPeer()
    private val pid = ByteArray(8) { 7 }
    private val store = MemStore()
    private val effects = RecEffects()
    private val receive = ReceiveEngine(store, Identity(me.keys, me.id), effects)

    init {
        store.putPeer(a.asPeer(pid))
        store.putWindow(a.id, pid, ReplayWindow.fresh())
    }

    private fun wireOf(json: String): String {
        val deflated = DeflateRaw.deflate(json.toByteArray(Charsets.UTF_8))
        val body = InnerMessage.buildBodyFromDeflated(a.idRaw, pid, deflated, null, 512)
        val sig = a.keys.sign(InnerMessage.signedBytes(me.id, body))
        val sealed = Hpke().seal(me.keys.encPub, Hpke.INFO_MSG, me.id.toByteArray(Charsets.US_ASCII), sig + body)
        return B64url.encode(sealed)
    }

    /** An unknown row as an earlier version stored it. */
    private fun unknownRow(json: String?, read: Boolean = false, at: Long = 1234): Long =
        store.insertHistory(HistoryRow(direction = Direction.RECEIVED, peerId = a.id, type = HistoryRow.UNKNOWN, content = "future", n = 5,
            pairingId = pid, at = at, read = read, msgId = "abc_-9", json = json))

    private var lastRun: String? = null
    private fun start(version: String) = ReceiveEngine.reparseOnVersionChange(store, version, { lastRun }, { lastRun = it })

    @Test fun unknownRowKeepsTheMessageJson() {
        val json = "{\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"future\":\"x\"}"
        receive.onMessage(wireOf(json), 1000)
        val row = store.history.single()
        assertEquals(HistoryRow.UNKNOWN, row.type)
        assertEquals(json, row.json)
    }

    @Test fun newerVersionRowKeepsTheMessageJson() {
        val json = "{\"v\":2,\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"text\":\"x\"}"
        receive.onMessage(wireOf(json), 1000)
        assertEquals(HistoryRow.UNKNOWN, store.history.single().type)
        assertEquals(json, store.history.single().json)
    }

    @Test fun knownRowsKeepNoJson() {
        receive.onMessage(wireOf("{\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"text\":\"x\"}"), 1000)
        assertNull(store.history.single().json)
    }

    @Test fun afterAnUpdateATextJsonBecomesTheRowAReceiveStoresWithNoSideEffects() {
        val id = unknownRow("{\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"text\":\"hello\"}", read = true)
        assertTrue(start("2"))
        // what a normal receive of the same message stores, at the row's id, time and read state
        val st = MemStore()
        st.putPeer(a.asPeer(pid)); st.putWindow(a.id, pid, ReplayWindow.fresh())
        ReceiveEngine(st, Identity(me.keys, me.id), RecEffects()).onMessage(wireOf("{\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"text\":\"hello\"}"), 1234)
        assertEquals(st.history.single().copy(id = id, read = true, pairingId = null), store.history.single().copy(pairingId = null))
        assertTrue(pid.contentEquals(store.history.single().pairingId))
        assertEquals("text", store.history.single().type)
        assertEquals("hello", store.history.single().content)
        assertNull(store.history.single().json)
        assertTrue(effects.log.isEmpty())
    }

    @Test fun afterAnUpdateAFileJsonBecomesAFileRowWithNoDownload() {
        val f = "{\"url\":\"https://b2file.pusharmor.com/v1/x\",\"expires\":1795405632,\"key\":\"MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY\",\"name\":\"a.pdf\",\"size\":5,\"sha256\":\"n4bQgYhMfWWaL-qgxVrQFaO_TxsrC4Is0V1sFbDwCgg\"}"
        val id = unknownRow("{\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"file\":$f}")
        assertTrue(start("2"))
        val row = store.history.single()
        assertEquals(id, row.id)
        assertEquals(HistoryRow.FILE, row.type)
        assertEquals("a.pdf", InnerMessage.fileValueOf(com.pusharmor.protocol.StrictJson.parseOrNull(row.content!!))!!.name)
        assertEquals(1234L, row.at)
        assertFalse(row.read)
        // the kept JSON marks it as a file that never downloads by itself
        assertEquals("{\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"file\":$f}", row.json)
        assertTrue(effects.log.isEmpty())
    }

    @Test fun aStillUnknownRowStaysUnknownWithItsJson() {
        val json = "{\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"future\":\"x\"}"
        unknownRow(json)
        val before = store.history.single().toString()
        assertTrue(start("2"))
        assertEquals(before, store.history.single().toString())
        assertEquals(json, store.history.single().json)
        // a newer format version is still unknown here
        store.history.clear()
        unknownRow("{\"v\":2,\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"text\":\"x\"}")
        assertTrue(start("3"))
        assertEquals(HistoryRow.UNKNOWN, store.history.single().type)
    }

    @Test fun aRowWithNoJsonIsUntouched() {
        unknownRow(null)
        val before = store.history.single().toString()
        assertTrue(start("2"))
        assertEquals(before, store.history.single().toString())
    }

    @Test fun reparseRunsOncePerVersionChange() {
        assertTrue(start("1"))
        assertFalse(start("1"))
        // a row stored while this version runs is not read again until the version changes
        unknownRow("{\"n\":5,\"id\":\"abc_-9\",\"show\":true,\"text\":\"hello\"}")
        assertFalse(start("1"))
        assertEquals(HistoryRow.UNKNOWN, store.history.single().type)
        assertTrue(start("2"))
        assertEquals("text", store.history.single().type)
        assertFalse(start("2"))
        assertEquals("2", lastRun)
    }
}
