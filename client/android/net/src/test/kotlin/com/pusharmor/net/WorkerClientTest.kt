package com.pusharmor.net

import com.pusharmor.crypto.B64url
import com.pusharmor.crypto.Ids
import com.pusharmor.crypto.P256
import com.pusharmor.crypto.SoftwareKeyOps
import com.pusharmor.protocol.engine.ApiResult
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class MemoryClockOffset(override var offsetS: Long = 0) : ClockOffset

class WorkerClientTest {
    private val server = MockWebServer().apply { start() }
    private val keys = SoftwareKeyOps.generate()
    private val id = B64url.encode(ByteArray(30) { 1 })
    private var clock = 1_761_300_000_000L
    private val slept = ArrayList<Long>()
    private val offset = MemoryClockOffset()
    private val client = WorkerClient({ keys }, { id }, offset, server.url("/"), WorkerClient.defaultHttp(), { clock }, { slept.add(it); clock += it })

    @After fun stop() = server.shutdown()

    /** [epoch] in unix seconds, as the Worker sends PA-Epoch. */
    private fun ok(body: String = "{\"r\":{}}", epoch: Long = clock / 1000) = MockResponse().setBody(body).setHeader("PA-Epoch", epoch.toString())

    @Test fun signsExactBodyBytesAndSyncsOffset() {
        server.enqueue(ok(epoch = clock / 1000 + 5))
        val r = client.send(mapOf("x" to "M"))
        assertTrue(r is ApiResult.Ok)
        val req = server.takeRequest()
        assertEquals("/v1/send", req.path)
        assertEquals(id, req.getHeader("PA-ID"))
        val t = req.getHeader("PA-Time")!!
        assertEquals(13, t.length)
        val body = req.body.readByteArray()
        assertEquals("{\"v\":1,\"m\":{\"x\":\"M\"}}", String(body))
        val sig = B64url.decode(req.getHeader("PA-Sig")!!)
        assertTrue(P256.verify(keys.signPub, Ids.requestSigningBytes("POST", "/v1/send", t, body), sig))
        assertEquals(5L, offset.offsetS)
        assertEquals("android/0.0.0", req.getHeader("PA-Client"))
        server.enqueue(ok())
        client.peers()
        assertEquals((clock + 5000).toString(), server.takeRequest().getHeader("PA-Time"))
    }

    @Test fun clockSkewReplyResyncsOffsetInSecondsAndOldHeaderIsIgnored() {
        server.enqueue(MockResponse().setResponseCode(401).setBody("{\"error\":\"clock skew\"}").setHeader("PA-Epoch", (clock / 1000 - 600).toString()))
        assertTrue(client.peers().isClockSkew)
        assertEquals(-600L, offset.offsetS)
        server.enqueue(MockResponse().setBody("{}").setHeader("PA-Epoch-Ms", (clock + 9000).toString()))
        client.peers()
        assertEquals(-600L, offset.offsetS)
        server.takeRequest()
        assertEquals((clock - 600_000).toString(), server.takeRequest().getHeader("PA-Time"))
    }

    @Test fun paClientOnEveryRequestAnd426Text() {
        val c = WorkerClient({ keys }, { id }, offset, server.url("/"), WorkerClient.defaultHttp(), { clock }, { clock += it }, paClient = "android/0.0.19")
        server.enqueue(ok("{\"request_token\":\"rt\"}"))
        c.authEmail("a@b.com", "k", "register", "t")
        assertEquals("android/0.0.19", server.takeRequest().getHeader("PA-Client"))
        server.enqueue(MockResponse().setResponseCode(426).setBody("{\"error\":\"update required\"}"))
        val r = c.peers()
        assertEquals("android/0.0.19", server.takeRequest().getHeader("PA-Client"))
        assertEquals("This version of PushArmor is too old. Update PushArmor to continue.", ErrorText.reason(r))
        assertEquals(2, server.requestCount)
    }

