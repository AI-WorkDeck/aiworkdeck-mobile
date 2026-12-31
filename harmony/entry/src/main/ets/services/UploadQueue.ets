import { cloudGeneration } from './CloudEpoch'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { CaptureItem } from '../model/Capture'
import { RelayProject } from '../model/Capture'
import { StatusMerge, TransferEvent, TransferState, TransferStateOps } from '../model/TransferState'
import { Backoff } from '../model/Backoff'
import { uploadFileName } from '../model/UploadNaming'
import { ApiError, Unauthorized } from '../model/Envelope'
import { MaintenanceError } from './Maintenance'
import { RetryPlan, UploadAccount, UploadAccountChanged, sameAccount, sendableFor } from '../model/UploadAccount'
import { CaptureOrganizingError, organizingDelay, organizingHeld } from '../model/Organizing'
import { tr } from '../design/L10n'
import { EvidenceStore } from './EvidenceStore'
import { Uploader } from './Uploader'
import { Backend } from './Backend'
import { MediaStatus } from './ApiTypes'

const DOMAIN: number = 0x0000
const TAG: string = 'UploadQueue'
const STATUS_BATCH: number = 50

/** kick() 的结果：单飞占用中 / 处理完但还有可处理的 waiting 件 / 处理完且暂无更多可传件。 */
export enum KickResult {
  done = 'done',
  hasMoreWaiting = 'hasMoreWaiting',
  alreadyRunning = 'alreadyRunning',
}

interface Gate {
  open: boolean
  account: UploadAccount | null
}

function messageOf(e: Object): string {
  if (e instanceof Error) {
    const err: Error = e as Error
    return err.message.length > 0 ? err.message : err.name
  }
  return `${e}`
}

/**
 * 上传队列。镜像安卓 UploadQueue.kt / iOS UploadQueue.swift：串行、单飞、失败落盘不吞、
 * 退避不硬重试。区别只在于 ArkTS 无协程无 Mutex，单飞用一个布尔标志（本类的方法都在
 * UI 线程的事件循环上跑，读改标志之间没有真并发）。
 *
 * 状态推进全部经 EvidenceStore 落盘——进程被杀、App 切走再回来，队列能从磁盘恢复，
 * 不依赖内存里的任何东西（除了退避计时与 attempts 计数，这两样 iOS / 安卓同样不落盘）。
 */
export class UploadQueue {
  private readonly store: EvidenceStore
  private readonly uploader: Uploader
  private readonly backend: Backend
  private running: boolean = false
  /** 失败次数计数，纯内存、不落盘（lastError 只留最近一条原因，推不出次数）。 */
  private readonly attempts: Map<string, number> = new Map<string, number>()
  /** When a capture still being organized may be sent again; in memory, so a reopened app asks at once. */
  private readonly organizingNextAt: Map<string, number> = new Map<string, number>()
  private readonly backoff: Backoff = new Backoff()
  /** 队列里最近一次遇到 4010：AppModel 据此触发登出，本类不碰界面、不弹提示。 */
  private unauthorized: boolean = false

  progress: Map<string, number> = new Map<string, number>()
  onChange: (() => void) | null = null
  nextAutoKickAt: number = 0

  /**
   * dev-board#2949: the verified account of the current session, null when it cannot be verified now. Only that
   * account's captures are sent; null provider = no account gate (tests of unrelated behaviour).
   */
  private readonly account: (() => Promise<UploadAccount | null>) | null

  /** The maintenance sentence of the account's address, '' when it is up (dev-board#3198). */
  private readonly maintenance: () => string

  constructor(store: EvidenceStore, uploader: Uploader, backend: Backend,
    account: (() => Promise<UploadAccount | null>) | null = null, maintenance: () => string = (): string => '') {
    this.store = store
    this.uploader = uploader
    this.backend = backend
    this.account = account
    this.maintenance = maintenance
  }

