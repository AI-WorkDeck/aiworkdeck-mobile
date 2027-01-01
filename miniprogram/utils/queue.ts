/**
 * 单飞上传队列 —— 拍摄 → 留底 → 上传 → 等桌面端接收 的全部状态机。
 *
 * 契约见 docs/specs/2026-08-20-miniprogram-real-api.md §3。持久化在
 * wx.setStorageSync('awd.queue', QueueItem[])，每次变更都落盘并通知订阅者，
 * 页面（index/queue）靠 subscribe 刷新，不自己维护一份队列状态。
 *
 * 轮询节奏由页面控制（onShow 起 5 秒间隔、onHide 清定时器），这里只提供
 * pollStatus() 单次查询。
 */

import { ApiError, MaintenanceError, CaptureOrganizingError, getSession, mediaStatus, uploadMedia, uuid, type MediaStatus, type RelayProject, type CaptureOrganization, personalAccountScope, persistentCloudWritable, isScratchProject, captureSessionTag, ensureAccountScope } from './api'
import { projectId, tallyOf, type Tally } from './phase'
import { recover, applyStatus } from './transition'
import { t } from './i18n'
import { maintenanceText, subscribeMaintenance } from './maintenance'
import { organizingDelay, organizingHeld } from './organizing'
import { RETRY_DELAYS_MS, MAX_AUTO_RETRIES, type QueueState } from './contract/states'

export type { QueueState } from './contract/states'

const STORAGE_KEY = 'awd.queue'

export interface QueueItem {
  cloudResumeRequired?: boolean
  /** The account signed in when it was captured (dev-board#2949); only that account uploads it. */
  accountScope?: string | null
  /** Random tag of the sign-in, kept only while the account was not yet known; that sign-in claims it later. */
  captureSession?: string
  /** Taken with nobody signed in: whoever uses this phone sees it, until an account files it (dev-board#3091). */
  guest?: boolean
  organization?: CaptureOrganization
  organizationScope?: string | null
  /** uuid()，幂等键，重传不产生重复件 */
  clientMediaId: string
  /** 照片_20260820_141516.jpg / 录像_20260820_141516_段1.mp4 / 录音_20260820_141516_段1.mp3 */
  fileName: string
  mediaType: 'image' | 'video' | 'audio'
  /** saveFile 后的沙盒路径；saveFile 失败时是临时路径 */
  filePath: string
  saved: boolean
  deviceId: string
  projectKey: string
  projectUid?: string
  projectName: string
  /** Destination is the cloud scratch project (临时项目), which needs persistent cloud storage. */
  projectScratch?: boolean
  /** ISO8601 */
  capturedAt: string
  state: QueueState
  errorMessage?: string
  /** uploaded 态由 status 轮询回填 */
  waitingSeconds?: number
  /** 中转区到期时刻（ISO 本地时间字符串），uploaded 未抵达件由 status 轮询回填 */
  expiresAt?: string
  /** 录像/录音分段序号，从 1 起 */
  segmentIndex?: number
  /** Date.now()，列表排序与显示 HH:mm 用 */
  createdAt: number
  /** 已失败的次数，超过 MAX_AUTO_RETRIES 后不再自动重试，只留手动 retry() */
  attempts?: number
  /** 上传收到 502 的次数，单独计（dev-board#3198）：超过 MAX_AUTO_RETRIES 就停下，手动 retry() 清零 */
  gatewayFailures?: number
  /** 第一次被告知「还在整理」的时刻（dev-board#3198）；手动 retry() 清掉 */
  organizingSince?: number
}

// ---------- 持久化 + 订阅通知 ----------

const listeners: Array<() => void> = []
const savingIds = new Set<string>()

export function subscribe(cb: () => void): () => void {
  listeners.push(cb)
  return () => {
    const idx = listeners.indexOf(cb)
    if (idx >= 0) listeners.splice(idx, 1)
  }
}

function notify(): void {
  listeners.forEach((cb) => cb())
}

