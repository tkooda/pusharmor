package com.pusharmor.app.work

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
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
import com.pusharmor.protocol.Countdown
import com.pusharmor.protocol.engine.PairingEngine
import com.pusharmor.protocol.engine.PairingRow
import java.util.concurrent.TimeUnit

/** WorkManager only (section 10): pair sends, coalesced GET /peers, reconcile, token PATCH, daily local purge. */
object Work {
    const val FETCH_WINDOW_MS = 60_000L
    private val net = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

    /** Unique "pair-send-$peer"; taps and the Peers-open re-enqueue use REPLACE. */
    fun pairSend(context: Context, peerId: String, replace: Boolean, delayMs: Long = 0, since: Long = 0) {
        val b = OneTimeWorkRequestBuilder<PairSendWorker>().setConstraints(net)
            .setInputData(if (since > 0) workDataOf("peer" to peerId, "since" to since) else workDataOf("peer" to peerId))
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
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
            OneTimeWorkRequestBuilder<ReconcileWorker>().setConstraints(net).setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS).build())
    }

    fun patchPush(context: Context) {
        WorkManager.getInstance(context).enqueueUniqueWork("push-patch", ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<PushPatchWorker>().setConstraints(net).setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS).build())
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

    /** unique "logout"; a new Log out tap or app open runs it now (REPLACE). */
    fun logout(context: Context) {
        WorkManager.getInstance(context).enqueueUniqueWork("logout", ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<LogoutWorker>().setConstraints(net).setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS).build())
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
        /** Server or network errors give up on this run: the 30 s doubling backoff before it sums to about 63 min (an hour cap). */
        const val RETRY_TRIES = 7

        /** RETRY: give up (row gone, pairing timed out, or [RETRY_TRIES] runs failed) instead of Result.retry(). */
        fun exhausted(row: PairingRow?, now: Long, runAttemptCount: Int): Boolean =
            row == null || Countdown.expired(row.startedAt, now) || runAttemptCount >= RETRY_TRIES
    }

    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        val peer = inputData.getString("peer") ?: return Result.success()
        if (g.identity() == null) return Result.success()
        val engine = g.pairing()
        val now = System.currentTimeMillis()
        return when (engine.sendPending(peer, now, inputData.getLong("since", 0))) {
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
        return if (g.session.fetchPeers()) Result.success() else Result.retry()
    }
}

class ReconcileWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        if (g.identity() == null) return Result.success()
        g.reconcile().run()
        // ids left in the set (429, 5xx, network) are retried by the next run
        val left = g.store.allowSet().any { g.store.peer(it)?.pinned != true }
        return if (left) Result.retry() else Result.success()
    }
}

class LogoutWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        return if (g.session.logoutNow()) Result.success() else Result.retry()
    }
}

class PushPatchWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        if (g.identity() == null) return Result.success()
        return when (g.session.patchPushNow(last = runAttemptCount >= com.pusharmor.app.session.Session.PATCH_TRIES - 1)) {
            true -> Result.success()
            false -> Result.retry()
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

/** Daily: local history purge only; relay server steps run on app open, never on a schedule. */
class DailyWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        Work.daily((applicationContext as PaApp).graph)
        return Result.success()
    }
}