  /**
   * 取走并清掉「队列撞过 4010」的标记。AppModel 每轮心跳消费一次——不清掉的话，
   * 重新登录之后还会被上一次的旧标记再踢出去一次。
   */
  consumeUnauthorized(): boolean {
    const hit: boolean = this.unauthorized
    this.unauthorized = false
    return hit
  }

  /** 启动一轮。已经在跑就直接返回 alreadyRunning，不排队叠加。 */
  async kick(): Promise<KickResult> {
    if (this.running) return KickResult.alreadyRunning
    this.running = true
    try {
      await this.recoverStale()
      if (this.maintenance().length === 0) await this.releaseScratchWithoutStorage()
      let account: UploadAccount | null = null
      while (true) {
        // Generation first, then the account: a sign-in in between fails the upload (generation) instead of
        // sending a capture checked against the old account.
        const generation: number = cloudGeneration()
        const gate: Gate = await this.gate()
        if (!gate.open) break
        account = gate.account
        // Nothing is sent during maintenance; the queue is started again when it is over.
        if (this.maintenance().length > 0) break
        const item: CaptureItem | null = await this.nextPending(account)
        if (item === null) break
        const ok: boolean = await this.uploadOne(item, generation)
        if (!ok) break
      }
      return (await this.hasActionableWaiting(account)) ? KickResult.hasMoreWaiting : KickResult.done
    } finally {
      this.running = false
    }
  }

  /** 周期性自愈：滞留/待传直接续跑；失败按退避到期才自动重排，不到期就什么也不做。 */
  async autoKick(): Promise<void> {
    if (this.running || this.maintenance().length > 0) return
    let due: boolean = false
    for (const id of Array.from(this.organizingNextAt.keys())) {
      if (!this.organizingLater(id)) { this.organizingNextAt.delete(id); due = true }
    }
    if (due) this.emit()   // sent again now, or past its time and shown as such
    const items: CaptureItem[] = await this.store.loadAllAccounts()
    const hasFailed: boolean = items.some((i: CaptureItem): boolean => i.state === TransferState.failed)
    const hasWork: boolean = items.some((i: CaptureItem): boolean =>
      i.state === TransferState.waiting || i.state === TransferState.uploading)
    if (hasFailed && Date.now() >= this.nextAutoKickAt) {
      await this.autoRetryFailed()
      return
    }
    if (hasWork) await this.kick()
  }

  /** Pause every pending capture until the user retries (cloud access resumed in Settings). */
  async pauseCloudUploads(): Promise<void> {
    const items: CaptureItem[] = await this.store.loadAllAccounts()
    for (const item of items) if (item.state === TransferState.waiting || item.state === TransferState.uploading || item.state === TransferState.failed) {
      await this.store.updateState(item.id, TransferState.failed, 0, null, true)
    }
    this.emit()
  }

  /**
   * What a manual retry of `ids` (null = all) would do (dev-board#2949). Throws when the account of this session
   * cannot be verified: a retry must not send captures without knowing whose they go to.
   */
  async retryPlan(ids: string[] | null): Promise<RetryPlan> {
    const gate: Gate = await this.gate()
    if (!gate.open) throw this.notNow('queue.accountUnverified')
    return await this.store.retryPlan(ids, gate.account)
  }

  /**
   * Manual retry, regardless of backoff and attempts; clears the pause of the captures retried. `confirmed` = the
   * user accepted `plan.account` for the captures without a recorded account. Throws if the account changed since
   * the plan was shown.
   */
  async retry(plan: RetryPlan, confirmed: boolean): Promise<void> {
    const gate: Gate = await this.gate()
    if (!gate.open) throw this.notNow('queue.retryAccountChanged')
    if (!sameAccount(gate.account, plan.account)) throw new ApiError(1, tr('queue.retryAccountChanged'))
    const queued: string[] = await this.store.retry(plan, confirmed)
    for (const id of queued) {
      this.attempts.delete(id)
      this.organizingNextAt.delete(id)
    }
    if (queued.length > 0) this.emit()
    await this.kick()
  }