/**
 * Every capture on this phone, of every account. Only for work nobody sees (sending, recovering, counting);
 * whatever a page shows goes through [listItems] (dev-board#3091). Not exported on purpose.
 */
function readItems(): QueueItem[] {
  const v = wx.getStorageSync(STORAGE_KEY)
  return Array.isArray(v) ? (v as QueueItem[]) : []
}

function writeItems(items: QueueItem[]): void {
  wx.setStorageSync(STORAGE_KEY, items)
  notify()
}

function updateItem(clientMediaId: string, mutate: (item: QueueItem) => void): boolean {
  const items = readItems()
  const item = items.find((it) => it.clientMediaId === clientMediaId)
  if (!item) return false
  mutate(item)
  if (item.cloudResumeRequired) { item.state = 'failed'; item.errorMessage = t('postpaid.uploadPaused') }
  writeItems(items)
  return true
}

// ---------- 查询 ----------

/** Who a capture belongs to, taken when it starts: a recording saved after signing out still belongs to who made it. */
export type CaptureOwner = Pick<QueueItem, 'accountScope' | 'captureSession' | 'guest'>
export function captureOwner(): CaptureOwner {
  const accountScope = personalAccountScope()
  if (accountScope) return { accountScope }
  const captureSession = captureSessionTag()
  return captureSession ? { captureSession } : { guest: true }
}

/** Why a capture is not shown (dev-board#3091): only a number is given, never a name or a picture. */
type Hidden = 'otherAccount' | 'verifying' | 'signedOut' | 'unrecorded'

const VIEWED_KEY = 'awd.viewedOldCaptures'
/** Old captures the user chose to view, by account; signed out they are kept apart. Never a blanket permission. */
function viewedIds(viewer: string): string[] {
  const all = wx.getStorageSync(VIEWED_KEY)
  const ids = all && typeof all === 'object' ? (all as Record<string, unknown>)[viewer] : null
  return Array.isArray(ids) ? ids as string[] : []
}

/** The one rule for what may be shown; read once per query, so a page never mixes two accounts. */
function visibility(): (it: QueueItem) => Hidden | null {
  const account = personalAccountScope()
  const tag = captureSessionTag()
  const viewed = new Set(tag && !account ? [] : viewedIds(account ?? 'guest'))
  return (it) => {
    if (it.accountScope) return it.accountScope === account ? null : !tag ? 'signedOut' : account ? 'otherAccount' : 'verifying'
    if (it.guest || (tag && it.captureSession === tag) || viewed.has(it.clientMediaId)) return null
    if (!tag) return it.captureSession ? 'signedOut' : 'unrecorded'
    return account ? 'unrecorded' : 'verifying'
  }
}
function visibleItems(): QueueItem[] {
  const hidden = visibility()
  return readItems().filter((it) => hidden(it) === null)
}

/** How many captures on this phone are not shown, by reason. */
export function hiddenCounts(): Record<Hidden, number> {
  const counts = { otherAccount: 0, verifying: 0, signedOut: 0, unrecorded: 0 }
  const hidden = visibility()
  for (const it of readItems()) { const why = hidden(it); if (why) counts[why]++ }
  return counts
}

/** The old captures with no recorded account, and who is asking; pass it to [viewUnrecorded] once the user agreed. */
export function unrecordedCaptures(): { viewer: string; ids: string[] } {
  const hidden = visibility()
  return { viewer: personalAccountScope() ?? 'guest', ids: readItems().filter((it) => hidden(it) === 'unrecorded').map((it) => it.clientMediaId) }
}
/** Shows exactly those captures to that account. Their owner stays unrecorded: uploading still asks each time. */
export function viewUnrecorded(asked: { viewer: string; ids: string[] }): void {
  if ((personalAccountScope() ?? 'guest') !== asked.viewer) return
  const all = wx.getStorageSync(VIEWED_KEY)
  wx.setStorageSync(VIEWED_KEY, { ...(all && typeof all === 'object' ? all : {}), [asked.viewer]: Array.from(new Set([...viewedIds(asked.viewer), ...asked.ids])) })
  notify()
}

