package com.aiworkdeck.mobile.services

import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.TransferEvent
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.design.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withContext
import java.io.IOException

/**
 * What a retry will do (dev-board#2949). [ready] belong to [account]; [needsConfirmation] have no recorded account
 * and go out only after the user confirms [account]; [projects] counts both by project name, in queue order.
 */
data class RetryPlan(
    val account: UploadAccount?, val ready: List<String>, val needsConfirmation: List<String>,
    val projects: List<Pair<String, Int>>, val skippedUnassigned: Int, val skippedOtherAccount: Int,
) {
    val isEmpty: Boolean get() = ready.isEmpty() && needsConfirmation.isEmpty()
}

/** kick() 的结果：单飞占用中 / 处理完但还有可处理的 waiting 件（失败退避后待续）/ 处理完且暂无更多可传件。 */
enum class KickResult { done, hasMoreWaiting, alreadyRunning }

/**
 * 上传队列。镜像 iOS UploadQueue（ios/Sources/Services/UploadQueue.swift）：
 * 串行、单飞、失败落盘不吞、退避不硬重试。区别只在于纯 JVM、无 actor，靠 Mutex 单飞。
 *
 * 状态推进全部经 EvidenceStore 落盘——进程被杀、App 被切走再回来，队列能从磁盘恢复，
 * 不依赖内存里的任何东西（除了退避计时与 attempts 计数，这两样 iOS 同样不落盘）。
 *
 * 所有公开挂起函数在 Dispatchers.IO 上执行，调用方无需切换（读库、算哈希、传文件都是阻塞
 * 活儿，跑在主线程上会卡住取景器）。
 */
