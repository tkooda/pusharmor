package com.pusharmor.protocol.engine

import com.pusharmor.crypto.B64url
import com.pusharmor.protocol.ContentType
import com.pusharmor.protocol.Effect
import com.pusharmor.protocol.Inbound
import com.pusharmor.protocol.InnerMessage
import com.pusharmor.protocol.MessageBody
import com.pusharmor.protocol.NameEntry
import com.pusharmor.protocol.OpenResult
import com.pusharmor.protocol.Peer
import com.pusharmor.protocol.PeerList
import com.pusharmor.protocol.PinnedKeys
import com.pusharmor.protocol.Receive
import com.pusharmor.protocol.ReceivePipeline
import com.pusharmor.protocol.ReplayWindow
import com.pusharmor.protocol.allSet

/** Builds inner messages for pinned peers; reserves the counter BEFORE encrypt. */
class Outbox(private val store: LocalStore, private val me: Identity) {
    class Built(val message: String, val n: Long, val nameEntry: String? = null)

    /** [nameFor]: builds the body that carries a name entry with the same n (approve / rename). */
    fun build(peer: Peer, body: (n: Long) -> MessageBody): Built {
        val encPub = B64url.decode(peer.encPub ?: error("not pinned"))
        val pid = peer.pairingId ?: error("not pinned")
        val n = store.reserveCounter(peer.id) // committed before any encrypt or network call
        val b = body(n)
        val msg = InnerMessage.build(me.keys, me.idRaw, peer.id, encPub, pid, n, b)
        val entry = (b as? MessageBody.Approve)?.entry ?: (b as? MessageBody.Rename)?.entry
        return Built(msg, n, entry?.let { NameEntry.seal(it, peer.id, encPub) })
    }

    fun nameEntry(peer: Peer, n: Long) =
        NameEntry.buildClear(me.keys, me.id, peer.id, peer.pairingId!!, n, store.ownName())

    fun approve(peer: Peer): Built = build(peer) { n -> MessageBody.Approve(nameEntry(peer, n)) }

    fun rename(peer: Peer): Built = build(peer) { n -> MessageBody.Rename(nameEntry(peer, n)) }

    fun simple(peer: Peer, body: MessageBody): Built = build(peer) { body }
}

/** 401 "clock skew": the Worker relayed nothing; rebuild (new n) and retry once; a second one stops. */
object ClockSkew {
    const val CLOCK_OFF = "This device's clock is off by more than 5 minutes."

    fun <B, T> run(build: () -> B, call: (B) -> ApiResult<T>): ApiResult<T> {
        val first = call(build())
        if (!first.isClockSkew) return first
        return call(build()) // a second clock skew is returned as is; the UI shows CLOCK_OFF
    }
}

/**
 * Rename call: the relay server takes at most [DeleteSync.MAX_TARGETS] names and messages per call and the calls are
 * independent, so [names] and [messages] go in chunks of that size. Returns the first failed reply, else every reply word.
 */
fun Api.renameChunked(names: Map<String, String>, messages: Map<String, String>): ApiResult<Map<String, String>> {
    if (messages.size <= DeleteSync.MAX_TARGETS) return rename(names, messages)
    val words = LinkedHashMap<String, String>()
    for (ids in messages.keys.chunked(DeleteSync.MAX_TARGETS)) {
        when (val r = rename(names.filterKeys { it in ids }, messages.filterKeys { it in ids })) {
            is ApiResult.Ok -> words.putAll(r.value)
            else -> return r
        }
    }
    return ApiResult.Ok(words)
}

/**
 * Send call: at most [DeleteSync.MAX_TARGETS] messages per call. A failed first call returns its reply; after a call
 * that went through, the devices of a failed later call get "failed".
 */
fun Api.sendChunked(messages: Map<String, String>): ApiResult<Map<String, String>> {
    if (messages.size <= DeleteSync.MAX_TARGETS) return send(messages)
    val words = LinkedHashMap<String, String>()
    for (ids in messages.keys.chunked(DeleteSync.MAX_TARGETS)) {
        when (val r = send(messages.filterKeys { it in ids })) {
            is ApiResult.Ok -> words.putAll(r.value)
            else -> if (words.isEmpty()) return r else ids.forEach { words[it] = "failed" }
        }
    }
    return ApiResult.Ok(words)
}

