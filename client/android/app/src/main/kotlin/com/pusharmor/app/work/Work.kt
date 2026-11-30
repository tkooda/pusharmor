package com.pusharmor.app.work

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.ListenableWorker
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequest
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.pusharmor.app.Graph
import com.pusharmor.app.PaApp
import com.pusharmor.app.data.Settings
import com.pusharmor.app.push.PushDispatcher
import com.pusharmor.app.push.UnifiedPushSupport
import com.pusharmor.protocol.Countdown
import com.pusharmor.protocol.engine.PairingEngine
import com.pusharmor.protocol.engine.PairingRow
import java.util.concurrent.TimeUnit

/** WorkManager only (section 10): pair sends, coalesced GET /peers, reconcile, token PATCH, daily local purge. */
object Work {
    const val FETCH_WINDOW_MS = 60_000L
    /** A background retry runs once at once, then waits 5 s, doubling each time up to 1 hour; a stored Retry-After replaces that wait. */
    const val RETRY_START_MS = 5_000L
    /** First wait of a WorkManager backoff (its minimum), doubling on each Result.retry(). */
    const val BACKOFF_START_MS = 10_000L
    const val RETRY_MAX_MS = 3_600_000L
    /** Time from the first failure after which a background retry stops (the next app open, user action, or push starts it again). */
    const val GIVE_UP_MS = 3_600_000L
    const val PATCH_GIVE_UP_MS = 24 * 3_600_000L
    const val LOGOUT_GIVE_UP_MS = 7 * 24 * 3_600_000L
    private val net = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

    fun backoffMs(n: Int): Long = if (n == 0) 0 else minOf(RETRY_START_MS shl minOf(n - 1, 10), RETRY_MAX_MS)

    /** The next run of a failed job: [first] is its first failure (0 = this one), [n] the runs so far. null = stop. */
    class Next(val first: Long, val n: Int, val delayMs: Long)

    fun next(first: Long, n: Int, now: Long, hintUntil: Long, limitMs: Long): Next? {
        val f = if (first == 0L) now else first
        if (now - f >= limitMs) return null
        return Next(f, n + 1, if (hintUntil > now) hintUntil - now else backoffMs(n))
    }

    /** Time since the first failure of this job, 0 on its first run. */
    fun elapsedMs(input: Data, now: Long): Long = input.getLong("first", 0).let { if (it == 0L) 0 else now - it }

    /** After a failed run: queue the same unique job again with a delay, or stop when [limitMs] from the first failure has passed. */
    inline fun <reified W : ListenableWorker> again(context: Context, name: String, input: Data, limitMs: Long, hintUntil: Long): ListenableWorker.Result {
        next(input.getLong("first", 0), input.getInt("n", 0), System.currentTimeMillis(), hintUntil, limitMs)?.let {
            WorkManager.getInstance(context).enqueueUniqueWork(name, ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<W>().setConstraints(netConstraints).setInitialDelay(it.delayMs, TimeUnit.MILLISECONDS)
                    .setInputData(workDataOf("first" to it.first, "n" to it.n)).build())
        }
        return ListenableWorker.Result.success()
    }

    val netConstraints: Constraints get() = net

