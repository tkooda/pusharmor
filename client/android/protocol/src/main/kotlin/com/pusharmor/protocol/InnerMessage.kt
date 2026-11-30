package com.pusharmor.protocol

import com.pusharmor.crypto.B64url
import com.pusharmor.crypto.CryptoException
import com.pusharmor.crypto.Hpke
import com.pusharmor.crypto.Ids
import com.pusharmor.crypto.KeyOps
import com.pusharmor.crypto.P256
import com.pusharmor.crypto.ascii
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.security.KeyPair

/** Signed name entry as carried in approve / rename and stored per owner. */
data class NameEntryClear(val nameB64: String, val n: Long, val s: String) {
    fun toJson(): String = "{\"name\":${StrictJson.quote(nameB64)},\"n\":$n,\"s\":${StrictJson.quote(s)}}"
}

/**
 * A file message: [url] and [expires] (Unix seconds) from the upload reply, the 43-char b64url file [key], the
 * [name], the plaintext [size] in bytes, and the 43-char b64url [sha256] of the blob.
 */
data class FileValue(val url: String, val expires: Long, val key: String, val name: String, val size: Long, val sha256: String) {
    fun toJson(): String = "{\"url\":${StrictJson.quote(url)},\"expires\":$expires,\"key\":${StrictJson.quote(key)}," +
        "\"name\":${StrictJson.quote(name)},\"size\":$size,\"sha256\":${StrictJson.quote(sha256)}}"
}

/** The JSON type of an inner message (exactly one per message). */
sealed class MessageBody {
    abstract val key: String

    /** [id]: the message id ("id" field) that a later del names; null on old messages. */
    data class Url(val value: String, val id: String? = null) : MessageBody() { override val key = "url" }
    data class Text(val value: String, val id: String? = null) : MessageBody() { override val key = "text" }
    data class Tel(val value: String, val id: String? = null) : MessageBody() { override val key = "tel" }
    data class File(val value: FileValue, val id: String? = null) : MessageBody() { override val key = "file" }
    data class Approve(val entry: NameEntryClear) : MessageBody() { override val key = "approve" }
    data class Rename(val entry: NameEntryClear) : MessageBody() { override val key = "rename" }
    object Deny : MessageBody() { override val key = "deny" }
    data class Remove(val peerId: String) : MessageBody() { override val key = "remove" }
    object Delete : MessageBody() { override val key = "delete" }
    object Logout : MessageBody() { override val key = "logout" }
    object Login : MessageBody() { override val key = "login" }
    /** Sync deletions: delete the History rows with these message ids. */
    data class Del(val ids: List<String>) : MessageBody() { override val key = "del" }
    /**
     * A message marked "show" of a type or format version ([newer]) this version does not know, with its type key
     * ("" when none) and message id (null when none or not valid); never sent.
     */
    data class Unknown(val typeKey: String, val id: String?, val newer: Boolean = false) : MessageBody() {
        override val key = typeKey
        /** The full decrypted message JSON, kept on its History row so a later version can read it again; not part of equality. */
        var json: String? = null
            internal set
    }

    /** Message id of a url / text / tel / file / unknown content; null for controls and old messages. */
    val msgId: String? get() = when (this) { is Url -> id; is Text -> id; is Tel -> id; is File -> id; is Unknown -> id; else -> null }

    /** Control types (no History row; a seen n is a silent duplicate). */
    val isControl: Boolean get() = this !is Url && this !is Text && this !is Tel && this !is File && this !is Unknown

    fun valueJson(): String = when (this) {
        is Url -> StrictJson.quote(value)
        is Text -> StrictJson.quote(value)
        is Tel -> StrictJson.quote(value)
        is File -> value.toJson()
        is Approve -> entry.toJson()
        is Rename -> entry.toJson()
        is Remove -> StrictJson.quote(peerId)
        is Del -> ids.joinToString(",", "[", "]") { StrictJson.quote(it) }
        Deny, Delete, Logout, Login -> "1"
        is Unknown -> error("an unknown type is never sent")
    }