/** Send of url / text / tel to recipients (section 4 send pipeline). */
class SendFlow(private val store: LocalStore, me: Identity, private val api: Api, private val effects: Effects) {
    private val outbox = Outbox(store, me)

    /** [historyId] is the new History row of an accepted send. */
    class Outcome(val results: Map<String, String>, val total: Int, val error: ApiResult<*>? = null, val historyId: Long? = null) {
        val sent: Int get() = results.values.count { it == "sent" }
    }

    /** Send progress steps, in percent: the message is encrypted, the relay server is connected, the request is sent, the reply is in. */
    object Step { const val ENCRYPTED = 25; const val CONNECTED = 50; const val SENT = 75; const val DONE = 100 }

    fun send(recipientIds: List<String>, type: ContentType, value: String, now: Long, onStep: (Int) -> Unit = {}): Outcome {
        val total = allSet(store.peers()).size
        val peers = recipientIds.mapNotNull { store.peer(it) }.filter { it.pinned }
        val body = MessageBody.content(type, value, MessageBody.newId())
        val r = ClockSkew.run({ peers.associate { it.id to outbox.simple(it, body).message }.also { onStep(Step.ENCRYPTED) } }) { api.sendChunked(it) }
        return when (r) {
            is ApiResult.Ok -> {
                val id = store.insertHistory(HistoryRow(direction = Direction.SENT, peerId = null, type = type.key, content = value, at = now, read = true, results = r.value, msgId = body.msgId))
                handleResults(r.value)
                Outcome(r.value, total, historyId = id)
            }
            else -> Outcome(emptyMap(), total, r)
        }
    }

    /** Sends a file message for a file already uploaded; the History row holds the file JSON. */
    fun sendFile(recipientIds: List<String>, file: com.pusharmor.protocol.FileValue, now: Long, onStep: (Int) -> Unit = {}): Outcome {
        val total = allSet(store.peers()).size
        val peers = recipientIds.mapNotNull { store.peer(it) }.filter { it.pinned }
        val body = MessageBody.File(file, MessageBody.newId())
        val r = ClockSkew.run({ peers.associate { it.id to outbox.simple(it, body).message }.also { onStep(Step.ENCRYPTED) } }) { api.sendChunked(it) }
        return when (r) {
            is ApiResult.Ok -> {
                val id = store.insertHistory(HistoryRow(direction = Direction.SENT, peerId = null, type = HistoryRow.FILE, content = file.toJson(), at = now, read = true, results = r.value, msgId = body.msgId))
                handleResults(r.value)
                Outcome(r.value, total, historyId = id)
            }
            else -> Outcome(emptyMap(), total, r)
        }
    }

    /**
     * "unapproved", "unknown", "gone", "logged out", "not listening" -> coalesced GET /peers;
     * "logged out" also sets peers.logged_out, "not listening" clears peers.listening.
     */
    fun handleResults(results: Map<String, String>) {
        var fetch = false
        for ((id, res) in results) {
            if (res in setOf("unapproved", "unknown", "gone", "logged out", "not listening")) fetch = true
            if (res == "logged out") store.peer(id)?.let { store.putPeer(it.copy(loggedOut = true)) }
            if (res == "not listening") store.peer(id)?.let { store.putPeer(it.copy(listening = false)) }
        }
        if (fetch) effects.fetchPeersSoon()
    }
}

/**
 * Sync deletions: del to the other own devices, sent before the local delete. A push a device did not take
 * ("failed:" reply word) is sent again to that device only, after each of [retryMs].
 */
class DeleteSync(private val store: LocalStore, me: Identity, private val api: Api, private val retryMs: LongArray = longArrayOf(), private val sleep: (Long) -> Unit = { Thread.sleep(it) }) {
    private val outbox = Outbox(store, me)

    /** Other approved own devices that keep a History (not the command line). */
    fun targets(): List<Peer> = store.peers().filter(::isTarget)