/** The project to look at so that at least one of these captures is on the page: the one on the page if it has one, else that of the newest. */
export function projectShowing(ids: string[], viewing: string): string | null {
  const asked = listItems().filter((it) => ids.includes(it.clientMediaId))
  if (!asked.length) return null
  return asked.some((it) => projectId(it) === viewing) ? viewing : projectId(asked[0])
}

/** 新 → 旧。给 projectId 则只要该项目的。只含当前账号能看的（dev-board#3091）。 */
export function listItems(projectIdFilter?: string): QueueItem[] {
  return visibleItems()
    .filter((it) => !projectIdFilter || projectId(it) === projectIdFilter)
    .sort((a, b) => b.createdAt - a.createdAt)
}

/** 三段计数，只数一个项目——进度跟着项目走。 */
export function tallyFor(projectIdFilter: string): Tally {
  return tallyOf(listItems(projectIdFilter).filter(isAssigned))
}

/** 别的项目里还没落盘的件数。队列页末尾提一句，免得它们被完全藏起来。 */
export function otherPendingCount(projectIdFilter: string): number {
  return visibleItems().filter((it) => isAssigned(it) && projectId(it) !== projectIdFilter && it.state !== 'arrived').length
}

/** 用户主动删除：原图（留底文件）与记录一起删。记录留着而图没了，图集里会出现永远打不开的空格。 */
export function removeItems(ids: string[]): void {
  const visible = new Set(visibleItems().map((it) => it.clientMediaId))
  const set = new Set(ids.filter((id) => visible.has(id)))
  const items = readItems()
  for (const it of items) {
    if (set.has(it.clientMediaId) && it.saved) removeSavedFile(it.filePath)
  }
  writeItems(items.filter((it) => !set.has(it.clientMediaId)))
}

/** Missing transport identity means local Unassigned media, never a server project. */
export function isAssigned(item: Pick<QueueItem, 'deviceId' | 'projectKey'>): boolean {
  return !!item.deviceId && !!item.projectKey
}

/** 能不能指定归属：图集长按只在这里为真时才去选项目，免得选完才告诉用户「不能移」。 */
export function canAssign(item: QueueItem): boolean {
  return !item.deviceId && !item.projectKey && !item.projectUid && item.state === 'waiting' && (item.attempts ?? 0) === 0
}

/** Assignment is one-way: an existing destination, even before upload, is immutable here. */
export function assignCapture(id: string, project: RelayProject): boolean {
  if (!project.deviceId || !project.key) return false
  const items = readItems()
  const item = items.find(it => it.clientMediaId === id)
  if (!item || !canAssign(item) || visibility()(item) !== null) return false
  Object.assign(item, { deviceId: project.deviceId, projectKey: project.key,
    projectUid: project.projectUid, projectName: project.name, projectScratch: isScratchProject(project) || undefined })
  // Taken signed out: whoever files it owns it from here on.
  if (item.guest) { delete item.guest; Object.assign(item, captureOwner()) }
  writeItems(items)
  processQueue()
  return true
}

// ---------- 文件名 ----------

function pad2(n: number): string {
  return n < 10 ? '0' + n : String(n)
}

function fileNameFor(mediaType: 'image' | 'video' | 'audio', at: Date, segmentIndex?: number): string {
  const stamp =
    `${at.getFullYear()}${pad2(at.getMonth() + 1)}${pad2(at.getDate())}_` +
    `${pad2(at.getHours())}${pad2(at.getMinutes())}${pad2(at.getSeconds())}`
  const seg = t('file.segmentSuffix', { n: segmentIndex ?? 1 })
  if (mediaType === 'image') {
    return `${t('file.prefix.photo')}_${stamp}.jpg`
  }
  if (mediaType === 'audio') {
    return `${t('file.prefix.voice')}_${stamp}_${seg}.mp3`
  }
  return `${t('file.prefix.video')}_${stamp}_${seg}.mp4`
}