    @Test fun http426CallsUpdateHookOnSignedAndUnsignedCalls() {
        var n = 0
        val c = WorkerClient({ keys }, { id }, offset, server.url("/"), WorkerClient.defaultHttp(), { clock }, { clock += it }, onUpdateRequired = { n++ })
        server.enqueue(ok("{\"request_token\":\"rt\"}"))
        c.authEmail("a@b.com", "k", "register", "t")
        assertEquals(0, n)
        server.enqueue(MockResponse().setResponseCode(426).setBody("{\"error\":\"update required\"}"))
        server.enqueue(MockResponse().setResponseCode(426))
        c.peers(); c.authEmail("a@b.com", "k", "register", "t")
        assertEquals(2, n)
        assertEquals(3, server.requestCount)
    }

    @Test fun pushMissingHookSeesEveryReplyThatSaysIt() {
        var n = 0
        val c = WorkerClient({ keys }, { id }, offset, server.url("/"), WorkerClient.defaultHttp(), { clock }, { clock += it }, onPushMissing = { n++ })
        server.enqueue(ok("{\"r\":\"unapproved\"}"))
        c.withdraw("x")
        assertEquals(0, n)
        server.enqueue(ok("{\"r\":\"unapproved\",\"push_missing\":true}"))
        c.withdraw("x")
        assertEquals(1, n)
    }

    @Test fun authStateHookSeesUnknownPeerAndLoggedOutOnSignedCalls() {
        val seen = ArrayList<String>()
        val c = WorkerClient({ keys }, { id }, offset, server.url("/"), WorkerClient.defaultHttp(), { clock }, { clock += it }, { seen.add(it) })
        server.enqueue(MockResponse().setResponseCode(401).setBody("{\"error\":\"unknown peer\"}"))
        server.enqueue(MockResponse().setResponseCode(401).setBody("{\"error\":\"logged out\"}"))
        server.enqueue(MockResponse().setResponseCode(401).setBody("{\"error\":\"clock skew\"}"))
        c.send(mapOf("x" to "M")); c.peers(); c.send(mapOf("x" to "M"))
        assertEquals(listOf("unknown peer", "logged out"), seen)
    }

    @Test fun authStateHookCanHoldBackTheReply() {
        val c = WorkerClient({ keys }, { id }, offset, server.url("/"), WorkerClient.defaultHttp(), { clock }, { clock += it }, { false })
        server.enqueue(MockResponse().setResponseCode(401).setBody("{\"error\":\"unknown peer\"}"))
        assertTrue(c.peers() is ApiResult.Network)
        assertEquals(1, server.requestCount)
    }

    @Test fun retries429WithinBudgetWithSameBytesAndSignature() {
        server.enqueue(MockResponse().setResponseCode(429).setHeader("Retry-After", "2").setBody("{\"error\":\"rate limited\",\"retry_after\":2}"))
        server.enqueue(ok())
        assertTrue(client.send(mapOf("x" to "M")) is ApiResult.Ok)
        val a = server.takeRequest(); val b = server.takeRequest()
        assertEquals(a.getHeader("PA-Sig"), b.getHeader("PA-Sig"))
        assertArrayEquals(a.body.readByteArray(), b.body.readByteArray())
        assertEquals(listOf(2000L), slept)
    }

    @Test fun retryAfterShorterThanTheStepIsTheWait() {
        server.enqueue(MockResponse().setResponseCode(429).setBody("{\"error\":\"rate limited\"}"))
        server.enqueue(MockResponse().setResponseCode(429).setBody("{\"error\":\"rate limited\"}"))
        server.enqueue(MockResponse().setResponseCode(429).setHeader("Retry-After", "1").setBody("{\"error\":\"rate limited\"}"))
        server.enqueue(ok())
        assertTrue(client.send(mapOf("x" to "M")) is ApiResult.Ok)
        assertEquals(listOf(500L, 1500L, 1000L), slept) // 1 s from the server, not the 3 s step
        slept.clear()
        server.enqueue(MockResponse().setResponseCode(503).setBody("{\"error\":\"busy\"}"))
        server.enqueue(MockResponse().setResponseCode(503).setHeader("Retry-After", "1").setBody("{\"error\":\"busy\"}"))
        server.enqueue(ok())
        assertTrue(client.send(mapOf("x" to "M")) is ApiResult.Ok)
        assertEquals(listOf(1000L, 1000L), slept) // 1 s from the server, not the 3 s step
        slept.clear()
        server.enqueue(MockResponse().setResponseCode(503).setHeader("Retry-After", "5").setBody("{\"error\":\"busy\"}"))
        server.enqueue(ok())
        assertTrue(client.send(mapOf("x" to "M")) is ApiResult.Ok)
        assertEquals(listOf(5000L), slept)
    }