    companion object {
        fun content(type: ContentType, value: String, id: String? = null): MessageBody = when (type) {
            ContentType.URL -> Url(value, id)
            ContentType.TEXT -> Text(value, id)
            ContentType.TEL -> Tel(value, id)
        }

        private val ID_CHARS = Regex("[A-Za-z0-9_-]{1,64}")

        /** A message id as received: 1..64 chars of [A-Za-z0-9_-]. */
        fun validId(id: String): Boolean = ID_CHARS.matches(id)

        /** A new message id: 128 random bits, base64url without padding (22 chars). */
        fun newId(): String = com.pusharmor.crypto.B64url.encode(ByteArray(16).also { java.security.SecureRandom().nextBytes(it) })
    }
}

/** Keys pinned for a peer by a completed pairing, plus its pairing id. */
class PinnedKeys(val signPub: ByteArray, val encPub: ByteArray, val pairingId: ByteArray)

enum class FailReason { LENGTH, DECODE, DECRYPT, ID, NOT_PINNED, KEYS_CHANGED, SIGNATURE, PAIRING_ID, PADDING, INFLATE, JSON, TYPE }

sealed class OpenResult {
    /** Dropped, "could not read". [verifiedFrom] is set only when the signature verified and History may name the peer. */
    data class Fail(val reason: FailReason, val verifiedFrom: String? = null) : OpenResult()

    /** Signed by an id with no pin here (keys flag 0): drop and coalesced fetch. */
    data class UnknownSender(val fromId: String) : OpenResult()

    data class Ok(val fromId: String, val n: Long, val body: MessageBody, val pairingId: ByteArray) : OpenResult()

    /** Decrypted, parsed and verified, but ignored (a future type or [newer] format version): consume n, do nothing else. */
    data class Ignored(val fromId: String, val n: Long, val pairingId: ByteArray, val newer: Boolean = false) : OpenResult()
}

class MessageTooLargeException : Exception("message over the wire cap")

/** Inner message build and parse (catalog Inner message). */
object InnerMessage {
    val BUCKETS = intArrayOf(512, 1024, 2048, 3800)
    private const val HEADER = 30 + 8 + 1
    private const val SIG = 64
    private const val HPKE_OVERHEAD = 65 + 16

    /** Max raw bytes that encode to at most [chars] b64url chars. */
    fun bytesForChars(chars: Int): Int = chars * 3 / 4

    /** Where [jsonOf] gets a fresh message id; tests may set a fixed one. */
    @Volatile internal var newMsgId: () -> String = { MessageBody.newId() }

    /** {"v":1,"n","id","show" (content only), type key}; [id]: the message id, else a fresh one. */
    fun jsonOf(n: Long, body: MessageBody, id: String = body.msgId ?: newMsgId()): String {
        require(n in 1..MAX_COUNTER)
        val show = if (body.isControl) "" else ",\"show\":true"
        return "{\"v\":1,\"n\":$n,\"id\":${StrictJson.quote(id)}$show,\"${body.key}\":${body.valueJson()}}"
    }

    /**
     * Splits [ids] over as few del messages as needed. Each candidate is measured exactly as [build] seals it:
     * the deflated JSON (with the longest n) must fit the largest bucket with [DEL_MARGIN] bytes spare, which seals to [SizeCap.WIRE_CAP] chars,
     * and the JSON must stay within the receiver's inflate cap.
     */
    fun delChunks(ids: List<String>): List<List<String>> {
        val out = ArrayList<List<String>>()
        var cur = ArrayList<String>()
        for (id in ids) {
            if (cur.isNotEmpty() && !delFits(cur + id)) { out.add(cur); cur = ArrayList() }
            cur.add(id)
        }
        if (cur.isNotEmpty()) out.add(cur)
        return out
    }

    /** Bytes a del keeps spare under the bucket: the sent id is another random id and can deflate a few bytes larger. */
    const val DEL_MARGIN = 8

    /** True when a del naming [ids] seals within the wire cap with [DEL_MARGIN] bytes spare (measured with a fresh id of the sent length). */
    fun delFits(ids: List<String>): Boolean {
        val json = jsonOf(MAX_COUNTER, MessageBody.Del(ids)).toByteArray(Charsets.UTF_8)
        if (json.size > SizeCap.INFLATE_CAP) return false // the receiver's inflate cap
        return paddedBodySize(HEADER + 2 + DeflateRaw.deflate(json).size + DEL_MARGIN) != null
    }