// ---------- 入队 ----------

let lastEnqueued = 0
/** 最近一件入队的时刻；页面据此分清「录完了」与「没录起来」。 */
export function lastEnqueuedAt(): number { return lastEnqueued }

/**
 * 尝试用 FileSystemManager.saveFile 把临时文件留底到沙盒（不进相册，D4）；
 * 拍摄用的 tempFilePath 在当次运行结束后可能被系统回收，留底失败就继续用
 * 临时路径上传（saved 保持 false，不阻塞流程）。
 */
export function enqueueCapture(
  tempFilePath: string,
  mediaType: 'image' | 'video' | 'audio',
  project: RelayProject | null,
  segmentIndex?: number,
  onSaved?: (saved: boolean) => void,
  owner: CaptureOwner = captureOwner(),
): QueueItem {
  const now = new Date()
  const item: QueueItem = {
    clientMediaId: uuid(),
    fileName: fileNameFor(mediaType, now, segmentIndex),
    mediaType,
    filePath: tempFilePath,
    saved: false,
    deviceId: project?.deviceId ?? '',
    projectKey: project?.key ?? '',
    projectUid: project?.projectUid,
    projectName: project?.name ?? t('library.unknownProject'),
    projectScratch: isScratchProject(project) || undefined,
    capturedAt: now.toISOString(),
    state: 'waiting',
    segmentIndex,
    createdAt: now.getTime(),
    ...owner,
  }

  lastEnqueued = now.getTime()
  savingIds.add(item.clientMediaId)
  const items = readItems()
  items.push(item)
  writeItems(items)

  let reported = false
  const report = (saved: boolean) => {
    if (reported) return
    reported = true
    savingIds.delete(item.clientMediaId)
    if (!saved && !project && mediaType !== 'audio' && readItems().some(it => it.clientMediaId === item.clientMediaId)) {
      // Signed out there is no project to assign it to: only capturing again helps.
      const message = t(getSession() ? 'capture.saveFailed' : 'capture.notSaved')
      try { updateItem(item.clientMediaId, it => { it.errorMessage = message }) } catch { /* Still show the failure if metadata cannot be written. */ }
      wx.showModal({ title: t('capture.notSavedTitle'), content: message, showCancel: false })
    }
    onSaved?.(saved)
  }
  try {
    wx.getFileSystemManager().saveFile({
      tempFilePath,
      success: (res) => {
        try {
          const retained = updateItem(item.clientMediaId, (it) => {
            it.filePath = res.savedFilePath
            it.saved = true
          })
          if (!retained) {
            removeSavedFile(res.savedFilePath)
            report(false)
            return
          }
        } catch { report(false); return }
        report(true)
        processQueue()
      },
      fail: () => {
        // 留底失败：保持临时路径继续（saved 已是 false），不影响上传。
        report(false)
        processQueue()
      },
    })
  } catch {
    report(false)
    processQueue()
  }

  return item
}

// ---------- 上传（单飞） ----------

let uploading = false
/** 还在整理的件，下一次最早什么时候再发。只在内存里：重新打开就马上再问一次。 */
const organizingNextAt = new Map<string, number>()

/** 失败后延迟回拨成 waiting 再续队列；不是忙循环。 */
function scheduleRetry(clientMediaId: string, attempts: number): void {
  const delay = RETRY_DELAYS_MS[attempts - 1]
  setTimeout(() => {
    updateItem(clientMediaId, (it) => {
      if (it.state === 'failed' && !it.cloudResumeRequired) it.state = 'waiting'
    })
    processQueue()
  }, delay)
}

/**
 * 启动恢复（app.onLaunch 调一次）：单飞锁只在内存里，上次运行在上传途中被杀的话
 * 条目会永远卡在 uploading 态——回拨成 waiting 接着传。未登录时不动队列，
 * 免得启动期就触发 4010 跳转，登录后守门页面自然会带起 processQueue。
 */