    @Test fun rateLimitTextIsPlainSentence() {
        assertEquals("Too many tries. Try again in 60 seconds.", ErrorText.reason(ApiResult.Http(429, "rate limited", null)))
        assertEquals("Too many tries. Try again in 2 minutes.", ErrorText.tooMany(120))
        assertEquals("Too many tries. Try again in 30 seconds.", ErrorText.tooMany(30))
        assertEquals("Too many tries. Try again in 1 second.", ErrorText.tooMany(1))
        assertEquals("1 second", ErrorText.wait(500))
        assertEquals("60 seconds", ErrorText.wait(60_000))
        assertEquals("2 minutes", ErrorText.wait(61_000))
        assertEquals("2 minutes", ErrorText.wait(120_000))
        assertEquals("3 minutes", ErrorText.wait(121_000))
        assertEquals("Too many tries. Try again in 2 minutes.", ErrorText.tooMany(90))
    }

    @Test fun retryAfterOverBudgetIsNotRetried() {
        server.enqueue(MockResponse().setResponseCode(429).setHeader("Retry-After", "60").setBody("{\"error\":\"rate limited\",\"retry_after\":60}"))
        val r = client.send(mapOf("x" to "M")) as ApiResult.Http
        assertEquals(429, r.status); assertEquals(60L, r.retryAfter)
        assertEquals(1, server.requestCount)
    }

    @Test fun retryAfterIsClampedToSevenDays() {
        server.enqueue(MockResponse().setResponseCode(429).setHeader("Retry-After", "2000000000").setBody("{\"error\":\"rate limited\"}"))
        assertEquals(604800L, (client.send(mapOf("x" to "M")) as ApiResult.Http).retryAfter)
        repeat(4) { server.enqueue(MockResponse().setResponseCode(429).setHeader("Retry-After", "-5").setBody("{\"error\":\"rate limited\"}")) }
        assertNull((client.send(mapOf("x" to "M")) as ApiResult.Http).retryAfter)
    }

    @Test fun zeroNegativeOrGarbageRetryAfterIsNoHint() {
        for (v in listOf("0", "-5", "soon", "")) {
            slept.clear()
            server.enqueue(MockResponse().setResponseCode(429).setHeader("Retry-After", v).setBody("{\"error\":\"rate limited\"}"))
            server.enqueue(ok())
            assertTrue(client.send(mapOf("x" to "M")) is ApiResult.Ok)
            assertEquals("value '$v'", listOf(500L), slept) // the client's own first step
        }
        server.enqueue(MockResponse().setResponseCode(429).setHeader("Retry-After", "0").setBody("{\"error\":\"rate limited\"}"))
        repeat(4) { server.enqueue(MockResponse().setResponseCode(429).setBody("{\"error\":\"rate limited\"}")) }
        assertNull((client.send(mapOf("x" to "M")) as ApiResult.Http).retryAfter)
    }

    private class MapHints : WaitHints {
        val m = HashMap<String, Long>()
        override fun until(key: String) = m[key] ?: 0L
        override fun set(key: String, untilMs: Long) { m[key] = untilMs }
    }

    private fun hinted(h: WaitHints) = WorkerClient({ keys }, { id }, offset, server.url("/"), WorkerClient.defaultHttp(), { clock }, { slept.add(it); clock += it }, hints = h)