    /**
     * What a del send did: [failed] the first /v1/send that got no 2xx reply (the rows of its ids stay here),
     * [missed] devices whose reply word was still not "sent" after the retries (id to word), [accepted] the
     * device ids whose push service took the del of each message id.
     */
    class Result(val failed: ApiResult<*>?, val missed: Map<String, String>, val accepted: Map<String, Set<String>> = emptyMap())

    /** Del progress: [done] of [total] del calls finished; [attempt] is 2 or 3 while a retry runs, else 1. */
    fun interface Progress { fun step(done: Int, total: Int, attempt: Int) }

    /**
     * Sends del for the message ids of [rows] to every target when [sync] is on; null when nothing needed sending.
     * Every call is made, even after one failed; [onAccepted] gets the ids of each del the relay server took, before any retry.
     */
    fun send(rows: List<HistoryRow>, sync: Boolean, onAccepted: (List<String>) -> Unit = {}): Result? {
        if (!sync) return null
        val all = targets().map { it.id }.toSet()
        return sendTo(rows.mapNotNull { it.msgId }.associateWith { all }, onAccepted)
    }

    /**
     * Sends del for each message id to the device ids given for it that are still targets; null when nothing
     * needed sending. Message ids with the same devices share their del messages.
     */
    fun sendTo(want: Map<String, Set<String>>, onAccepted: (List<String>) -> Unit = {}, progress: Progress? = null): Result? {
        val byId = targets().associateBy { it.id }
        val jobs = want.entries.groupBy({ it.value.filter { id -> id in byId }.toSortedSet() }, { it.key })
            .filterKeys { it.isNotEmpty() }
            .flatMap { (ids, msgIds) -> InnerMessage.delChunks(msgIds).map { it to ids.map { id -> byId.getValue(id) } } }
        if (jobs.isEmpty()) return null
        var failed: ApiResult<*>? = null
        val words = LinkedHashMap<Pair<Int, Peer>, String>() // (del, device) not "sent"
        val accepted = LinkedHashMap<String, MutableSet<String>>()
        fun call(i: Int, to: List<Peer>, retry: Boolean = false): Boolean {
            val b = MessageBody.Del(jobs[i].first)
            var ok = true
            for (batch in to.chunked(MAX_TARGETS)) {
                val r = ClockSkew.run({ batch.associate { it.id to outbox.simple(it, b).message } }) { api.send(it) }
                if (r is ApiResult.Ok) batch.forEach { p -> r.value[p.id]?.let { w ->
                    if (w == "sent") { words.remove(i to p); jobs[i].first.forEach { m -> accepted.getOrPut(m) { LinkedHashSet() }.add(p.id) } }
                    else words[i to p] = w
                } }
                else { if (!retry && failed == null) failed = r; ok = false }
            }
            return ok
        }
        progress?.step(0, jobs.size, 1)
        for (i in jobs.indices) {
            if (call(i, jobs[i].second)) onAccepted(jobs[i].first)
            progress?.step(i + 1, jobs.size, 1)
        }
        for ((k, wait) in retryMs.withIndex()) {
            val again = words.filterValues { it.startsWith("failed:") }.keys.groupBy({ it.first }, { it.second })
            if (again.isEmpty()) break
            progress?.step(jobs.size, jobs.size, k + 2)
            sleep(wait)
            for ((i, to) in again) call(i, to, retry = true)
        }
        val missed = LinkedHashMap<String, String>()
        for ((k, w) in words) missed.putIfAbsent(k.second.id, w)
        return Result(failed, missed, accepted)
    }

    companion object {
        /** The relay server takes at most this many messages per /v1/send. */
        const val MAX_TARGETS = 24

        /** An other approved own device that keeps a History (not the command line). */
        fun isTarget(p: Peer): Boolean = p.pinned && p.approved && p.approvesMe && !p.loggedOut && !p.removed && !p.missing && p.platform != "cli"
    }
}

