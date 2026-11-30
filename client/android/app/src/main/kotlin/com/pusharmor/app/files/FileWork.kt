package com.pusharmor.app.files

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.pusharmor.app.PaApp
import com.pusharmor.protocol.FileRules.Attempts
import com.pusharmor.protocol.FileValue
import com.pusharmor.protocol.InnerMessage
import com.pusharmor.protocol.StrictJson
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit

/** One unique WorkManager job per received file; no foreground service: a job stopped by the system resumes by Range on its next run. */
object FileWork {
    /** Tag of every file download job; each also has "file:<key>". */
    const val TAG = "file"

    /** First wait of the job's backoff (the WorkManager minimum), doubling on each retry. */
    const val RETRY_START_SEC = 10L

    /** The first failed attempt of the count (no retry_after) is tried again at once, once; later ones wait the backoff. */
    fun tryAgainNow(r: FileDownload.Run, used: Int): Boolean = r is FileDownload.Run.Retry && (r.wait ?: 0) <= 0 && used == 1

    /**
     * The wait in seconds before the next automatic run after a failed run [runAttemptCount] of the job at [now]:
     * a [retryAfter] longer than the backoff is waited in full; else the backoff (10 s doubling per run) is cut so
     * the last run starts at the give-up mark, never sooner than the WorkManager minimum. null: the backoff as it is.
     */
    fun retryWaitSec(a: Attempts, retryAfter: Long?, runAttemptCount: Int, now: Long): Long? {
        if (retryAfter != null && retryAfter > RETRY_START_SEC) return retryAfter
        val backoff = RETRY_START_SEC shl minOf(runAttemptCount, 20)
        val left = a.leftSec(now) ?: return null
        return if (left < backoff) maxOf(left, RETRY_START_SEC) else null
    }

    /**
     * After a system stop of run [runAttemptCount] at [now] (WorkManager queues the run again with its backoff):
     * the wait in seconds that cuts the last backoff wait to the give-up mark, as [retryWaitSec]. null: keep the
     * backoff, or the job was cancelled or replaced ([stopReason] WorkInfo.STOP_REASON_CANCELLED_BY_APP).
     */
    fun stopWaitSec(a: Attempts, stopReason: Int, runAttemptCount: Int, now: Long): Long? =
        if (stopReason == WorkInfo.STOP_REASON_CANCELLED_BY_APP || stopReason == WorkInfo.STOP_REASON_NOT_STOPPED) null
        else retryWaitSec(a, null, runAttemptCount, now)

    /**
     * [unmeteredOnly]: the picker allows the file on Wi-Fi only. [manual]: a tap on Download, recorded in the
     * file's folder first and run at once (a queued job is replaced; a run in progress is stopped, and the new
     * run waits for its lock). [delaySec]: wait this long first (a retry_after).
     */
    fun download(context: Context, store: FileStore, key: String, f: FileValue, name: String, unmeteredOnly: Boolean, manual: Boolean, delaySec: Long = 0) {
        if (manual) store.markManual(key)
        val net = Constraints.Builder().setRequiredNetworkType(if (unmeteredOnly) NetworkType.UNMETERED else NetworkType.CONNECTED).build()
        val b = OneTimeWorkRequestBuilder<FileDownloadWorker>().setConstraints(net)
            .setInputData(workDataOf("key" to key, "file" to f.toJson(), "name" to name, "unmetered" to unmeteredOnly))
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, RETRY_START_SEC, TimeUnit.SECONDS)
            .addTag(TAG).addTag(TAG + ":" + key)
        if (delaySec > 0) b.setInitialDelay(delaySec, TimeUnit.SECONDS)
        WorkManager.getInstance(context).enqueueUniqueWork("file-$key", if (manual || delaySec > 0) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP, b.build())
    }

    /** Times (ms) at which this app's process ended for low memory, as the system recorded them. */
    fun lowMemoryExits(context: Context): List<Long> =
        context.getSystemService(ActivityManager::class.java)?.getHistoricalProcessExitReasons(null, 0, 0)
            ?.filter { it.reason == ApplicationExitInfo.REASON_LOW_MEMORY }?.map { it.timestamp } ?: emptyList()

    /** Bytes the heap can still grow by. */
    fun heapFree(): Long = Runtime.getRuntime().let { it.maxMemory() - (it.totalMemory() - it.freeMemory()) }
}

class FileDownloadWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val g = (applicationContext as PaApp).graph
        val key = inputData.getString("key")?.takeIf { FileStore.validKey(it) } ?: return Result.success()
        val f = inputData.getString("file")?.let { InnerMessage.fileValueOf(StrictJson.parseOrNull(it)) } ?: return Result.success()
        val name = inputData.getString("name") ?: return Result.success()
        // manual or automatic is read from the file's folder, never from this job's run count
        val r = withContext(Dispatchers.IO) {
            val first = g.fileDownload.run(key, f, name) { isStopped }
            val r = if (!isStopped && FileWork.tryAgainNow(first, g.fileStore.state(key).attempts.used)) g.fileDownload.run(key, f, name) { isStopped } else first
            // queued here: a stopped job's result is not used (its coroutine is cancelled)
            if (r == FileDownload.Run.Stopped) FileWork.stopWaitSec(g.fileStore.state(key).attempts, stopReason, runAttemptCount, System.currentTimeMillis() / 1000)?.let {
                FileWork.download(applicationContext, g.fileStore, key, f, name, inputData.getBoolean("unmetered", false), manual = false, delaySec = it)
            }
            r
        }
        return when (r) {
            is FileDownload.Run.Retry -> {
                // a retry_after longer than the backoff is waited in full; the last backoff wait ends at the give-up mark
                val wait = FileWork.retryWaitSec(g.fileStore.state(key).attempts, r.wait, runAttemptCount, System.currentTimeMillis() / 1000)
                if (wait != null) {
                    FileWork.download(applicationContext, g.fileStore, key, f, name, inputData.getBoolean("unmetered", false), manual = false, delaySec = wait)
                    Result.success()
                } else Result.retry()
            }
            FileDownload.Run.Stopped -> Result.retry()
            FileDownload.Run.Done -> { withContext(Dispatchers.IO) { g.files.enforceLimit() }; Result.success() }
            else -> Result.success()
        }
    }
}