    @Test fun jsonRetryAfterIsNotAWaitHint() {
        server.enqueue(MockResponse().setResponseCode(429).setBody("{\"error\":\"rate limited\",\"retry_after\":2}"))
        server.enqueue(ok())
        assertTrue(client.send(mapOf("x" to "M")) is ApiResult.Ok)
        assertEquals(listOf(500L), slept) // the 500 ms step, not the 2 s in the body
        val h = MapHints()
        server.enqueue(MockResponse().setResponseCode(429).setBody("{\"error\":\"rate limited\",\"retry_after\":3000}"))
        server.enqueue(ok())
        assertTrue(hinted(h).send(mapOf("x" to "M")) is ApiResult.Ok)
        assertTrue(h.m.isEmpty())
    }

    @Test fun hintOnAnyStatusBlocksTheSamePathUntilItEnds() {
        val h = MapHints()
        val c = hinted(h)
        server.enqueue(MockResponse().setResponseCode(503).setHeader("Retry-After", "1000").setBody("{\"error\":\"busy\"}"))
        val r1 = c.peers() as ApiResult.Http
        assertEquals(503, r1.status)
        assertEquals(1, server.requestCount) // 1000 s is over the call budget: no second try
        assertEquals(clock + 1_000_000, h.m["/v1/peers"])
        // inside the hint: no call is sent
        clock += 400_000
        val r2 = c.peers() as ApiResult.Http
        assertEquals(429, r2.status); assertEquals(600L, r2.retryAfter)
        assertEquals(1, server.requestCount)
        // another path is not held
        server.enqueue(ok())
        assertTrue(c.send(mapOf("x" to "M")) is ApiResult.Ok)
        // after the hint: sent again
        clock += 600_000
        server.enqueue(ok("{\"peers\":[]}"))
        c.peers()
        assertEquals(3, server.requestCount)
        // a 200 with a header is a hint too
        server.enqueue(ok().setHeader("Retry-After", "30"))
        c.send(mapOf("x" to "M"))
        assertEquals(clock + 30_000, h.m["/v1/send"])
    }

    @Test fun longHintsAreHonoredUpToSevenDays() {
        val h = MapHints()
        val c = hinted(h)
        server.enqueue(MockResponse().setResponseCode(429).setHeader("Retry-After", "259200"))
        assertEquals(259200L, (c.peers() as ApiResult.Http).retryAfter)
        assertEquals(clock + 259_200_000, h.m["/v1/peers"])
        server.enqueue(MockResponse().setResponseCode(503).setHeader("Retry-After", "864000"))
        assertEquals(604800L, (c.send(mapOf("x" to "M")) as ApiResult.Http).retryAfter)
        assertEquals(2, server.requestCount)
    }

    @Test fun longWaitTextNamesTheEndTime() {
        val z = java.time.ZoneId.of("UTC")
        val t = java.time.ZonedDateTime.of(2026, 11, 28, 10, 0, 0, 0, z).toInstant().toEpochMilli()
        assertEquals("The relay server asked to wait. Try again after Sat, Nov 28th @ 1:00 pm.", ErrorText.tooMany(10_800, t, z))
        assertEquals("The relay server asked to wait. Try again after Mon, Nov 30th @ 10:00 am.", ErrorText.tooMany(172_800, t, z))
        assertEquals("Too many tries. Try again in 60 minutes.", ErrorText.tooMany(3600, t, z))
    }