/** Allow reconcile: withdraw every id of the allow set that has no pin here. */
class AllowReconcile(private val store: LocalStore, private val api: Api, private val onSelfRemoved: () -> Unit) {
    /** Returns false when the run stopped on 401 "unknown peer" (self-removed path taken). */
    fun run(): Boolean {
        for (id in store.allowSet()) {
            if (store.peer(id)?.pinned == true) continue // never withdraw a pinned id
            when (val r = api.withdraw(id)) {
                is ApiResult.Ok -> store.removeAllow(id)
                is ApiResult.Http -> when {
                    r.isUnknownPeer -> { onSelfRemoved(); return false }
                    r.status == 400 -> store.removeAllow(id)
                    else -> Unit // 429, 5xx, other 401: keep, the next run retries
                }
                ApiResult.Network -> Unit
            }
        }
        return true
    }

    /**
     * Runs [call]; on 400 "messages missing" adds the named ids to the allow set, reconciles,
     * and retries the call once ([call] rebuilds its m from the current allow set).
     */
    fun <T> withMissingRetry(call: () -> ApiResult<T>): ApiResult<T> {
        val r = call()
        if (!r.isMessagesMissing) return r
        (r as ApiResult.Http).ids.forEach { store.addAllow(it) }
        if (!run()) return r
        return call()
    }
}