export function recoverOnLaunch(): void {
  const items = readItems()
  let changed = false
  for (const it of items) {
    const stopped = it.state === 'failed' && (it.gatewayFailures ?? 0) > MAX_AUTO_RETRIES
    const to = it.cloudResumeRequired || stopped ? 'failed' : recover(it.state, it.attempts ?? 0)
    if (to !== it.state) { it.state = to; changed = true }
  }
  if (changed) writeItems(items)
  if (getSession()) processQueue()
}

// 临时项目 is cloud-only: without persistent cloud storage the server refuses it, so those captures
// go back to the phone as unassigned instead of failing. Checked only when such an item of the verified
// account is pending; the answer is that account's entitlement and only ever applies to its own captures.
let scratchAllowed: { account: string; until: number } | null = null
let scratchChecking = false
let accountChecking = false
let accountCheckAfter = 0
// A failed account check is asked again on its own a few times, and whenever the network comes back,
// only while a capture is ready to go. Stopped once the account is known, nothing is pending, or the queue page unloads.
let accountRechecks = 0
let accountRecheckTimer: ReturnType<typeof setTimeout> | null = null
let watchingNetwork = false
function readyCapture(): boolean {
  return readItems().some((it) => it.state === 'waiting' && !!it.accountScope && isAssigned(it))
}
function recheckAccountNow(): void {
  if (personalAccountScope()) return
  if (!readyCapture()) { stopAccountRecheck(); return }
  accountCheckAfter = 0
  processQueue()
}
function onNetworkBack(res: { isConnected: boolean }): void {
  if (res.isConnected) recheckAccountNow()
}
function recheckAccountSoon(): void {
  if (!readyCapture()) { stopAccountRecheck(); return }
  if (!watchingNetwork && typeof wx.onNetworkStatusChange === 'function') {
    watchingNetwork = true
    wx.onNetworkStatusChange(onNetworkBack)
  }
  if (accountRecheckTimer || accountRechecks >= 5) return
  accountRechecks++
  accountRecheckTimer = setTimeout(() => { accountRecheckTimer = null; recheckAccountNow() }, 60_000)
}
/** Cancels the pending recheck and the network listener; the next failed check starts them again. */
export function stopAccountRecheck(): void {
  if (accountRecheckTimer) { clearTimeout(accountRecheckTimer); accountRecheckTimer = null }
  // Same function object as registered (the typings declare the off-listener with a narrower result type).
  if (watchingNetwork && typeof wx.offNetworkStatusChange === 'function') wx.offNetworkStatusChange(onNetworkBack as unknown as WechatMiniprogram.OffNetworkStatusChangeCallback)
  watchingNetwork = false
}
function pendingScratch(it: QueueItem, account: string): boolean {
  return !!it.projectScratch && it.accountScope === account && (it.state === 'waiting' || it.state === 'failed') && !savingIds.has(it.clientMediaId)
}
/** No copy flow here, so a released item is fully reset and can be filed again from the gallery. */
function releaseScratch(account: string): void {
  const items = readItems()
  let changed = false
  for (const it of items) if (pendingScratch(it, account)) {
    Object.assign(it, { deviceId: '', projectKey: '', projectUid: undefined, projectName: t('library.unknownProject'),
      projectScratch: undefined, state: 'waiting', errorMessage: undefined, attempts: 0, gatewayFailures: undefined, organizingSince: undefined, cloudResumeRequired: undefined })
    changed = true
  }
  if (changed) writeItems(items)
}

