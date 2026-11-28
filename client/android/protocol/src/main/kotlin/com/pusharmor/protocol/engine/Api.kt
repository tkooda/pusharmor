package com.pusharmor.protocol.engine

/**
 * Outcome of one signed Worker call after the client's own retries (429 inside the 8 s budget;
 * 5xx / network 3 tries in all). Implemented by :net.
 */
sealed class ApiResult<out T> {
    data class Ok<T>(val value: T, val pushMissing: Boolean = false) : ApiResult<T>()

    /**
     * HTTP error with the catalog error word; [retryAfter] seconds on 429; [ids] on 400 "messages missing";
     * [account] (the ticket's account id) on 401 "account mismatch".
     */
    data class Http(val status: Int, val error: String?, val retryAfter: Long? = null, val ids: List<String> = emptyList(), val account: String? = null) : ApiResult<Nothing>()

    /** No reply (offline, timeout, TLS). */
    object Network : ApiResult<Nothing>()

    val isClockSkew: Boolean get() = this is Http && status == 401 && error == "clock skew"
    val isLoggedOut: Boolean get() = this is Http && status == 401 && error == "logged out"
    val isUnknownPeer: Boolean get() = this is Http && status == 401 && error == "unknown peer"
    val isMessagesMissing: Boolean get() = this is Http && status == 400 && error == "messages missing"
}

/** Reply of POST /approve and POST /deny: "r" and, for approve, the returned "c". */
data class ApproveReply(val result: String, val c: String? = null)

/** One entry of GET /peers. */
data class ListedPeer(
    val id: String,
    val signPub: String,
    val encPub: String,
    val platform: String,
    val created: Long,
    val loggedOut: Boolean,
    val approves: Int,
    val approvedBy: Int,
    val approvesMe: Boolean,
    val deniesMe: Boolean,
    val reachable: Boolean,
    val nameForMe: String?,
    /** "listening" of a "cli" entry; absent for other platforms (true). */
    val listening: Boolean = true,
    /** Number of devices this one is paired with; absent (null) from an older relay server in the device limit reply. */
    val pairs: Int? = null,
)

/**
 * [removed]: optional GET /peers field, B id -> the sealed remove(B) message the remover sent for this device.
 * [myRelayFault]: the relay server's last push to this device failed on the relay server's side; absent = false.
 */
data class PeersReply(val myPushSha256: String?, val myAllow: List<String>, val peers: List<ListedPeer>, val removed: Map<String, String> = emptyMap(),
    val myRelayFault: Boolean = false)

/** The Worker calls the engines make (signed, PA-Time from the synced offset). */
interface Api {
    fun send(messages: Map<String, String>): ApiResult<Map<String, String>>
    fun approve(x: String, body: ByteArray): ApiResult<ApproveReply>
    fun deny(x: String, c: String): ApiResult<ApproveReply>
    fun withdraw(x: String): ApiResult<ApproveReply>
    fun pair(x: String, kind: String, c: String): ApiResult<String>
    fun peers(): ApiResult<PeersReply>
    fun logout(messages: Map<String, String>): ApiResult<Map<String, String>>
    fun login(ticket: String, messages: Map<String, String>): ApiResult<Map<String, String>>
    fun rename(names: Map<String, String>, messages: Map<String, String>): ApiResult<Map<String, String>>
    fun deletePeer(id: String, messages: Map<String, String>): ApiResult<Map<String, String>>

    companion object {
        /** POST /approve body, serialized once; the same bytes are re-sent while waiting. */
        fun approveBody(c: String, name: String): ByteArray =
            "{\"c\":${com.pusharmor.protocol.StrictJson.quote(c)},\"name\":${com.pusharmor.protocol.StrictJson.quote(name)}}".toByteArray(Charsets.UTF_8)
    }
}