  /**
   * 对停在中转区的影像查投递回执。查询失败静默返回——回执只是状态汇报，不该产生任何打扰。
   * 返回未投递件的中转区到期时刻（键 clientMediaId 小写），队列页拿去做到期提醒。
   *
   * Only asks about the current account's own captures, plus those with no recorded account (dev-board#3091): the
   * server answers for the signed-in account's own receipts only, so a receipt proves the capture is this account's.
   * An answer that arrives after the account changed is dropped.
   */
  async checkDelivered(): Promise<Map<string, string>> {
    const expiry: Map<string, string> = new Map<string, string>()
    if (this.maintenance().length > 0) return expiry
    const gate: Gate = await this.gate()
    if (!gate.open) return expiry
    const owner: UploadAccount | null = gate.account
    const items: CaptureItem[] = await this.store.loadAllAccounts()
    const mine: CaptureItem[] = items.filter((i: CaptureItem): boolean =>
      i.state === TransferState.uploaded && (owner === null || i.accountScope === owner.scope))
    const unrecorded: CaptureItem[] = owner === null ? [] : items.filter((i: CaptureItem): boolean =>
      i.accountScope === null && (i.state === TransferState.uploaded || i.state === TransferState.arrived) &&
      !this.askedUnrecorded.has(owner.scope + '|' + i.id))
    const asked: CaptureItem[] = mine.concat(unrecorded)
    if (asked.length === 0) return expiry
    let changed: boolean = false
    for (let start: number = 0; start < asked.length; start += STATUS_BATCH) {
      const batch: CaptureItem[] = asked.slice(start, start + STATUS_BATCH)
      const ids: string[] = batch.map((i: CaptureItem): string => i.manifest.clientMediaId)
      let statuses: MediaStatus[]
      try {
        statuses = await this.backend.mediaStatus(ids)
      } catch (e) {
        hilog.info(DOMAIN, TAG, 'mediaStatus skipped: %{public}s', messageOf(e))
        continue
      }
      const byId: Map<string, MediaStatus> = new Map<string, MediaStatus>()
      for (const s of statuses) byId.set(s.clientMediaId.toLowerCase(), s)
      if (owner !== null) {
        const after: Gate = await this.gate()
        if (!sameAccount(owner, after.account)) return new Map<string, string>()
        const old: CaptureItem[] = batch.filter((i: CaptureItem): boolean => i.accountScope === null)
        const proven: string[] = old.filter((i: CaptureItem): boolean =>
          byId.has(i.manifest.clientMediaId.toLowerCase())).map((i: CaptureItem): string => i.id)
        if (proven.length > 0 && await this.store.claimAccount(proven, owner.scope) > 0) changed = true
        for (const i of old) this.askedUnrecorded.add(owner.scope + '|' + i.id)
      }
      for (const item of batch) {
        const key: string = item.manifest.clientMediaId.toLowerCase()
        const st: MediaStatus | undefined = byId.get(key)
        if (st === undefined) continue
        const merged: StatusMerge = TransferStateOps.applyingStatus(
          item.state, st.delivered, st.waitingSeconds, st.expiresAt === undefined ? null : st.expiresAt)
        if (merged.state !== item.state) {
          await this.store.updateState(item.id, merged.state, 1, null)
          changed = true
        }
        if (merged.expiresAt !== null) expiry.set(key, merged.expiresAt)
      }
    }
    if (changed) this.emit()
    return expiry
  }

  /** Captures without a recorded account the server was already asked about for an account, once per run. */
  private readonly askedUnrecorded: Set<string> = new Set<string>()

  // ---- 内部 ----

  /** Why the account cannot be known now: maintenance if that is it, else the given line. */
  private notNow(key: string): Error {
    const line: string = this.maintenance()
    return line.length > 0 ? new MaintenanceError(line) : new ApiError(1, tr(key))
  }