/** Approve, deny and the re-fetch while waiting (catalog Approvals). */
class ApproveFlow(
    private val store: LocalStore,
    private val me: Identity,
    private val api: Api,
    private val effects: Effects,
) {
    private val outbox = Outbox(store, me)

    /** One Approve tap. Returns the API result for the UI (429 countdown, results). */
    fun approve(peerId: String): ApiResult<ApproveReply> {
        val peer = store.peer(peerId) ?: return ApiResult.Http(400, "bad request")
        if (!peer.pinned) return ApiResult.Http(400, "bad request")
        store.addAllow(peerId) // BEFORE the POST
        val r = ClockSkew.run({ buildApprove(peerId) }) { body -> api.approve(peerId, body) }
        return applyApproveResult(peerId, r)
    }

    private fun buildApprove(peerId: String): ByteArray {
        val peer = store.peer(peerId)!!
        val built = outbox.approve(peer)
        val body = Api.approveBody(built.message, built.nameEntry!!)
        store.tx {
            store.peer(peerId)?.let {
                store.putPeer(it.copy(approved = true, deniedByMe = false, storedApprove = String(body, Charsets.UTF_8), storedApproveName = store.ownName()))
            }
        }
        return body
    }

    private fun applyApproveResult(peerId: String, r: ApiResult<ApproveReply>): ApiResult<ApproveReply> {
        if (r is ApiResult.Ok) {
            store.tx { store.peer(peerId)?.let { store.putPeer(it.copy(lastApproveResult = r.value.result)) } }
            if (r.value.result == "denied") store.peer(peerId)?.let { store.putPeer(it.copy(declined = true)) }
            r.value.c?.let { verifyReturned(peerId, it) }
            // X's approve may have verified earlier (kept while unruled): the entry ends now.
            store.tx {
                val p = store.peer(peerId)
                if (p != null && p.approved && p.approveVerified) store.pairing(peerId)?.let { it.r.fill(0); store.deletePairing(peerId) }
            }
        }
        return r
    }

    /**
     * Re-fetch while "Waiting for $X": re-send the SAME stored bytes; after a rename build a
     * fresh approve. Errors are silent. Returns the outcome for the timeout rule.
     */
    fun refetch(peerId: String): com.pusharmor.protocol.PairDecide.Resend {
        val peer = store.peer(peerId) ?: return com.pusharmor.protocol.PairDecide.Resend.OK_OTHER
        val stored = peer.storedApprove
        val r = if (stored == null || peer.storedApproveName != store.ownName()) {
            ClockSkew.run({ buildApprove(peerId) }) { api.approve(peerId, it) }
        } else {
            api.approve(peerId, stored.toByteArray(Charsets.UTF_8))
        }
        if (r is ApiResult.Ok) applyApproveResult(peerId, r)
        return when {
            r is ApiResult.Ok -> if (store.peer(peerId)?.approveVerified == true) com.pusharmor.protocol.PairDecide.Resend.OK_C_VERIFIED
            else com.pusharmor.protocol.PairDecide.Resend.OK_OTHER
            r.isLoggedOut -> com.pusharmor.protocol.PairDecide.Resend.LOGGED_OUT
            r is ApiResult.Http && r.status == 429 -> com.pusharmor.protocol.PairDecide.Resend.RATE_LIMITED
            r is ApiResult.Http && r.status >= 500 -> com.pusharmor.protocol.PairDecide.Resend.SERVER_ERROR
            r is ApiResult.Http -> com.pusharmor.protocol.PairDecide.Resend.OK_OTHER
            else -> com.pusharmor.protocol.PairDecide.Resend.OFFLINE
        }
    }

    /** A returned "c": verified exactly like a received approve, but silent (no notice, no event). */
    fun verifyReturned(peerId: String, c: String) {
        val opened = InnerMessage.open(c, me.keys, me.id, me.account) { id ->
            store.peer(id)?.takeIf { it.pinned && it.id == peerId }?.let { PinnedKeys(B64url.decode(it.signPub!!), B64url.decode(it.encPub!!), it.pairingId!!) }
        }
        if (opened !is OpenResult.Ok || opened.fromId != peerId || opened.body !is MessageBody.Approve) return
        store.tx {
            val peer = store.peer(peerId) ?: return@tx
            val window = store.window(peerId) ?: return@tx
            val d = Receive.decide(opened, peer, window, me.id) { null }
            if (d !is Inbound.Accepted) return@tx // seen n: silent no-op
            val e = d.effect as? Effect.Approve ?: return@tx
            store.putWindow(peerId, d.pairingId, d.window)
            markApproveVerified(store, peer, e)
        }
    }

    /** Deny tap (pinned row): a deny message; for an unpinned row see RETURN LIST (zero pairing id). */
    fun deny(peerId: String): ApiResult<ApproveReply> {
        val peer = store.peer(peerId) ?: return ApiResult.Http(400, "bad request")
        val r = ClockSkew.run({ denyMessage(peer) }) { api.deny(peerId, it) }
        if (r is ApiResult.Ok || (r is ApiResult.Http && r.status == 400)) {
            store.tx {
                store.peer(peerId)?.let { store.putPeer(it.copy(deniedByMe = true, approved = false, lastApproveResult = (r as? ApiResult.Ok)?.value?.result)) }
                store.pairing(peerId)?.let { it.r.fill(0); store.deletePairing(peerId) }
            }
        }
        return r
    }

    private fun denyMessage(peer: Peer): String {
        if (peer.pinned) return outbox.simple(peer, MessageBody.Deny).message
        // Unpinned row: no pairing id exists; the Worker relays a deny only when X's allow has
        // me, which needs a pairing. Sealed to the listed key with a zero pairing id.
        val enc = B64url.decode(peer.listEncPub ?: error("no key"))
        return InnerMessage.build(me.keys, me.idRaw, peer.id, enc, ByteArray(8), 1, MessageBody.Deny)
    }

    companion object {
        /** X's approve verified: "approves me", name (highest n wins); the entry ends once I approved too. */
        fun markApproveVerified(store: LocalStore, peer: Peer, e: Effect.Approve) {
            var p = peer.copy(approveVerified = true, listAfterVerify = false, missing = false)
            if (e.storeName && e.name != null) p = p.copy(name = e.name, nameN = e.nameN)
            store.putPeer(p)
            if (p.approved) store.pairing(p.id)?.let { it.r.fill(0); store.deletePairing(p.id) }
        }
    }
}