    @Test fun waitEndReadsAsWeekdayMonthOrdinalDayAnd12HourTime() {
        val z = java.time.ZoneId.of("UTC")
        fun at(d: Int, h: Int, m: Int) = ErrorText.waitEnd(java.time.ZonedDateTime.of(2026, 12, d, h, m, 0, 0, z))
        for ((d, suf) in listOf(1 to "st", 2 to "nd", 3 to "rd", 4 to "th", 11 to "th", 12 to "th", 13 to "th", 21 to "st", 22 to "nd", 23 to "rd", 31 to "st"))
            assertEquals("Dec $d$suf @ 9:05 am", at(d, 9, 5).substringAfter(", "))
        assertEquals("Tue, Dec 1st @ 12:00 pm", at(1, 12, 0))
        assertEquals("Wed, Dec 2nd @ 12:00 am", at(2, 0, 0))
        assertEquals("Thu, Dec 3rd @ 11:59 pm", at(3, 23, 59))
        assertEquals("Thu, Dec 3rd @ 7:30 am", at(3, 7, 30))
    }

    @Test fun every5xxTriedThreeTimesOneThenThreeSecondsApart() {
        for (status in listOf(500, 502, 503, 504, 599)) {
            slept.clear()
            val before = server.requestCount
            repeat(3) { server.enqueue(MockResponse().setResponseCode(status).setBody("{\"error\":\"unavailable\"}")) }
            assertEquals(status, (client.send(mapOf("x" to "M")) as ApiResult.Http).status)
            assertEquals(listOf(1000L, 3000L), slept)
            assertEquals(3, server.requestCount - before)
        }
    }

    @Test fun a5xxThenOkReturnsOk() {
        server.enqueue(MockResponse().setResponseCode(500))
        server.enqueue(ok())
        assertTrue(client.send(mapOf("x" to "M")) is ApiResult.Ok)
        assertEquals(listOf(1000L), slept)
    }

    @Test fun retryOptOutTriesOnce() {
        server.enqueue(MockResponse().setResponseCode(500))
        assertEquals(500, client.call("POST", "/v1/x", ByteArray(0), signed = false, retry = false)!!.status)
        server.shutdown()
        assertNull(client.call("POST", "/v1/x", ByteArray(0), signed = false, retry = false))
        assertTrue(slept.isEmpty())
    }

    @Test fun errorTextSentencesEndWithAPeriod() {
        val cases = listOf(401 to "clock skew", 401 to "logged out", 401 to "ticket expired", 401 to "unknown peer", 400 to "bad email",
            400 to "push endpoint not allowed", 413 to null, 429 to null, 502 to null, 403 to "banned", 409 to "some code", 500 to null)
        for ((status, error) in cases) {
            val t = ErrorText.reason(ApiResult.Http(status, error))
            assertTrue(t, t.endsWith(".") && t[0].isUpperCase() && !t.contains("browser") && !t.contains("code") && !t.contains("Error:"))
        }
        assertEquals("The relay server could not be reached. Check your internet connection and try again.", ErrorText.reason(ApiResult.Network))
    }

    @Test fun email502RetriedAndPermanentErrorsNot() {
        repeat(3) { server.enqueue(MockResponse().setResponseCode(502).setBody("{\"error\":\"email send failed\"}")) }
        val r = client.authEmail("a@b.com", "k", "register", "t")
        assertEquals("The relay server could not send the email. Try again.", ErrorText.reason(r))
        assertEquals(listOf(1000L, 3000L), slept)
        slept.clear()
        server.enqueue(MockResponse().setResponseCode(401).setBody("{\"error\":\"clock skew\"}"))
        assertTrue(client.peers().isClockSkew)
        server.enqueue(MockResponse().setResponseCode(401).setBody("{\"error\":\"logged out\"}"))
        assertTrue(client.peers().isLoggedOut)
        assertEquals(5, server.requestCount)
        assertTrue(slept.isEmpty())
    }

    @Test fun unsignedAuthAndRegisterWithoutPaId() {
        server.enqueue(ok("{\"request_token\":\"rt\"}"))
        assertEquals("rt", (client.authEmail("a@b.com", "k", "register", "t") as ApiResult.Ok).value)
        val a = server.takeRequest()
        assertNull(a.getHeader("PA-Sig")); assertNull(a.getHeader("PA-ID"))
        server.enqueue(MockResponse().setResponseCode(409).setBody("{\"error\":\"peer limit\",\"ticket\":\"t2\",\"peers\":[]}"))
        val r = client.register("t", "s", "e")
        assertTrue(r is WorkerClient.RegisterResult.Limit)
        val reg = server.takeRequest()
        assertNull(reg.getHeader("PA-ID"))
        assertTrue(reg.getHeader("PA-Sig") != null)
        assertTrue(String(reg.body.readByteArray()).contains("\"push\":null"))
    }