/** 逐个（单飞）把 waiting → uploading → uploaded；失败 → failed，继续下一个。 */
export function processQueue(): void {
  // Under maintenance everything stays waiting; the subscription below starts the queue again.
  if (maintenanceText()) return
  // Signed out nothing is sent (api.ts refuses it anyway); captures stay waiting until sign-in.
  if (uploading || scratchChecking || accountChecking || !getSession()) return
  const account = personalAccountScope()
  if (!account) {
    // An older version kept the session without the account: ask once a minute, send nothing meanwhile.
    if (Date.now() < accountCheckAfter) return
    accountChecking = true
    ensureAccountScope().then((scope) => {
      accountChecking = false
      if (!scope) { accountCheckAfter = Date.now() + 60_000; recheckAccountSoon(); return }
      notify()
      processQueue()
    })
    return
  }
  stopAccountRecheck()
  accountRechecks = 0
  accountCheckAfter = 0
  claimCaptures(account)
  const all = readItems()
  const scratchKnown = scratchAllowed !== null && scratchAllowed.account === account && Date.now() < scratchAllowed.until
  if (!scratchKnown && all.some((it) => pendingScratch(it, account))) {
    scratchChecking = true
    persistentCloudWritable().then((ok) => {
      scratchChecking = false
      // Another account signed in meanwhile: this answer is not about its captures.
      if (personalAccountScope() === account) {
        if (ok) scratchAllowed = { account, until: Date.now() + 60_000 }
        else releaseScratch(account)
      }
      processQueue()
    }, () => { scratchChecking = false }) // Under maintenance: unknown, the capture keeps its project.
    return
  }
  const next = all.find((it) => !it.cloudResumeRequired && it.state === 'waiting' && isAssigned(it) && !savingIds.has(it.clientMediaId) && holdOf(it, account) === null && (organizingNextAt.get(it.clientMediaId) ?? 0) <= Date.now())
  if (!next) return

  uploading = true
  updateItem(next.clientMediaId, (it) => {
    it.state = 'uploading'
    it.errorMessage = undefined
  })

  const organizationScope = personalAccountScope()
  const organizationSession = getSession()
  uploadMedia({
    filePath: next.filePath,
    deviceId: next.deviceId,
    projectKey: next.projectKey,
    clientMediaId: next.clientMediaId,
    fileName: next.fileName,
    mediaType: next.mediaType,
    capturedAt: next.capturedAt,
    accountScope: account,
  })
    .then((organization) => {
      updateItem(next.clientMediaId, (it) => {
        it.state = 'uploaded'
        it.organizingSince = undefined
        if (organization && organizationSession === getSession() && organizationScope === personalAccountScope()) { it.organization = organization; it.organizationScope = organizationScope }
      })
      uploading = false
      processQueue()
    })
    .catch((e: unknown) => {
      uploading = false
      if (e instanceof ApiError && e.code === 4010) {
        // The sign-in this one was sent with has ended; the capture waits for its owner. api.ts signed out if that
        // was the current one (then nothing more is sent), otherwise the next account's queue goes on.
        updateItem(next.clientMediaId, (it) => { if (it.state === 'uploading') it.state = 'waiting' })
        processQueue()
        return
      }
      if (e instanceof MaintenanceError) {
        // Not a failure of this capture: no attempt is counted, it goes again once maintenance is over.
        updateItem(next.clientMediaId, (it) => { if (it.state === 'uploading') it.state = 'waiting' })
        return
      }
      if (e instanceof CaptureOrganizingError) {
        // Its first upload is still being organized: not a failure and not counted, the same capture goes again later.
        const since = next.organizingSince ?? Date.now()
        updateItem(next.clientMediaId, (it) => { if (it.state === 'uploading') { it.state = 'waiting'; it.organizingSince = since } })
        if (!organizingHeld(since)) {
          const delay = organizingDelay(since)
          const at = Date.now() + delay
          organizingNextAt.set(next.clientMediaId, at)
          setTimeout(() => {
            if (organizingNextAt.get(next.clientMediaId) === at) organizingNextAt.delete(next.clientMediaId)
            notify(); processQueue()
          }, delay)
        }
        processQueue()
        return
      }
      const gateway = e instanceof ApiError && e.uploadGateway
      const attempts = ((gateway ? next.gatewayFailures : next.attempts) ?? 0) + 1
      updateItem(next.clientMediaId, (it) => {
        it.state = 'failed'
        it.errorMessage = gateway && attempts > MAX_AUTO_RETRIES ? t('queue.notUploaded') : e instanceof Error ? e.message : t('state.failed')
        if (gateway) it.gatewayFailures = attempts
        else it.attempts = attempts
      })
      if (attempts <= MAX_AUTO_RETRIES) {
        scheduleRetry(next.clientMediaId, attempts)
      }
      processQueue()
    })
}