    /** Unique "pair-send-$peer"; taps and the Peers-open re-enqueue use REPLACE. */
    fun pairSend(context: Context, peerId: String, replace: Boolean, delayMs: Long = 0, since: Long = 0) {
        val b = OneTimeWorkRequestBuilder<PairSendWorker>().setConstraints(net)
            .setInputData(if (since > 0) workDataOf("peer" to peerId, "since" to since) else workDataOf("peer" to peerId))
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, BACKOFF_START_MS, TimeUnit.MILLISECONDS)
        if (delayMs > 0) b.setInitialDelay(delayMs, TimeUnit.MILLISECONDS) else b.setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
        WorkManager.getInstance(context).enqueueUniqueWork("pair-send-$peerId", if (replace) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP, b.build())
    }

    /** Coalesced GET /peers: at most one per 60 s; a trigger inside the window runs at its end (KEEP). */
    fun fetchPeers(context: Context, settings: Settings) {
        val last = settings.get(Settings.K.LAST_FETCH) ?: 0
        val delay = (last + FETCH_WINDOW_MS - System.currentTimeMillis()).coerceAtLeast(0)
        val b = OneTimeWorkRequestBuilder<FetchPeersWorker>().setConstraints(net)
        if (delay > 0) b.setInitialDelay(delay, TimeUnit.MILLISECONDS) else b.setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
        WorkManager.getInstance(context).enqueueUniqueWork("fetch-peers", ExistingWorkPolicy.KEEP, b.build())
    }

    fun reconcile(context: Context) {
        WorkManager.getInstance(context).enqueueUniqueWork("allow-reconcile", ExistingWorkPolicy.KEEP,
            OneTimeWorkRequestBuilder<ReconcileWorker>().setConstraints(net).build())
    }

    fun patchPush(context: Context) {
        WorkManager.getInstance(context).enqueueUniqueWork("push-patch", ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<PushPatchWorker>().setConstraints(net).build())
    }

    /**
     * One UnifiedPush message or probe; the unique chain keeps them in arrival order. Enqueue is async:
     * wait (bounded) until WorkManager has stored the request, so the process cannot die before it does.
     */
    fun upPush(context: Context, probe: String?, m: String?) {
        val op = WorkManager.getInstance(context).enqueueUniqueWork("up-push", ExistingWorkPolicy.APPEND_OR_REPLACE, upPushRequest(probe, m))
        try { op.result.get(2, TimeUnit.SECONDS) } catch (e: Exception) { Log.w("PushArmor", "UnifiedPush enqueue not confirmed", e) }
    }

    /** A FAILED job fails every request appended behind it on the up-push chain: always succeed. */
    suspend fun neverFail(block: suspend () -> Unit): ListenableWorker.Result {
        try { block() } catch (e: Exception) { Log.w("PushArmor", "UnifiedPush job failed", e) }
        return ListenableWorker.Result.success()
    }

    fun upPushRequest(probe: String?, m: String?): OneTimeWorkRequest = OneTimeWorkRequestBuilder<UpPushWorker>()
        .setInputData(workDataOf("probe" to probe, "m" to m))
        .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST).build()

    /** Unique "up-register": registers with the UnifiedPush app again after [delayMs] (a drop of a registration that lasted under 10 s). */
    fun upRegister(context: Context, delayMs: Long) {
        WorkManager.getInstance(context).enqueueUniqueWork("up-register", ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<UpRegisterWorker>().setInitialDelay(delayMs, TimeUnit.MILLISECONDS).build())
    }

    /** unique "logout"; a new Log out tap or app open runs it now (REPLACE). */
    fun logout(context: Context) {
        WorkManager.getInstance(context).enqueueUniqueWork("logout", ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<LogoutWorker>().setConstraints(net).build())
    }

    /** The daily job: local only, no relay server call (those run on app open). */
    fun daily(g: Graph) = g.session.purgeHistory()

    fun scheduleDaily(context: Context) {
        WorkManager.getInstance(context).enqueueUniquePeriodicWork("daily", ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<DailyWorker>(1, TimeUnit.DAYS).build())
    }
}

class PairSendWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    companion object {
        /**
         * Server or network errors give up on this run: the first run that starts an hour or more after the first
         * failure (the 10 s doubling backoff before it sums to about 85 min), as [Work.next] does.
         */
        const val RETRY_TRIES = 9