  /**
   * 滞留的「传输中」= 上一次进程死在上传半路。串行队列走到这里没有任何在途上传，
   * 所以此刻所有 uploading 都是尸体——按契约的 app_launch 回拨重传，
   * 幂等键（clientMediaId）保证服务端不产生重复件。
   */
  private async recoverStale(): Promise<void> {
    // 系统任务表里的残留同理：单飞走到这里没有在途上传，留着的都是上次进程的尸体
    await this.uploader.sweepStale()
    const items: CaptureItem[] = await this.store.loadAllAccounts()
    const stale: CaptureItem[] = items.filter((i: CaptureItem): boolean => i.state === TransferState.uploading)
    for (const s of stale) {
      const attempts: number = this.attemptsOf(s.id)
      await this.store.updateState(s.id, TransferStateOps.recovered(s.state, attempts), 0, null)
    }
    if (stale.length > 0) this.emit()
  }

  /**
   * 临时项目 is cloud-only: without persistent cloud storage the server refuses it, so those captures
   * go back to the phone instead of failing. Asked only when such an item is pending (incl. failed).
   * Only the verified account's own captures are probed for and released (dev-board#2949): the answer is about
   * that account, so it is dropped when the account changed while asking.
   */
  private async releaseScratchWithoutStorage(): Promise<void> {
    const before: Gate = await this.gate()
    if (!before.open) return
    const owner: UploadAccount | null = before.account
    const items: CaptureItem[] = await this.store.loadAllAccounts()
    const ids: string[] = items.filter((i: CaptureItem): boolean =>
      i.project !== null && (i.project.isDefault === true || i.project.projectType === 'SCRATCH') &&
      (i.state === TransferState.waiting || i.state === TransferState.failed) &&
      (owner === null || sendableFor(i, owner))).map((i: CaptureItem): string => i.id)
    if (ids.length === 0) return
    try {
      if (await this.backend.persistentCloudWritable()) return
    } catch (e) {
      if (e instanceof MaintenanceError) return   // not an answer: nothing is given back to the phone
      throw e as Error
    }
    if (owner !== null) {
      const after: Gate = await this.gate()
      if (!sameAccount(owner, after.account)) return
    }
    if (await this.store.unassignScratch(ids) > 0) this.emit()
  }

  /**
   * 目标项目按件走；没记项目的件跳过（等旧记录被用户手动归类）。
   * 先传最早拍的：loadAllAccounts 按拍摄时间降序，取最后一个即最早。
   */
  private async nextPending(account: UploadAccount | null): Promise<CaptureItem | null> {
    const items: CaptureItem[] = await this.store.loadAllAccounts()
    const pending: CaptureItem[] = items.filter((i: CaptureItem): boolean =>
      this.maySend(i, account))
    return pending.length === 0 ? null : pending[pending.length - 1]
  }

  private maySend(i: CaptureItem, account: UploadAccount | null): boolean {
    return !i.cloudResumeRequired && i.state === TransferState.waiting && i.project !== null &&
      (account === null || sendableFor(i, account)) && !organizingHeld(i.organizingSince, Date.now()) && !this.organizingLater(i.id)
  }

  private organizingLater(id: string): boolean {
    const at: number | undefined = this.organizingNextAt.get(id)
    return at !== undefined && Date.now() < at
  }

  private async hasActionableWaiting(account: UploadAccount | null): Promise<boolean> {
    if (this.account !== null && account === null) return false
    const items: CaptureItem[] = await this.store.loadAllAccounts()
    return items.some((i: CaptureItem): boolean =>
      this.maySend(i, account))
  }

  /**
   * The account gate. Open with null account when there is no gate. With a gate, the verified account; its
   * captures taken in this same session before it was verified are recorded as its own first.
   */
  private async gate(): Promise<Gate> {
    const provider: (() => Promise<UploadAccount | null>) | null = this.account
    if (provider === null) return { open: true, account: null }
    let account: UploadAccount | null = null
    try {
      account = await provider()
    } catch (e) {
      hilog.info(DOMAIN, TAG, 'upload account unavailable: %{public}s', messageOf(e))
    }
    if (account === null) return { open: false, account: null }
    if (await this.store.claimAccount(null, account.scope, account.session) > 0) this.emit()
    return { open: true, account: account }
  }