/** Applies a received push (section 4 receive pipeline) and asks for its notices. */
class ReceiveEngine(
    private val store: LocalStore,
    private val me: Identity,
    private val effects: Effects,
) {
    /** Lookup, decide and apply run in ONE transaction; notices run after it commits. */
    fun onMessage(wire: String, now: Long): Inbound {
        var after: (() -> Unit)? = null
        val inbound = store.tx {
            val inbound = ReceivePipeline.run(wire, me.keys, me.id, me.account, store::peer, store::window, store::historyIdFor)
            when (inbound) {
                is Inbound.Unreadable -> {
                    val id = inbound.peerId
                    if (id != null && inbound.badName && store.peer(id)?.let { it.pinned && !it.approveVerified } == true) {
                        // An approve whose name does not verify while the pairing is still open: the pairing fails here.
                        store.pairing(id)?.let { it.r.fill(0); store.deletePairing(id) }
                        PairingEngine.dropPin(store, id)
                        store.peer(id)?.let { store.putPeer(it.copy(note = PairingEngine.NAME_UNREADABLE, pairAgain = false)) }
                        after = { effects.peerChannelDelete(id); effects.reconcileSoon(); effects.pairNameUnreadable(id) }
                    } else {
                        store.insertHistory(HistoryRow(direction = Direction.RECEIVED, peerId = inbound.peerId, type = "unreadable", at = now, read = true))
                        after = { if (inbound.fetch) effects.fetchPeersSoon(); effects.couldNotRead() }
                    }
                }
                is Inbound.Invalid -> {
                    store.insertHistory(HistoryRow(direction = Direction.RECEIVED, peerId = inbound.peerId, type = "invalid", at = now, read = true))
                    after = { effects.invalidMessage() }
                }
                is Inbound.RePresent -> after = { effects.rePresent(inbound.historyId) }
                is Inbound.Duplicate -> after = { rePresentControl(inbound.peerId, inbound.body) }
                is Inbound.Ignored -> inbound.window?.let { store.putWindow(inbound.peerId, inbound.pairingId, it) }
                is Inbound.Accepted -> after = apply(inbound, now)
            }
            inbound
        }
        after?.invoke()
        // a message in a newer format version from an approved peer: the app says once to update
        val newerFrom = (inbound as? Inbound.Ignored)?.takeIf { it.newer }?.peerId
            ?: (inbound as? Inbound.Accepted)?.takeIf { (it.body as? MessageBody.Unknown)?.newer == true }?.peerId
            ?: (inbound as? Inbound.RePresent)?.newerFrom
        if (newerFrom != null && store.peer(newerFrom)?.let { it.approved && !it.deniedByMe } == true) effects.newerVersionSeen()
        return inbound
    }

    /**
     * Fetched remove(B) from GET /peers, opened like a live push but quiet: only a fresh, verified
     * remove naming [targetId] applies; anything else is dropped with no notice and no History row.
     * Runs inside the caller's transaction; returns the notices to post after it commits.
     */
    fun onFetchedRemove(wire: String, targetId: String, now: Long): (() -> Unit)? {
        val inbound = ReceivePipeline.run(wire, me.keys, me.id, me.account, store::peer, store::window, store::historyIdFor)
        if (inbound !is Inbound.Accepted) return null
        val e = inbound.effect
        if (e !is Effect.Remove || e.targetId != targetId) return null
        return apply(inbound, now)
    }

    private fun rePresentControl(peerId: String, body: MessageBody) {
        val peer = store.peer(peerId)
        when (body) {
            is MessageBody.Approve -> effects.approvedNotice(peerId, peer?.name)
            is MessageBody.Rename -> effects.renamedNotice(peer?.name, peer?.name ?: "")
            is MessageBody.Remove, MessageBody.Delete -> effects.peerListChanged()
            MessageBody.Logout -> effects.logoutNotice(peerId, true)
            MessageBody.Login -> effects.logoutNotice(peerId, false)
            MessageBody.Deny -> effects.deniedNotice(peerId)
            else -> Unit
        }
    }

    /** Runs inside the caller's transaction; returns the notices to post after it commits. */
    private fun apply(a: Inbound.Accepted, now: Long): (() -> Unit)? {
        var after: (() -> Unit)? = null
        run {
            store.putWindow(a.peerId, a.pairingId, a.window)
            val peer0 = store.peer(a.peerId) ?: return@run
            val peer = if (peer0.missing) peer0.copy(missing = false) else peer0
            if (peer !== peer0) store.putPeer(peer)
            when (val e = a.effect) {
                is Effect.Show -> {
                    val hid = store.insertHistory(contentRow(a.peerId, a.n, a.pairingId, a.body, e, now)!!)
                    after = { effects.showContent(hid, a.peerId, e.content) }
                }
                is Effect.ShowFile -> {
                    val hid = store.insertHistory(contentRow(a.peerId, a.n, a.pairingId, a.body, e, now)!!)
                    after = { effects.showFile(hid, a.peerId, e.file) }
                }
                is Effect.ShowUnknown -> {
                    // no notification: the row only says to update
                    store.insertHistory(contentRow(a.peerId, a.n, a.pairingId, a.body, e, now)!!)
                }
                is Effect.Drop -> {
                    store.insertHistory(HistoryRow(direction = Direction.RECEIVED, peerId = a.peerId, type = "unreadable", at = now, read = true))
                    after = { effects.couldNotRead() }
                }
                is Effect.Approve -> {
                    ApproveFlow.markApproveVerified(store, peer, e)
                    after = { if (e.notify) effects.approvedNotice(a.peerId, store.peer(a.peerId)?.name) else effects.peerListChanged() }
                }
                is Effect.Rename -> {
                    if (e.applied) {
                        store.putPeer(peer.copy(name = e.newName, nameN = e.nameN))
                        after = { effects.peerChannelRename(a.peerId); effects.renamedNotice(e.oldName, e.newName) }
                    } else after = { effects.peerListChanged() }
                }
                is Effect.Remove -> {
                    store.peer(e.targetId)?.let { t ->
                        store.putPeer(t.copy(signPub = null, encPub = null, pairingId = null, removed = true, approved = false, approveVerified = false))
                        store.deleteWindow(t.id)
                        store.pairing(t.id)?.let { it.r.fill(0); store.deletePairing(t.id) }
                    }
                    after = { effects.peerChannelDelete(e.targetId); effects.peerListChanged() }
                }
                is Effect.SelfRemoved -> after = { effects.selfRemoved(e.deleted) }
                is Effect.Logout -> {
                    if (e.applied) {
                        store.putPeer(peer.copy(loggedOut = e.loggedOut, logoutN = a.n))
                    }
                    after = { effects.logoutNotice(a.peerId, e.loggedOut) }
                }
                Effect.Deny -> {
                    store.putPeer(peer.copy(declined = true))
                    after = { effects.deniedNotice(a.peerId) }
                }
                is Effect.Del -> {
                    val gone = store.deleteHistoryByMsgIds(e.ids)
                    after = { effects.historyDeleted(a.peerId, gone, gone.size) }
                }
            }
        }
        return after
    }

    companion object {
        /** The History row a received url / text / tel / file / unknown message stores; null for the other effects. */
        fun contentRow(peerId: String?, n: Long?, pairingId: ByteArray?, body: MessageBody, e: Effect, at: Long): HistoryRow? {
            fun row(type: String, content: String, json: String? = null) =
                HistoryRow(direction = Direction.RECEIVED, peerId = peerId, type = type, content = content, n = n, pairingId = pairingId, at = at, msgId = body.msgId, json = json)
            return when (e) {
                is Effect.Show -> row(e.content.type.key, e.content.value)
                is Effect.ShowFile -> row(HistoryRow.FILE, e.file.toJson())
                is Effect.ShowUnknown -> row(HistoryRow.UNKNOWN, e.typeKey, e.json)
                else -> null
            }
        }

        /**
         * After an app update: each unknown row whose kept JSON this version now reads as a url / text / tel / file
         * becomes the row a receive of it stores, in place (same id, time, device, direction and read state), with no
         * notice, download or message. A file row keeps its JSON as the mark that it never downloads by itself (a tap on
         * Download clears it). Rows still unknown, or with no JSON, stay as they are. Returns the rows changed.
         */
        fun reparseUnknown(store: LocalStore): Int = store.tx {
            var changed = 0
            for (old in store.unknownHistoryWithJson()) {
                val body = InnerMessage.parseJsonOrUnknown((old.json ?: continue).toByteArray(Charsets.UTF_8))?.body ?: continue
                val e = Receive.contentEffect(body)
                if (e !is Effect.Show && e !is Effect.ShowFile) continue
                val row = contentRow(old.peerId, old.n, old.pairingId, body, e, old.at)!!
                store.replaceHistory(row.copy(id = old.id, direction = old.direction, read = old.read, json = if (e is Effect.ShowFile) old.json else null))
                changed++
            }
            changed
        }

        /** Runs [reparseUnknown] once when [version] is not the last-run version from [lastRun], then saves it. */
        fun reparseOnVersionChange(store: LocalStore, version: String, lastRun: () -> String?, saveLastRun: (String) -> Unit): Boolean {
            if (lastRun() == version) return false
            reparseUnknown(store)
            saveLastRun(version)
            return true
        }
    }
}