    /** Signed string for an inner message: "PA-MSG1\n" + recipient id + "\n" + body bytes. */
    fun signedBytes(recipientId: String, body: ByteArray): ByteArray = ascii("PA-MSG1\n$recipientId\n") + body

    /**
     * Builds the padded plaintext body (everything after sig). [keys] is the sender's
     * sign_pub || enc_pub for approve messages, else null.
     */
    fun buildBody(fromId: ByteArray, pairingId: ByteArray, n: Long, body: MessageBody, keys: ByteArray?): ByteArray {
        require((body is MessageBody.Approve) == (keys != null))
        val deflated = DeflateRaw.deflate(jsonOf(n, body).toByteArray(Charsets.UTF_8))
        return buildBodyFromDeflated(fromId, pairingId, deflated, keys, if (body is MessageBody.Approve) 1024 else 512)
    }

    /** Body with given deflated bytes, zero padded to the smallest bucket >= [minBucket]. */
    fun buildBodyFromDeflated(fromId: ByteArray, pairingId: ByteArray, deflated: ByteArray, keys: ByteArray?, minBucket: Int): ByteArray {
        require(fromId.size == Ids.ID_BYTES && pairingId.size == 8)
        if (deflated.size > 0xFFFF) throw MessageTooLargeException()
        val unpadded = HEADER + (keys?.size ?: 0) + 2 + deflated.size
        val total = paddedBodySize(unpadded, minBucket) ?: throw MessageTooLargeException()
        val out = ByteBuffer.allocate(total)
        out.put(fromId).put(pairingId)
        if (keys != null) { require(keys.size == 130); out.put(1).put(keys) } else out.put(0)
        out.putShort(deflated.size.toShort()).put(deflated)
        return out.array() // remaining bytes stay zero (the pad)
    }

    /** Smallest bucket (chars) >= [minBucket] that holds a body of [bodyLen] bytes, or null. */
    fun bucketFor(bodyLen: Int, minBucket: Int = 512): Int? =
        BUCKETS.filter { it >= minBucket }.firstOrNull { bytesForChars(it) - HPKE_OVERHEAD - SIG >= bodyLen }

    fun paddedBodySize(bodyLen: Int, minBucket: Int = 512): Int? =
        bucketFor(bodyLen, minBucket)?.let { bytesForChars(it) - HPKE_OVERHEAD - SIG }

    /** Full build: body, pad, sign, prepend sig, HPKE seal; returns the b64url message. */
    fun build(
        keys: KeyOps, fromId: ByteArray, recipientId: String, recipientEncPub: ByteArray,
        pairingId: ByteArray, n: Long, body: MessageBody, ephemeral: KeyPair? = null,
    ): String {
        val embedded = if (body is MessageBody.Approve) keys.signPub + keys.encPub else null
        val plainBody = buildBody(fromId, pairingId, n, body, embedded)
        val sig = keys.sign(signedBytes(recipientId, plainBody))
        val pt = sig + plainBody
        val hpke = Hpke()
        val sealed = if (ephemeral != null) hpke.seal(recipientEncPub, Hpke.INFO_MSG, ascii(recipientId), pt, ephemeral)
        else hpke.seal(recipientEncPub, Hpke.INFO_MSG, ascii(recipientId), pt)
        val wire = B64url.encode(sealed)
        if (wire.length > SizeCap.WIRE_CAP) throw MessageTooLargeException()
        return wire
    }