subscribeMaintenance((text) => {
  if (text) return
  accountCheckAfter = 0
  processQueue()
})

export function pauseCloudUploads(): void {
  const items = readItems()
  for (const item of items) if (['waiting', 'uploading', 'failed'].includes(item.state)) {
    item.cloudResumeRequired = true; item.state = 'failed'; item.errorMessage = t('postpaid.uploadPaused')
  }
  writeItems(items)
}

/** A sign-in that was not yet confirmed claims what it captured once the server names its account. */
function claimCaptures(account: string): void {
  const tag = captureSessionTag()
  if (!tag) return
  const items = readItems()
  let changed = false
  for (const it of items) if (!it.accountScope && it.captureSession === tag) { it.accountScope = account; delete it.captureSession; changed = true }
  if (changed) writeItems(items)
}

/** Why one capture is not sent now (dev-board#2949). Only that capture waits; others go ahead. */
export type UploadHold = 'unassigned' | 'otherAccount' | 'confirmAccount' | 'verifyingAccount' | 'organizing'
export function holdOf(item: QueueItem, account: string | null): UploadHold | null {
  if (!isAssigned(item)) return 'unassigned'
  if (!item.accountScope) return 'confirmAccount'
  if (!account) return 'verifyingAccount'
  if (item.accountScope !== account) return 'otherAccount'
  return item.state === 'waiting' && organizingHeld(item.organizingSince) ? 'organizing' : null
}
export function holdMessage(hold: UploadHold | null): string {
  return hold === 'otherAccount' ? t('queue.otherAccount') : hold === 'confirmAccount' ? t('queue.confirmAccount')
    : hold === 'verifyingAccount' ? t('queue.accountVerifying') : hold === 'organizing' ? t('queue.stillOrganizing') : ''
}

export interface RetryPlan {
  account: string
  ready: string[]
  /** Captured without a recorded account: sent only after the user confirms the account and project. */
  needsConfirmation: string[]
  projects: Array<{ name: string; count: number }>
  skippedUnassigned: number
  skippedOtherAccount: number
}

function retryable(it: QueueItem): boolean {
  return it.state === 'failed' || (it.state === 'waiting' && (!it.accountScope || organizingHeld(it.organizingSince)))
}

/** What a retry of these captures would do under the account signed in now; null when it cannot be confirmed. */
export async function retryPlan(ids: string[]): Promise<RetryPlan | null> {
  const account = await ensureAccountScope()
  if (!account) return null
  claimCaptures(account)
  const wanted = new Set(ids)
  const plan: RetryPlan = { account, ready: [], needsConfirmation: [], projects: [], skippedUnassigned: 0, skippedOtherAccount: 0 }
  for (const it of readItems().sort((a, b) => a.createdAt - b.createdAt)) {
    if (!wanted.has(it.clientMediaId) || !retryable(it)) continue
    const hold = holdOf(it, account)
    if (hold === 'unassigned') { plan.skippedUnassigned++; continue }
    if (hold === 'otherAccount') { plan.skippedOtherAccount++; continue }
    ;(hold === 'confirmAccount' ? plan.needsConfirmation : plan.ready).push(it.clientMediaId)
    const row = plan.projects.find(p => p.name === it.projectName)
    if (row) row.count++; else plan.projects.push({ name: it.projectName, count: 1 })
  }
  return plan
}