        /** RETRY: give up (row gone, pairing timed out, or [RETRY_TRIES] runs failed) instead of Result.retry(). */
        fun exhausted(row: PairingRow?, now: Long, runAttemptCount: Int): Boolean =
            row == null || Countdown.expired(row.startedAt, now) || runAttemptCount >= RETRY_TRIES
    }

    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        val peer = inputData.getString("peer") ?: return Result.success()
        if (g.identity() == null) return Result.success()
        val engine = g.pairing()
        var now = System.currentTimeMillis()
        var step = engine.sendPending(peer, now, inputData.getLong("since", 0))
        // the first failure is tried again at once; later ones wait the backoff
        if (step == PairingEngine.SendStep.RETRY && runAttemptCount == 0) {
            now = System.currentTimeMillis()
            step = engine.sendPending(peer, now, inputData.getLong("since", 0))
        }
        return when (step) {
            PairingEngine.SendStep.DONE -> Result.success()
            PairingEngine.SendStep.RETRY -> {
                val row = g.store.pairing(peer)
                if (exhausted(row, now, runAttemptCount)) { engine.onSendExhausted(peer); g.session.pairSendFailed(peer, engine.lastError); Result.success() } else Result.retry()
            }
            PairingEngine.SendStep.WAIT_UNTIL -> {
                // never sooner than retry_after: the floor is the stored not-before
                val nb = g.store.pairing(peer)?.notBefore ?: now
                Work.pairSend(applicationContext, peer, replace = true, delayMs = (nb - now).coerceAtLeast(1000), since = engine.resendSince)
                Result.success()
            }
            PairingEngine.SendStep.RESEND -> {
                Work.pairSend(applicationContext, peer, replace = true, delayMs = engine.resendDelayMs, since = engine.resendSince)
                Result.success()
            }
            PairingEngine.SendStep.STOP -> { engine.onSendExhausted(peer); g.session.pairSendFailed(peer, engine.lastError); Result.success() }
        }
    }
}

class FetchPeersWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        val (ok, hold) = g.hints.scoped { g.session.fetchPeers() }
        return if (ok) Result.success() else Work.again<FetchPeersWorker>(applicationContext, "fetch-peers", inputData, Work.GIVE_UP_MS, hold)
    }
}

class ReconcileWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        if (g.identity() == null) return Result.success()
        val (_, hold) = g.hints.scoped { g.reconcile().run() }
        // ids left in the set (429, 5xx, network) are retried by the next run
        val left = g.store.allowSet().any { g.store.peer(it)?.pinned != true }
        return if (left) Work.again<ReconcileWorker>(applicationContext, "allow-reconcile", inputData, Work.GIVE_UP_MS, hold) else Result.success()
    }
}

class LogoutWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        val (ok, hold) = g.hints.scoped { g.session.logoutNow() }
        return if (ok) Result.success() else Work.again<LogoutWorker>(applicationContext, "logout", inputData, Work.LOGOUT_GIVE_UP_MS, hold)
    }
}

class PushPatchWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        if (g.identity() == null) return Result.success()
        val (r, hold) = g.hints.scoped { g.session.patchPushNow(last = Work.elapsedMs(inputData, System.currentTimeMillis()) >= Work.PATCH_GIVE_UP_MS) }
        return when (r) {
            true -> Result.success()
            false -> Work.again<PushPatchWorker>(applicationContext, "push-patch", inputData, Work.PATCH_GIVE_UP_MS, hold)
            null -> Result.success() // permanent or the last try (see patchPushNow): never retried
        }
    }
}

class UpPushWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result = Work.neverFail {
        val g = (applicationContext as PaApp).graph
        val probe = inputData.getString("probe")
        if (probe != null) {
            try { g.session.confirmProbe(probe) } catch (e: Exception) { Log.w("PushArmor", "UnifiedPush probe confirm failed", e) }
        } else PushDispatcher.onPush(g, inputData.getString("m"), fcm = false)
    }
}

class UpRegisterWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        if (UnifiedPushSupport.active(g)) UnifiedPushSupport.reRegister(g, System.currentTimeMillis())
        return Result.success()
    }
}

/** Daily: local history purge only; relay server steps run on app open, never on a schedule. */
class DailyWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        Work.daily((applicationContext as PaApp).graph)
        return Result.success()
    }
}