    /** Receive pipeline steps 1-5 (section 4): decrypt, id checks, verify, pairing id, padding, inflate, JSON. */
    fun open(wire: String, own: KeyOps, ownId: String, ownAccount: ByteArray, lookup: (String) -> PinnedKeys?): OpenResult {
        if (wire.length > SizeCap.WIRE_CAP) return OpenResult.Fail(FailReason.LENGTH)
        val raw = B64url.decodeOrNull(wire) ?: return OpenResult.Fail(FailReason.DECODE)
        val pt = try {
            Hpke().open(raw, own, Hpke.INFO_MSG, ascii(ownId))
        } catch (e: CryptoException) {
            return OpenResult.Fail(FailReason.DECRYPT)
        }
        if (pt.size < SIG + HEADER + 2) return OpenResult.Fail(FailReason.LENGTH)
        val sig = pt.copyOf(SIG)
        val body = pt.copyOfRange(SIG, pt.size)
        val from = body.copyOf(Ids.ID_BYTES)
        val fromId = B64url.encode(from)
        if (!Ids.hasAccount(from, ownAccount)) return OpenResult.Fail(FailReason.ID)
        val pairingId = body.copyOfRange(30, 38)
        val flag = body[38].toInt()
        val pin: PinnedKeys
        var off = HEADER
        when (flag) {
            1 -> {
                if (body.size < HEADER + 130 + 2) return OpenResult.Fail(FailReason.LENGTH)
                val sp = body.copyOfRange(HEADER, HEADER + 65)
                val ep = body.copyOfRange(HEADER + 65, HEADER + 130)
                if (!Ids.idMatchesKeys(from, ownAccount, sp, ep)) return OpenResult.Fail(FailReason.ID)
                pin = lookup(fromId) ?: return OpenResult.Fail(FailReason.NOT_PINNED)
                if (!pin.signPub.contentEquals(sp) || !pin.encPub.contentEquals(ep)) return OpenResult.Fail(FailReason.KEYS_CHANGED)
                off += 130
            }
            0 -> pin = lookup(fromId) ?: return OpenResult.UnknownSender(fromId)
            else -> return OpenResult.Fail(FailReason.TYPE)
        }
        if (!P256.verify(pin.signPub, signedBytes(ownId, body), sig)) return OpenResult.Fail(FailReason.SIGNATURE)
        if (!pin.pairingId.contentEquals(pairingId)) return OpenResult.Fail(FailReason.PAIRING_ID, fromId)
        val len = ((body[off].toInt() and 0xFF) shl 8) or (body[off + 1].toInt() and 0xFF)
        off += 2
        if (off + len > body.size) return OpenResult.Fail(FailReason.PADDING)
        for (k in off + len until body.size) if (body[k] != 0.toByte()) return OpenResult.Fail(FailReason.PADDING)
        val json = DeflateRaw.inflate(body.copyOfRange(off, off + len)) ?: return OpenResult.Fail(FailReason.INFLATE)
        val parsed = parseJsonOrUnknown(json) ?: return OpenResult.Fail(FailReason.JSON)
        val (n, mb) = parsed
        if (mb == null) return if (flag == 1) OpenResult.Fail(FailReason.TYPE) else OpenResult.Ignored(fromId, n, pairingId, parsed.newer)
        if ((flag == 1) != (mb is MessageBody.Approve)) return OpenResult.Fail(FailReason.TYPE)
        return OpenResult.Ok(fromId, n, mb, pairingId)
    }