/**
 * Sends the plan's captures again; also clears a pause on exactly those captures. Confirmed captures without
 * a recorded account are given the plan's account first. Throws when the account changed since the plan.
 */
export function retryWith(plan: RetryPlan, confirmed: boolean): void {
  if (personalAccountScope() !== plan.account) throw new ApiError(1, t('queue.retryAccountChanged'))
  const confirm = new Set(confirmed ? plan.needsConfirmation : [])
  const send = new Set([...plan.ready, ...confirm])
  const items = readItems()
  for (const it of items) {
    if (!send.has(it.clientMediaId) || !retryable(it)) continue
    if (confirm.has(it.clientMediaId) && !it.accountScope) { it.accountScope = plan.account; delete it.captureSession }
    if (it.accountScope !== plan.account) continue
    it.cloudResumeRequired = false
    it.state = 'waiting'
    it.errorMessage = undefined
    it.attempts = 0
    it.gatewayFailures = undefined
    it.organizingSince = undefined
    organizingNextAt.delete(it.clientMediaId)
  }
  writeItems(items)
  processQueue()
}

// ---------- 状态轮询 ----------

function removeSavedFile(filePath: string): void {
  try {
    wx.getFileSystemManager().removeSavedFile({
      filePath,
      fail: () => {
        /* 留底文件删不掉不影响主流程，忽略 */
      },
    })
  } catch {
    /* 忽略 */
  }
}

/**
 * 只对 state === 'uploaded' 的项查状态；没有这类项直接 resolve(false)，不发请求。
 * delivered → arrived（本地留底**不自动删**——现场不可复现，与 iOS 同一口径，
 * 删除只由用户在图集里主动做）；未 delivered → 回填 waitingSeconds。
 * 返回值：这批查询里是否还有项未抵达（供页面判断要不要继续等）。
 */
export async function pollStatus(): Promise<boolean> {
  const account = personalAccountScope()
  // The account is not known yet: ask who it is (at most once a minute), nothing can be looked up before.
  if (!account) { if (hiddenCounts().verifying) processQueue(); return false }
  // Only this account's captures and those with no recorded account; another account's are never asked about (dev-board#3091).
  const asking = readItems().filter((it) => it.accountScope ? it.accountScope === account && it.state === 'uploaded'
    : (it.state === 'uploaded' || it.state === 'arrived') && !askedOld.has(account + ' ' + it.clientMediaId))
  // The recovery probe is the only request while the server is under maintenance.
  if (maintenanceText()) return asking.length > 0
  let stillPending = false

  for (let i = 0; i < asking.length; i += STATUS_BATCH) {
    const batch = asking.slice(i, i + STATUS_BATCH)
    let statuses: MediaStatus[]
    try { statuses = await mediaStatus(batch.map((it) => it.clientMediaId)) }
    catch (e) { if (e instanceof MaintenanceError) return true; throw e }
    if (personalAccountScope() !== account) return false
    const byId = new Map(statuses.map((s) => [s.clientMediaId, s]))
    for (const it of batch) {
      if (!it.accountScope) askedOld.add(account + ' ' + it.clientMediaId)
      const status = byId.get(it.clientMediaId)
      if (!status) continue
      const merged = applyStatus(it.state, status)
      updateItem(it.clientMediaId, (x) => {
        // The server only answers for the account asking, so it received this one: the old capture is theirs.
        if (!x.accountScope) { x.accountScope = account; delete x.captureSession; delete x.guest }
        x.state = merged.state
        if (merged.waitingSeconds === null) delete x.waitingSeconds; else x.waitingSeconds = merged.waitingSeconds
        if (merged.expiresAt === null) delete x.expiresAt; else x.expiresAt = merged.expiresAt
      })
      if (merged.state === 'uploaded') stillPending = true
    }
  }
  return stillPending
}
const STATUS_BATCH = 50
/** Old captures already asked about in this run, so the page does not ask for them every five seconds. */
const askedOld = new Set<string>()