class UploadQueue(
    private val store: EvidenceStore,
    private val uploader: Uploader,
    private val clock: () -> Long = System::currentTimeMillis,
    /**
     * Who the queue sends for. Only captures recorded for this account are sent (dev-board#2949); a capture
     * from another account waits for that account. Null means no account gate, for tests only: App passes the real one.
     */
    private val account: (suspend () -> UploadAccount?)? = null,
    /** The sentence while the server is in maintenance: nothing is sent, and captures wait for the end of it. */
    private val maintenance: () -> String? = { null },
) {
    private val mutex = Mutex()

    /** 失败次数计数，纯内存、不落盘（EvidenceStore 的 lastError 只留最近一条原因，推不出次数）。*/
    private val attempts = mutableMapOf<String, Int>()

    /** When a capture still being organized may be sent again; in memory, so a reopened app asks at once. */
    private val organizingNextAt = java.util.concurrent.ConcurrentHashMap<String, Long>()

    /** 失败退避：首败 60 秒，逐次翻倍，封顶 15 分钟；一旦传成即复位。 */
    private var backoffSeconds = 60L

    var nextAutoKickAt: Long = 0L
        private set

    /** 队列里最近一次遇到 401：AppModel 据此触发登出/重登，本类不碰 UI、不弹提示。 */
    var lastUnauthorized: String? = null
        private set

    /**
     * 取走并清掉「队列撞过 401」的标记。AppModel 每轮心跳消费一次——不清掉的话，
     * 重新登录之后还会被上一次的旧标记再踢出去一次。
     */
    fun consumeUnauthorized(): Boolean {
        val hit = lastUnauthorized != null
        lastUnauthorized = null
        return hit
    }

    /** True once after the server refused cloud storage for this account: the camera then stops using 临时项目. */
    fun consumeScratchRefused(): Boolean = scratchRefused.getAndSet(false)
    private val scratchRefused = java.util.concurrent.atomic.AtomicBoolean()

    private val _progress = MutableStateFlow<Map<String, Double>>(emptyMap())
    val progress: StateFlow<Map<String, Double>> = _progress.asStateFlow()

    private val _changes = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val changes: SharedFlow<Unit> = _changes.asSharedFlow()

    /** UI calls stay single-flight; a Worker waits cancellably so its foreground service covers the active upload. */
    suspend fun kick(waitForCurrent: Boolean = false): KickResult = withContext(Dispatchers.IO) {
        if (waitForCurrent) mutex.lock()
        else if (!mutex.tryLock()) return@withContext KickResult.alreadyRunning
        try {
            recoverStale()
            if (maintenance() != null) return@withContext if (nextPending(false) != null) KickResult.hasMoreWaiting else KickResult.done
            val holdScratch = releaseScratchWithoutStorage()
            while (true) {
                val generation = CloudEpoch.revision()
                val item = nextPending(holdScratch) ?: break
                val ok = withContext(CloudWriteGeneration(generation)) { uploadOne(item) }
                if (!ok) break
            }
            if (nextPending(holdScratch) != null) KickResult.hasMoreWaiting else KickResult.done
        } finally {
            mutex.unlock()
        }
    }

    /** 还有没有能传的待传件。UploadWorker 据此决定这一轮要不要 Result.retry()。 */
    suspend fun hasWaiting(): Boolean = withContext(Dispatchers.IO) { hasActionableWaiting() }

    /** 还有没有等着退避到期自动重排的失败件——对 Worker 来说同样算「这一轮没干完」。 */
    suspend fun hasRetryableFailed(): Boolean = withContext(Dispatchers.IO) {
        sendable().any { it.state == TransferState.failed && it.project != null && !it.gatewayExhausted }
    }

    /** 周期性自愈：滞留/待传直接续跑；失败按退避到期才自动重排，不到期就什么也不做。 */
    suspend fun autoKick() = withContext(Dispatchers.IO) {
        if (mutex.isLocked || maintenance() != null) return@withContext
        // Sent again now, or past its time and shown as such.
        if (organizingNextAt.values.removeAll { clock() >= it }) _changes.tryEmit(Unit)
        val items = sendable()
        val hasFailed = items.any { it.state == TransferState.failed }
        val hasWork = items.any { it.state == TransferState.waiting || it.state == TransferState.uploading }
        if (hasFailed && clock() >= nextAutoKickAt) {
            autoRetryFailed()
            return@withContext
        }
        if (hasWork) kick()
    }

    /** 把失败的重新排回待传。用户手动点「重试」时调用，不看退避、不看次数。 */
    suspend fun pauseCloudUploads() {
        for (item in owned().filter { it.state in setOf(TransferState.waiting, TransferState.uploading, TransferState.failed) })
            store.updateState(item.id, TransferState.failed, cloudResumeRequired = true)
        _changes.tryEmit(Unit)
    }

    suspend fun retryFailed() = retry(retryPlan(null), confirmed = false)

    /**
     * What retrying [ids] (null: every failed capture) would send. Captures without a project and captures of
     * another account are only counted; captures without a recorded account need the user's confirmation.
     */
    suspend fun retryPlan(ids: Set<String>?): RetryPlan = withContext(Dispatchers.IO) {
        val current = account?.invoke()
        if (account != null && current == null) throw maintenance()?.let(::MaintenanceException) ?: ApiError(1, tr("queue.accountUnverified"))
        val candidates = owned().filter { item ->
            (ids == null || item.id in ids) &&
                (item.state == TransferState.failed || (item.state == TransferState.waiting &&
                    ((current != null && item.accountScope != current.binding) || Organizing.isHeld(item.organizingSince, clock()))))
        }
        val ready = mutableListOf<CaptureItem>(); val unconfirmed = mutableListOf<CaptureItem>()
        var unassigned = 0; var otherAccount = 0
        for (item in candidates) when {
            item.project == null -> unassigned++
            account == null || (current != null && item.accountScope == current.binding) -> ready += item
            item.accountScope != null -> otherAccount++
            current?.session == item.captureSession -> ready += item
            else -> unconfirmed += item
        }
        val sending = (ready + unconfirmed).toSet()
        val projects = candidates.filter { it in sending }.groupBy { it.project!!.name }.map { (name, items) -> name to items.size }
        RetryPlan(current, ready.map { it.id }, unconfirmed.map { it.id }, projects, unassigned, otherAccount)
    }

    /**
     * Retries a [plan]; [confirmed] = the user confirmed sending the unconfirmed captures to the plan's account.
     * Refuses when the account changed since the plan was shown. Clears the cloud pause of what it retries.
     */
    suspend fun retry(plan: RetryPlan, confirmed: Boolean) = withContext(Dispatchers.IO) {
        val ids = plan.ready + if (confirmed) plan.needsConfirmation else emptyList()
        if (account != null && ids.isNotEmpty()) {
            val current = account.invoke()
            if (current == null || current != plan.account) throw ApiError(1, tr("queue.retryAccountChanged"))
            store.claimAccount(ids.toSet(), current.binding)
        }
        val retrying = owned().filter { it.id in ids && it.project != null && (account == null || it.accountScope == plan.account?.binding) }
        for (item in retrying) store.updateState(item.id, TransferState.waiting, progress = 0.0, cloudResumeRequired = false, gatewayFailures = 0)
        organizingNextAt.keys.removeAll(retrying.map { it.id }.toSet())
        if (retrying.isNotEmpty()) _changes.tryEmit(Unit)
        kick()
        Unit
    }

    /**
     * 对停在中转区的影像查投递回执。查询失败静默返回——回执只是状态汇报，不该产生任何打扰。
     * 返回未投递件的中转区到期时刻（键 clientMediaId 小写），队列页拿去做到期提醒。
     *
     * Only asks about the current account's own captures, plus those with no recorded account (dev-board#3091): the server
     * answers for the signed-in account's own receipts only, so a receipt proves the capture is this account's. An answer
     * that arrives after the account changed is dropped.
     */
    suspend fun checkDelivered(): Map<String, String> = withContext(Dispatchers.IO) {
        val current = account?.invoke()
        if (account != null && current == null) return@withContext emptyMap()
        val sent = owned().filter { it.state == TransferState.uploaded || it.state == TransferState.arrived }
        val mine = sent.filter { it.state == TransferState.uploaded && (current == null || it.accountScope == current.binding) }
        val unrecorded = if (current == null) emptyList() else sent.filter { it.accountScope == null && (current.binding to it.id) !in askedUnrecorded }
        if (mine.isEmpty() && unrecorded.isEmpty()) return@withContext emptyMap()
        val expiry = mutableMapOf<String, String>()
        var changed = false
        for (batch in (mine + unrecorded).chunked(50)) {
            val ids = batch.map { it.effectiveClientMediaId }
            val statuses = try { uploader.mediaStatus(ids) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { continue }
            if (current != null && account?.invoke() != current) return@withContext emptyMap()
            val byId = statuses.associateBy { it.clientMediaId.lowercase() }
            if (current != null) {
                val old = batch.filter { it.accountScope == null }
                val proven = old.filter { it.effectiveClientMediaId.lowercase() in byId }.map { it.id }.toSet()
                if (proven.isNotEmpty() && store.claimAccount(proven, current.binding).isNotEmpty()) changed = true
                askedUnrecorded += old.map { current.binding to it.id }
            }
            for (item in batch) {
                val key = item.effectiveClientMediaId.lowercase()
                val st = byId[key] ?: continue
                val merged = item.state.applyingStatus(st.delivered, st.waitingSeconds, st.expiresAt)
                if (merged.state != item.state) {
                    store.updateState(item.id, merged.state, progress = 1.0)
                    changed = true
                }
                merged.expiresAt?.let { expiry[key] = it }
            }
        }
        if (changed) _changes.tryEmit(Unit)
        expiry
    }

    /** Captures without a recorded account that the server was already asked about for this account, once per run. */
    private val askedUnrecorded: MutableSet<Pair<String, String>> = java.util.concurrent.ConcurrentHashMap.newKeySet()

    /** 滞留的「传输中」= 上一次进程死在上传半路。串行队列走到这里没有任何在途上传，
     * 所以此刻所有 uploading 都是尸体——复位回 waiting 重传，幂等键（clientMediaId）
     * 保证服务端不产生重复件（dev-board#241 的 Android 对应）。 */
    private suspend fun recoverStale() {
        val stale = owned().filter { it.state == TransferState.uploading }
        for (s in stale) store.updateState(s.id, s.state.recovered())
        if (stale.isNotEmpty()) _changes.tryEmit(Unit)
    }

    /** 临时项目 is cloud-only: without persistent cloud storage the server refuses it, so those captures
     * go back to the phone instead of failing. Asked only when such an item is pending (incl. failed).
     * Only the verified account's own captures are probed for and released (dev-board#2949): the answer is about
     * that account, so it is dropped when the account changed while asking.
     * Returns true when nobody knows (offline, server error): this round then leaves 临时项目 captures where they are. */
    private suspend fun releaseScratchWithoutStorage(): Boolean {
        val before = account?.invoke()
        if (account != null && before == null) return true
        val ids = sendable().filter { it.project?.isScratch == true && (it.state == TransferState.waiting || it.state == TransferState.failed) }
            .map { it.id }.toSet()
        if (ids.isEmpty()) return false
        val answer = uploader.persistentCloudWritable()
        if (account != null && account.invoke() != before) return true
        when (answer) {
            CloudWritable.yes -> return false
            CloudWritable.unknown -> return true
            CloudWritable.no -> {}
        }
        scratchRefused.set(true)
        if (store.unassignScratch(ids) > 0) _changes.tryEmit(Unit)
        return false
    }

    /** 目标项目按件走；没记项目的件跳过（Android 无兜底 project，等旧记录被用户手动归类）。
     * 先传最早拍的：loadAll 按拍摄时间降序，取最后一个即最早。 */
    private suspend fun nextPending(holdScratch: Boolean): CaptureItem? =
        sendable().filter { !it.cloudResumeRequired && it.state == TransferState.waiting && it.project != null &&
            !(holdScratch && it.project.isScratch) && !Organizing.isHeld(it.organizingSince, clock()) &&
            clock() >= (organizingNextAt[it.id] ?: 0) }.lastOrNull()

    private suspend fun hasActionableWaiting(): Boolean =
        sendable().any { !it.cloudResumeRequired && it.state == TransferState.waiting && it.project != null &&
            !Organizing.isHeld(it.organizingSince, clock()) }

    /** 一件的上传。成功或还在整理 true；失败/未授权 false——调用方据此 break，弱网下不把后面几条也挤掉。 */
    private suspend fun uploadOne(item: CaptureItem): Boolean {
        val project = item.project ?: return false
        store.updateState(item.id, TransferState.uploading, progress = 0.0)
        setProgress(item.id, 0.0)
        _changes.tryEmit(Unit)
        return try {
            val fileName = UploadNaming.fileName(item)
            uploader.upload(item, project, fileName) { p -> setProgress(item.id, p) }
            // 进了中转区 ≠ 到了电脑：真正的 arrived 由 checkDelivered 按回执改
            store.updateState(item.id, TransferState.uploaded, progress = 1.0)
            attempts.remove(item.id)
            backoffSeconds = 60
            clearProgress(item.id)
            _changes.tryEmit(Unit)
            true
        } catch (e: UploadAccountChanged) {
            store.updateState(item.id, TransferState.waiting, progress = 0.0)
            clearProgress(item.id)
            _changes.tryEmit(Unit)
            false
        } catch (e: MaintenanceException) { // not a failure: not counted, no backoff
            store.updateState(item.id, TransferState.waiting, progress = 0.0)
            clearProgress(item.id)
            _changes.tryEmit(Unit)
            false
        } catch (e: CaptureOrganizing) { // not a failure and not counted; it says nothing about the others, so they go on
            val since = store.recordOrganizing(item.id, clock())
            organizingNextAt[item.id] = clock() + Organizing.delay(since, clock())
            clearProgress(item.id)
            _changes.tryEmit(Unit)
            true
        } catch (e: Unauthorized) {
            lastUnauthorized = userFacingMessage(e)
            recordFailure(item.id, userFacingMessage(e), backoff = false)
            false
        } catch (e: IOException) {
            recordFailure(item.id, userFacingMessage(e), backoff = true)
            false
        } catch (e: Exception) {
            recordFailure(item.id, userFacingMessage(e), backoff = true, gateway = e is ApiError && e.code == 502)
            false
        }
    }

    /** 原因照实落盘——队列页要显示「为什么失败」，光一个红点用户没法自救。 */
    private suspend fun recordFailure(id: String, message: String, backoff: Boolean, gateway: Boolean = false) {
        // A 502 has its own count, on disk (dev-board#3198); no network and the rest keep theirs in memory.
        if (gateway) store.recordGatewayFailure(id, message)
        else {
            attempts[id] = (attempts[id] ?: 0) + 1
            store.updateState(id, TransferState.failed, error = message)
        }
        clearProgress(id)
        if (backoff) {
            nextAutoKickAt = clock() + backoffSeconds * 1000
            backoffSeconds = (backoffSeconds * 2).coerceAtMost(900)
        }
        _changes.tryEmit(Unit)
    }

    /** 自动重排：走契约的 retry_auto 事件与 guard（attempts <= maxAutoRetries），
     * 超过次数的件留在 failed，等用户手动 retryFailed()。 */
    private suspend fun autoRetryFailed() {
        val failed = sendable().filter { !it.cloudResumeRequired && it.state == TransferState.failed && !it.gatewayExhausted }
        var any = false
        for (f in failed) {
            val n = attempts[f.id] ?: 0
            if (f.state.next(TransferEvent.retryAuto, n) == TransferState.waiting) {
                store.updateState(f.id, TransferState.waiting, progress = 0.0)
                any = true
            }
        }
        if (any) _changes.tryEmit(Unit)
        kick()
    }

    /** 远端移动进行中的件归 [ArchiveMoveQueue] 管，上传链一概不碰（镜像 iOS 的 moveBlocksMutation 过滤）。 */
    private suspend fun owned(): List<CaptureItem> = store.loadAllAccounts().filter { !it.moveBlocksMutation && it.filedTo == null }

    /**
     * The captures the queue may send now: those of the current account (dev-board#2949). A capture taken in this
     * same session before its account was verified is claimed for the account first. Captures of another account
     * and captures with no recorded account stay untouched until their account is back or the user confirms.
     */
    private suspend fun sendable(): List<CaptureItem> {
        val items = owned()
        val gate = account ?: return items
        val current = gate() ?: return emptyList()
        val claimable = items.filter { it.accountScope == null && it.captureSession == current.session }.map { it.id }.toSet()
        val claimed = if (claimable.isEmpty()) emptySet() else store.claimAccount(claimable, current.binding)
        return items.filter { it.accountScope == current.binding || it.id in claimed }
    }

    private fun setProgress(id: String, value: Double) { _progress.value = _progress.value + (id to value) }
    private fun clearProgress(id: String) { _progress.value = _progress.value - id }
}