    fun utf8(bytes: ByteArray): String? = try {
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes)).toString()
    } catch (e: CharacterCodingException) {
        null
    }

    /** Known type keys; the message type is the first of these present. */
    private val TYPE_ORDER = listOf("url", "text", "tel", "file", "approve", "deny", "remove", "rename", "delete", "logout", "login", "del")

    /** A parsed inner message: [body] null is ignored; [newer]: its format version is above 1. */
    data class Parsed(val n: Long, val body: MessageBody?, val newer: Boolean = false)

    /** {"v", "n": counter, "id", "show", type key}; unknown keys are ignored; an ignored message is null (drop). */
    fun parseJson(bytes: ByteArray): Pair<Long, MessageBody>? {
        val (n, body) = parseJsonOrUnknown(bytes) ?: return null
        return if (body == null) null else n to body
    }

    /**
     * Like [parseJson], but a valid object that is ignored (no known type key and no "show", or a newer format
     * version without "show") has a null body, not a failure; one marked "show" is [MessageBody.Unknown].
     */
    fun parseJsonOrUnknown(bytes: ByteArray): Parsed? {
        val text = utf8(bytes) ?: return null
        val obj = StrictJson.parseOrNull(text) as? JValue.JObject ?: return null
        // "v", "n", "id", "show" keep their meaning in every format version; "show" marks a history message.
        val version = obj.fields["v"]?.let { counterOf(it) ?: return null } ?: 1L
        val n = counterOf(obj.fields["n"]) ?: return null
        val show = obj.fields["show"] == JValue.JBool(true)
        fun unknown(newer: Boolean): Parsed {
            if (!show) return Parsed(n, null, newer)
            val key = obj.fields.keys.firstOrNull { it != "v" && it != "n" && it != "id" && it != "show" } ?: ""
            return Parsed(n, MessageBody.Unknown(key, idOf(obj), newer).also { it.json = text }, newer)
        }
        if (version > 1) return unknown(newer = true)
        val k = TYPE_ORDER.firstOrNull { it in obj.fields } ?: return unknown(newer = false)
        val v = obj.fields.getValue(k)
        val body: MessageBody = when (k) {
            "url" -> MessageBody.Url((v as? JValue.JString)?.value ?: return null, idOf(obj))
            "text" -> MessageBody.Text((v as? JValue.JString)?.value ?: return null, idOf(obj))
            "tel" -> MessageBody.Tel((v as? JValue.JString)?.value ?: return null, idOf(obj))
            "file" -> MessageBody.File(fileValueOf(v) ?: return null, idOf(obj))
            "approve" -> MessageBody.Approve(nameEntryOf(v) ?: return null)
            "rename" -> MessageBody.Rename(nameEntryOf(v) ?: return null)
            "remove" -> MessageBody.Remove(((v as? JValue.JString)?.value ?: return null).takeIf { Ids.decodeId(it) != null } ?: return null)
            "deny" -> if (isOne(v)) MessageBody.Deny else return null
            "delete" -> if (isOne(v)) MessageBody.Delete else return null
            "logout" -> if (isOne(v)) MessageBody.Logout else return null
            "login" -> if (isOne(v)) MessageBody.Login else return null
            "del" -> MessageBody.Del((v as? JValue.JArray)?.items?.takeIf { it.isNotEmpty() }?.map { e -> ((e as? JValue.JString)?.value ?: return null).takeIf { MessageBody.validId(it) } ?: return null } ?: return null)
            else -> return null
        }
        return Parsed(n, body)
    }

    /** The optional "id" of a url / text / tel / file / unknown; anything but a valid id string is null. */
    private fun idOf(o: JValue.JObject): String? = (o.fields["id"] as? JValue.JString)?.value?.takeIf { MessageBody.validId(it) }

    /** A JSON integer 0 .. 2^53 - 1, else null. */
    private fun uintOf(v: JValue?): Long? {
        if (v !is JValue.JNumber) return null
        val raw = v.raw
        if (raw != "0" && (raw.isEmpty() || raw.length > 16 || raw[0] !in '1'..'9' || !raw.all { it in '0'..'9' })) return null
        return raw.toLong().takeIf { it <= MAX_COUNTER }
    }

    /** 43 chars of b64url holding 32 bytes. */
    private fun b64x32(v: JValue?): String? = (v as? JValue.JString)?.value?.takeIf { it.length == 43 && com.pusharmor.crypto.B64url.decodeExact(it, 32) != null }

    /** The file object; unknown fields are ignored; null when a field is missing or malformed. */
    fun fileValueOf(v: JValue?): FileValue? {
        val o = v as? JValue.JObject ?: return null
        val url = (o.fields["url"] as? JValue.JString)?.value?.takeIf { SizeCap.utf8Size(it) <= SizeCap.RECEIVE_MAX_BYTES } ?: return null
        val name = (o.fields["name"] as? JValue.JString)?.value?.takeIf { SizeCap.utf8Size(it) <= SizeCap.RECEIVE_MAX_BYTES } ?: return null
        val expires = uintOf(o.fields["expires"]) ?: return null
        val size = uintOf(o.fields["size"]) ?: return null
        val key = b64x32(o.fields["key"]) ?: return null
        val sha256 = b64x32(o.fields["sha256"]) ?: return null
        return FileValue(url, expires, key, name, size, sha256)
    }

    private fun isOne(v: JValue) = v is JValue.JNumber && v.raw == "1"

    fun nameEntryOf(v: JValue?): NameEntryClear? {
        val o = v as? JValue.JObject ?: return null // unknown extra keys are ignored
        val name = (o.fields["name"] as? JValue.JString)?.value ?: return null
        val n = counterOf(o.fields["n"]) ?: return null
        val s = (o.fields["s"] as? JValue.JString)?.value ?: return null
        return NameEntryClear(name, n, s)
    }
}