/** Merge of GET /peers into the local rows (catalog Removal rules, Approvals). */
class PeersSync(private val store: LocalStore, private val me: Identity, effects: Effects = object : Effects {}) {
    private val receive = ReceiveEngine(store, me, effects)

    fun merge(reply: PeersReply, now: Long = System.currentTimeMillis()) {
        val after = ArrayList<() -> Unit>()
        store.tx {
            store.replaceAllowSet(reply.myAllow)
            val listed = reply.peers.filter { it.id != me.id && PeerList.entryValid(it.id, it.signPub, it.encPub, me.account) }
            val ids = listed.map { it.id }.toSet()
            // signed removes handed over by the Worker, opened with the pre-merge pins
            for ((b, wire) in reply.removed) {
                if (b in ids || b == me.id) continue
                receive.onFetchedRemove(wire, b, now)?.let { after.add(it) }
            }
            for (l in listed) {
                val old = store.peer(l.id)
                var p = (old ?: Peer(id = l.id)).copy(
                    platform = l.platform, created = l.created, listSignPub = l.signPub, listEncPub = l.encPub,
                    loggedOut = l.loggedOut, listening = l.listening, reachable = l.reachable, listApprovesMe = l.approvesMe, listDeniesMe = l.deniesMe,
                    listAfterVerify = old?.approveVerified == true, missing = false,
                )
                if (p.removed && !p.pinned) p = p.copy(removed = false) // listed again: an unruled row
                // a pin whose keys differ from the list stays (pins never come from the list)
                val entry = l.nameForMe
                if (entry != null && p.pinned) {
                    val clear = NameEntry.open(entry, me.keys, me.id)
                    val name = clear?.let { NameEntry.verify(it, B64url.decode(p.signPub!!), p.id, me.id, p.pairingId!!) }
                    if (clear != null && name != null && clear.n > p.nameN) p = p.copy(name = name, nameN = clear.n)
                }
                store.putPeer(p)
            }
            for (p in store.peers()) {
                if (p.id in ids || p.id == me.id || p.removed) continue
                if (p.approved && p.pinned) store.putPeer(p.copy(missing = true))
                else if (store.pairing(p.id) == null) store.deletePeer(p.id)
            }
        }
        after.forEach { it() }
    }
}

