package com.pusharmor.protocol.engine

import com.pusharmor.crypto.B64url
import com.pusharmor.crypto.KeyOps
import com.pusharmor.protocol.PairKind
import com.pusharmor.protocol.PairRole
import com.pusharmor.protocol.PairState
import com.pusharmor.protocol.Peer
import com.pusharmor.protocol.ReplayWindow

/** This device: keys, own id and account prefix. */
class Identity(val keys: KeyOps, val id: String) {
    val idRaw: ByteArray = B64url.decode(id)
    val account: ByteArray = idRaw.copyOf(9)
}

/** One pairing entry (Room table "pairing"). Times in ms. */
data class PairingRow(
    val peerId: String,
    val role: PairRole,
    val state: PairState,
    /** Own r (r_N on N, r_X on X); zeroed and dropped when the entry ends. */
    val r: ByteArray,
    /** N: own c_N; X: the received c_N. */
    val cN: ByteArray?,
    /** Keys this pairing pinned (after reply on N, after open on X). */
    val peerSignPub: ByteArray? = null,
    val peerEncPub: ByteArray? = null,
    /** r of the other side, kept until the entry ends (for an identical open). */
    val peerR: ByteArray? = null,
    val startedAt: Long,
    val pendingKind: PairKind? = null,
    val pendingMessage: String? = null,
    /** Earliest time for the pending send (429 retry_after floor). */
    val notBefore: Long = 0,
    /** X: the reply is authorized (counted automatic reply or a [Reply] tap); never cleared. */
    val authorized: Boolean = false,
    val fingerprint: String? = null,
    val lastSendAt: Long = 0,
    val lastResult: String? = null,
    /** Start of the current no-reply window (a [Reply] tap, an automatic reply, a Try again tap); null: [startedAt]. */
    val waitFrom: Long? = null,
)

enum class Direction { SENT, RECEIVED }

/** History row: a message (url / text / tel) or an event. */
data class HistoryRow(
    val id: Long = 0,
    val direction: Direction,
    val peerId: String?,
    /**
     * "url" | "text" | "tel" for messages, or [UNKNOWN] (content: the raw type key) for a message of a type this
     * version does not know; "denied" | "logged_out" | "logged_in" | "unreadable" | "invalid" for events.
     */
    val type: String,
    val content: String? = null,
    val n: Long? = null,
    val pairingId: ByteArray? = null,
    val at: Long,
    val read: Boolean = false,
    /** Sent items: per-peer results. */
    val results: Map<String, String> = emptyMap(),
    /** Merged event count. */
    val count: Int = 1,
    /** Message id of a url / text / tel (sent or received); null on old messages and events. */
    val msgId: String? = null,
    /**
     * [UNKNOWN] rows: the full decrypted message JSON, read again after an app update. A received [FILE] row made from
     * one keeps it: that file never downloads by itself. Null on old rows and other types.
     */
    val json: String? = null,
) {
    companion object {
        /** Row type of a received message whose type this version does not know. */
        const val UNKNOWN = "unknown"
        /** A file message; content: the file JSON. */
        const val FILE = "file"
    }
}

/** Storage the engines need (Room in the app, in memory in tests). */
interface LocalStore {
    /** Runs [block] in one transaction (atomic for every process of the app). */
    fun <T> tx(block: () -> T): T

    fun peer(id: String): Peer?
    fun peers(): List<Peer>
    /** Writes [p] but never changes last_n of an existing row (use [resetCounter]). */
    fun putPeer(p: Peer)
    fun deletePeer(id: String)

    /** Reserves n = last_n + 1 for [peerId] and persists it in one committed atomic increment. */
    fun reserveCounter(peerId: String): Long

    /** Sets last_n to 0 (pin and unpin only). */
    fun resetCounter(peerId: String)

    fun window(peerId: String): ReplayWindow?
    fun putWindow(peerId: String, pairingId: ByteArray, w: ReplayWindow)
    fun deleteWindow(peerId: String)

    fun pairing(peerId: String): PairingRow?
    fun pairings(): List<PairingRow>
    fun putPairing(r: PairingRow)
    /** Sets started_at to [now] only where it is ahead of [now]; no other column changes. */
    fun clampPairingStart(peerId: String, now: Long)
    fun deletePairing(peerId: String)

    /** Automatic pair reply timestamps (unix s), rolling 24 h cap. */
    fun capTimestamps(): List<Long>
    fun addCapTimestamp(t: Long)

    fun allowSet(): Set<String>
    fun replaceAllowSet(ids: Collection<String>)
    fun addAllow(id: String)
    fun removeAllow(id: String)

    fun historyIdFor(peerId: String, pairingId: ByteArray, n: Long): Long?
    fun insertHistory(row: HistoryRow): Long

    /** [HistoryRow.UNKNOWN] rows that kept their message JSON. */
    fun unknownHistoryWithJson(): List<HistoryRow>

    /** Rewrites type, content, message id and JSON of the History row [row].id; its other columns stay as they are. */
    fun replaceHistory(row: HistoryRow)

    /** Deletes the History rows (in or out) whose message id is in [msgIds]; returns their row ids. */
    fun deleteHistoryByMsgIds(msgIds: List<String>): List<Long>

    /** Own peer name (1..32 printable ASCII). */
    fun ownName(): String
}

/** User-visible side effects the engines ask for. The app maps them to notifications, toasts and WorkManager. */
interface Effects {
    fun schedulePairSend(peerId: String, replace: Boolean) {}
    fun reconcileSoon() {}
    fun fetchPeersSoon() {}
    fun peerChannelCreate(peerId: String) {}
    fun peerChannelDelete(peerId: String) {}
    fun peerChannelRename(peerId: String) {}

    /** Pairing notices under the notification id from pk. */
    fun pairNotice(peerId: String, pk: String, kind: PairNoticeKind, fingerprint: String? = null) {}
    fun cancelPairNotice(pk: String) {}
    /** A pairing failed because the other device's name could not be read. */
    fun pairNameUnreadable(peerId: String) {}

    /** Generic "could not read" (FCM only, the app decides). */
    fun couldNotRead() {}
    fun invalidMessage() {}

    /** A device sent a message in a newer format version: the app UI says once to update (a persisted mark). */
    fun newerVersionSeen() {}

    fun showContent(historyId: Long, peerId: String, content: com.pusharmor.protocol.ShownContent) {}
    fun rePresent(historyId: Long) {}
    /** A received file: notify (unless already past expires) and queue its download per the auto-download rules. */
    fun showFile(historyId: Long, peerId: String, file: com.pusharmor.protocol.FileValue) {}
    fun approvedNotice(peerId: String, name: String?) {}
    fun renamedNotice(oldName: String?, newName: String) {}
    fun peerListChanged() {}
    fun deniedNotice(peerId: String) {}
    fun logoutNotice(peerId: String, loggedOut: Boolean) {}
    fun selfRemoved(deleted: Boolean) {}

    /** Sync deletions from [peerId]: cancel the notifications of [historyIds]; [count] rows removed here. */
    fun historyDeleted(peerId: String, historyIds: List<Long>, count: Int) {}
}

enum class PairNoticeKind { COMMIT, COMPARE, READY, IN_PROGRESS, PAIR_AGAIN }