    @Test fun peersParsesCliPlatformAndListening() {
        fun e(id: String, platform: String, extra: String) =
            "{\"id\":\"$id\",\"sign_pub\":\"s\",\"enc_pub\":\"e\",\"platform\":\"$platform\",\"created\":1$extra}"
        server.enqueue(ok("{\"peers\":[" + e("a", "cli", ",\"listening\":false") + "," + e("b", "cli", ",\"listening\":true") + "," + e("c", "android", "") + "]}"))
        val ps = (client.peers() as ApiResult.Ok).value.peers
        assertEquals(listOf("cli", "cli", "android"), ps.map { it.platform })
        assertEquals(listOf(false, true, true), ps.map { it.listening })
    }

    @Test fun messagesMissingCarriesIds() {
        server.enqueue(MockResponse().setResponseCode(400).setBody("{\"error\":\"messages missing\",\"ids\":[\"a\",\"b\"]}"))
        val r = client.logout(emptyMap()) as ApiResult.Http
        assertTrue(r.isMessagesMissing)
        assertEquals(listOf("a", "b"), r.ids)
    }

    @Test fun networkErrorRetriedThenReported() {
        server.shutdown()
        assertTrue(client.peers() is ApiResult.Network)
        assertEquals(listOf(1000L, 3000L), slept)
    }

    @Test fun oversizedBodyIsBadReplyAndNotRetried() {
        val big = okio.Buffer().apply { write(ByteArray(1 shl 20) { 'a'.code.toByte() }); repeat(49) { write(ByteArray(1 shl 20)) } } // 50 MB
        server.enqueue(MockResponse().setBody(big))
        val r = client.send(emptyMap())
        assertTrue(r is ApiResult.Http && r.error == "bad reply")
        assertEquals(1, server.requestCount)
    }

    @Test fun peersOnceIsOneShortAttempt() {
        server.enqueue(ok("{\"peers\":[]}").setHeadersDelay(8, java.util.concurrent.TimeUnit.SECONDS))
        val t = System.nanoTime()
        assertTrue(client.peersOnce() is ApiResult.Network)
        assertTrue((System.nanoTime() - t) / 1_000_000 < WorkerClient.ONCE_TIMEOUT_MS + 1_000)
        assertEquals(1, server.requestCount)
        assertTrue(slept.isEmpty())
    }

    /** my_relay_fault reads true only when the relay server sends true; an older relay server leaves it out. */
    @Test fun peersReplyReadsRelayFault() {
        server.enqueue(ok("{\"peers\":[],\"my_relay_fault\":true}"))
        assertTrue((client.peers() as ApiResult.Ok).value.myRelayFault)
        server.enqueue(ok("{\"peers\":[]}"))
        assertTrue(!(client.peers() as ApiResult.Ok).value.myRelayFault)
    }

    /** Check again: a signed POST for this device, the result word back. */
    @Test fun checkIsSignedAndReadsTheResult() {
        server.enqueue(ok("{\"result\":\"relay\"}"))
        assertEquals("relay", (client.check() as ApiResult.Ok).value)
        val req = server.takeRequest()
        assertEquals("POST", req.method)
        assertEquals("/v1/peers/$id/check", req.path)
        val body = req.body.readByteArray()
        assertEquals("{}", String(body))
        val sig = B64url.decode(req.getHeader("PA-Sig")!!)
        assertTrue(P256.verify(keys.signPub, Ids.requestSigningBytes("POST", "/v1/peers/$id/check", req.getHeader("PA-Time")!!, body), sig))
    }
}