/** Log out (logout) and log in again (login): m for every pinned id of the allow set. */
class LogoutFlow(private val store: LocalStore, me: Identity, private val api: Api, private val reconcile: AllowReconcile) {
    private val outbox = Outbox(store, me)

    private fun messages(body: MessageBody): Map<String, String> =
        store.allowSet().mapNotNull { id -> store.peer(id)?.takeIf { it.pinned } }.associate { it.id to outbox.simple(it, body).message }

    fun logout(): ApiResult<Map<String, String>> =
        reconcile.withMissingRetry { ClockSkew.run({ messages(MessageBody.Logout) }) { api.logout(it) } }

    fun login(ticket: String): ApiResult<Map<String, String>> =
        reconcile.withMissingRetry { ClockSkew.run({ messages(MessageBody.Login) }) { api.login(ticket, it) } }

    /** sends a pending logout once; true when it is settled, false to try again later. */
    fun sendPending(): Boolean = settled(logout())

    companion object {
        /** A pending logout stays pending on no reply, 429, 5xx, or clock skew; any other answer settles it. */
        fun settled(r: ApiResult<*>): Boolean = when (r) {
            is ApiResult.Ok -> true
            is ApiResult.Http -> r.status != 429 && r.status < 500 && !r.isClockSkew
            ApiResult.Network -> false
        }
    }
}