  /** 一件的上传。成功或还在整理 true；失败/未授权 false——调用方据此 break，弱网下不把后面几条也挤掉。 */
  private async uploadOne(item: CaptureItem, generation: number): Promise<boolean> {
    const project: RelayProject | null = item.project
    if (project === null) return false
    await this.store.updateState(item.id, TransferState.uploading, 0, null)
    this.progress.set(item.id, 0)
    this.emit()
    try {
      const fileName: string = uploadFileName(item.kind, item.capturedAtMs(), item.id)
      await this.uploader.upload(item, project, fileName, (p: number): void => {
        this.progress.set(item.id, p)
        this.emit()
      }, generation)
      // 进了中转区 ≠ 到了电脑：真正的 arrived 由 checkDelivered 按回执改
      await this.store.updateState(item.id, TransferState.uploaded, 1, null)
      this.attempts.delete(item.id)
      this.backoff.reset()
      this.progress.delete(item.id)
      this.emit()
      return true
    } catch (e) {
      if (e instanceof UploadAccountChanged || e instanceof MaintenanceError) {
        // Not a failure: the account changed after the pick and the capture waits for its own account, or the service
        // is under maintenance and it waits for the end of that.
        await this.store.updateState(item.id, TransferState.waiting, 0, null)
        this.progress.delete(item.id)
        this.emit()
        return false
      }
      if (e instanceof CaptureOrganizingError) {
        // Not a failure and not counted; it says nothing about the others, so they go on.
        const since: number = await this.store.recordOrganizing(item.id)
        this.organizingNextAt.set(item.id, Date.now() + organizingDelay(since, Date.now()))
        this.progress.delete(item.id)
        this.emit()
        return true
      }
      if (e instanceof Unauthorized) {
        this.unauthorized = true
        await this.recordFailure(item.id, messageOf(e), false)
      } else {
        await this.recordFailure(item.id, messageOf(e), true, e instanceof ApiError && (e as ApiError).code === 502)
      }
      return false
    }
  }

  /** 原因照实落盘——队列页要显示「为什么失败」，光一个红点用户没法自救。 */
  private async recordFailure(id: string, message: string, backoff: boolean, gateway: boolean = false): Promise<void> {
    // A 502 has its own count, on disk (dev-board#3198); no network and the rest keep theirs in memory.
    if (gateway) {
      await this.store.recordGatewayFailure(id, message)
    } else {
      this.attempts.set(id, this.attemptsOf(id) + 1)
      await this.store.updateState(id, TransferState.failed, 0, message)
    }
    this.progress.delete(id)
    if (backoff) {
      this.backoff.onFailure(Date.now())
      this.nextAutoKickAt = this.backoff.nextAt
    }
    this.emit()
  }

  /**
   * 自动重排：走契约的 retry_auto 事件与 guard（attempts <= maxAutoRetries），
   * 超过次数的件留在 failed，等用户手动 retry()。只动当前账号的件（dev-board#2949）。
   */
  private async autoRetryFailed(): Promise<void> {
    const gate: Gate = await this.gate()
    if (!gate.open) return
    const account: UploadAccount | null = gate.account
    const items: CaptureItem[] = await this.store.loadAllAccounts()
    const failed: CaptureItem[] = items.filter((i: CaptureItem): boolean => !i.cloudResumeRequired && !i.gatewayExhausted &&
      i.state === TransferState.failed && (account === null || sendableFor(i, account)))
    let any: boolean = false
    for (const f of failed) {
      const next: TransferState | null = TransferStateOps.next(f.state, TransferEvent.retryAuto, this.attemptsOf(f.id))
      if (next === TransferState.waiting) {
        await this.store.updateState(f.id, TransferState.waiting, 0, null)
        any = true
      }
    }
    if (any) this.emit()
    await this.kick()
  }

  private attemptsOf(id: string): number {
    const n: number | undefined = this.attempts.get(id)
    return n === undefined ? 0 : n
  }

  private emit(): void {
    const cb: (() => void) | null = this.onChange
    if (cb !== null) cb()
  }
}
