import { tr } from '../design/L10n'
import { fileIo as fs, hash } from '@kit.CoreFileKit'
import { JSON as ArkJson, util } from '@kit.ArkTS'
import { hilog } from '@kit.PerformanceAnalysisKit'
import {
  CaptureItem, CaptureManifest, MediaKind, MediaKindOps, RelayProject, StoredRow,
} from '../model/Capture'
import { TransferState, TransferStateOps } from '../model/TransferState'
import { formatIso } from '../model/IsoTime'
import { Loc } from '../model/Loc'
import { DeviceFacts } from './DeviceFacts'
import { asRecord, decodeRelayProject, getBoolean, getNumber, getString } from './ApiTypes'
import { CaptureStamp, RetryPlan, UploadAccount, buildRetryPlan } from '../model/UploadAccount'

const DOMAIN: number = 0x0000
const TAG: string = 'EvidenceStore'
const KINDS: MediaKind[] = [MediaKind.photo, MediaKind.video, MediaKind.audio]

function parseKind(s: string): MediaKind | null {
  for (const k of KINDS) {
    const raw: string = k
    if (raw === s) return k
  }
  return null
}

function baseName(fileName: string): string {
  const dot: number = fileName.lastIndexOf('.')
  return dot <= 0 ? fileName : fileName.substring(0, dot)
}

function decodeManifest(o: Record<string, Object>): CaptureManifest | null {
  const clientMediaId: string | undefined = getString(o, 'clientMediaId')
  const capturedAt: string | undefined = getString(o, 'capturedAt')
  if (clientMediaId === undefined || capturedAt === undefined) return null
  const m: CaptureManifest = {
    clientMediaId: clientMediaId,
    sha256: getString(o, 'sha256') ?? '',
    capturedAt: capturedAt,
    serverReceivedAt: getString(o, 'serverReceivedAt'),
    latitude: getNumber(o, 'latitude'),
    longitude: getNumber(o, 'longitude'),
    horizontalAccuracy: getNumber(o, 'horizontalAccuracy'),
    deviceModel: getString(o, 'deviceModel') ?? '',
    osVersion: getString(o, 'osVersion') ?? '',
    appVersion: getString(o, 'appVersion') ?? '',
    fromCamera: getBoolean(o, 'fromCamera') ?? true,
    tsaToken: getString(o, 'tsaToken'),
  }
  return m
}

function decodeRow(o: Record<string, Object>): StoredRow | null {
  const kind: string | undefined = getString(o, 'kind')
  const state: string | undefined = getString(o, 'state')
  const manifestObj: Record<string, Object> | null = asRecord(o['manifest'])
  if (kind === undefined || state === undefined || manifestObj === null) return null
  if (parseKind(kind) === null) return null
  const manifest: CaptureManifest | null = decodeManifest(manifestObj)
  if (manifest === null) return null
  const projectObj: Record<string, Object> | null = asRecord(o['project'])
  const project: RelayProject | null = projectObj === null ? null : decodeRelayProject(projectObj)
  const row: StoredRow = {
    kind: kind,
    state: state,
    progress: getNumber(o, 'progress') ?? 0,
    manifest: manifest,
    cloudResumeRequired: getBoolean(o, 'cloudResumeRequired'),
    scratchReleased: getBoolean(o, 'scratchReleased'),
    lastError: getString(o, 'lastError'),
    savedToAlbum: getBoolean(o, 'savedToAlbum'),
    project: project === null ? undefined : project,
    accountScope: getString(o, 'accountScope'),
    captureSession: getString(o, 'captureSession'),
    gatewayFailures: getNumber(o, 'gatewayFailures'),
    organizingSince: getNumber(o, 'organizingSince'),
  }
  return row
}

/**
 * 影像与归档信息的本地仓库。与 iOS / 安卓 EvidenceStore 同一套硬规矩：
 * 落盘顺序是「先原件、再算哈希、最后写 manifest」——manifest 存在即代表这条记录完整可信，
 * 中途崩溃只会留下孤儿原件，下次启动 sweepOrphans 扫掉。
 *
 * ArkTS 没有协程与互斥量，串行靠一把 Promise 链锁（run）：所有公开方法排成一条链，
 * 同一时刻只有一段在跑，链上某一段抛错也不会把后面的都带崩（chain 只记完成，不记结果）。
 */
export class EvidenceStore {
  private readonly root: string
  private readonly mediaDir: string
  private readonly manifestDir: string
  private readonly facts: DeviceFacts
  private chain: Promise<void> = Promise.resolve()
  private dirsReady: boolean = false
  /** dev-board#2949: whose capture a new save is. Wired by ServiceLocator; null = unknown (asks before upload). */
  stamp: (() => Promise<CaptureStamp>) | null = null

  constructor(root: string, facts: DeviceFacts) {
    this.root = root
    this.mediaDir = `${root}/media`
    this.manifestDir = `${root}/manifest`
    this.facts = facts
  }

  async save(kind: MediaKind, tempPath: string, capturedAtMs: number, loc: Loc | null,
    project: RelayProject | null, recorded?: CaptureStamp): Promise<CaptureItem> {
    // A recording passes the account it was started under (dev-board#2949); everything else is stamped now.
    const stamp: CaptureStamp = recorded ?? await this.currentStamp()
    return await this.run<CaptureItem>(async (): Promise<CaptureItem> => {
      this.ensureDirs()
      const id: string = util.generateRandomUUID(false).toLowerCase()
      const dst: string = `${this.mediaDir}/${id}.${MediaKindOps.ext(kind)}`
      // Keep audio's source until its manifest commits, so a failed save is retryable.
      if (kind === MediaKind.audio) {
        await fs.copyFile(tempPath, dst)
      } else {
        // 1. 原件先落盘（同卷 move 优先；跨卷才退化到拷贝 + 删源）
        try {
          await fs.moveFile(tempPath, dst, 0)
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'moveFile fell back to copy: %{public}s', (e as Error).message)
          await fs.copyFile(tempPath, dst)
          try {
            await fs.unlink(tempPath)
          } catch (e2) {
            hilog.warn(DOMAIN, TAG, 'temp unlink failed: %{public}s', (e2 as Error).message)
          }
        }
      }
      // 2. 对落盘后的文件算哈希——要证明的是「磁盘上这个文件」没被改过，不是内存里的临时数据。
      //    hash.hash 由系统流式算，几百 MB 的录像也不进内存。
      const sha: string = (await hash.hash(dst, 'sha256')).toLowerCase()
      const manifest: CaptureManifest = {
        clientMediaId: id,
        sha256: sha,
        capturedAt: formatIso(capturedAtMs),
        latitude: loc === null ? undefined : loc.lat,
        longitude: loc === null ? undefined : loc.lon,
        horizontalAccuracy: loc === null || loc.accuracy === null ? undefined : loc.accuracy,
        deviceModel: this.facts.model,
        osVersion: this.facts.osVersion,
        appVersion: this.facts.appVersion,
        fromCamera: true,
      }
      const row: StoredRow = {
        kind: kind, state: TransferState.waiting, progress: 0, manifest: manifest,
        savedToAlbum: false, project: project === null ? undefined : project,
        accountScope: stamp.accountScope ?? undefined,
        captureSession: stamp.accountScope === null ? (stamp.captureSession ?? undefined) : undefined,
      }
      // 3. manifest 最后写：存在即完整
      this.writeRow(id, row)
      if (kind === MediaKind.audio) {
        try { await fs.unlink(tempPath) } catch (_) { /* committed copy is authoritative */ }
      }
      return this.toItem(id, row)
    })
  }

  /** Every account's captures (dev-board#3091): pages take theirs from AppModel, which shows only the signed-in account's.
   * 按采集时刻降序。解析不了的 manifest 跳过并记日志——不把坏记录变成界面上的空格子。 */
  async loadAllAccounts(): Promise<CaptureItem[]> {
    return await this.run<CaptureItem[]>(async (): Promise<CaptureItem[]> => this.loadAllLocked())
  }

  async updateState(id: string, to: TransferState, progress: number, error: string | null, cloudResumeRequired: boolean | null = null): Promise<void> {
    await this.run<void>(async (): Promise<void> => {
      const row: StoredRow | null = this.readRow(id)
      if (row === null) return
      // 成功时清掉旧的失败原因，否则界面会一直挂着上次那条已经不成立的错
      const paused: boolean = cloudResumeRequired === null ? row.cloudResumeRequired === true : cloudResumeRequired
      const updated: StoredRow = {
        scratchReleased: row.scratchReleased,
        cloudResumeRequired: paused,
        kind: row.kind, state: paused ? TransferState.failed : to, progress: paused ? 0 : progress, manifest: row.manifest,
        lastError: paused ? tr('postpaid.uploadPaused') : to === TransferState.failed && error !== null ? error : undefined,
        savedToAlbum: row.savedToAlbum, project: row.project,
        accountScope: row.accountScope, captureSession: row.captureSession, gatewayFailures: row.gatewayFailures,
        organizingSince: row.organizingSince,
      }
      this.writeRow(id, updated)
    })
  }

  /** The upload was answered 502: counted, and past the limit the reason says it was not uploaded. */
  async recordGatewayFailure(id: string, error: string): Promise<void> {
    await this.run<void>(async (): Promise<void> => {
      const row: StoredRow | null = this.readRow(id)
      if (row === null) return
      row.gatewayFailures = (row.gatewayFailures ?? 0) + 1
      row.state = TransferState.failed
      row.progress = 0
      if (row.cloudResumeRequired !== true) row.lastError = this.toItem(id, row).gatewayExhausted ? tr('queue.notUploaded') : error
      this.writeRow(id, row)
    })
  }

  /** The server is still organizing this capture: it waits, uncounted. Returns when it first said so. */
  async recordOrganizing(id: string): Promise<number> {
    return await this.run<number>(async (): Promise<number> => {
      const row: StoredRow | null = this.readRow(id)
      if (row === null) return 0
      const since: number = row.organizingSince ?? Date.now()
      row.organizingSince = since
      if (row.cloudResumeRequired !== true) row.state = TransferState.waiting
      row.progress = 0
      this.writeRow(id, row)
      return since
    })
  }

  /**
   * 临时项目 without persistent cloud storage: hand its captures back to the phone as unassigned
   * (no error, no failure badge) so the user can file them later. Returns how many changed.
   */
  async unassignScratch(ids: string[]): Promise<number> {
    return await this.run<number>(async (): Promise<number> => {
      let changed: number = 0
      for (const item of this.loadAllLocked()) {
        if (!ids.includes(item.id)) continue
        const p: RelayProject | undefined = item.project ?? undefined
        if (p === undefined || !(p.isDefault === true || p.projectType === 'SCRATCH')) continue
        if (item.state !== TransferState.waiting && item.state !== TransferState.failed) continue
        const row: StoredRow | null = this.readRow(item.id)
        if (row === null) continue
        const updated: StoredRow = {
          scratchReleased: true,
          cloudResumeRequired: false, kind: row.kind, state: TransferState.waiting, progress: 0, manifest: row.manifest,
          lastError: undefined, savedToAlbum: row.savedToAlbum, project: undefined,
          accountScope: row.accountScope, captureSession: row.captureSession,
        }
        this.writeRow(item.id, updated)
        changed++
      }
      return changed
    })
  }

  /** 旧记录上传时补记实际去向。只在 project 为空时写，不覆盖已有归属。 */
  async setProject(id: string, p: RelayProject): Promise<void> {
    await this.run<void>(async (): Promise<void> => {
      const row: StoredRow | null = this.readRow(id)
      if (row === null || row.project !== undefined || row.state !== TransferState.waiting) return
      const updated: StoredRow = {
        scratchReleased: row.scratchReleased,
        cloudResumeRequired: row.cloudResumeRequired, kind: row.kind, state: row.state, progress: row.progress, manifest: row.manifest,
        lastError: row.lastError, savedToAlbum: row.savedToAlbum, project: p,
        accountScope: row.accountScope, captureSession: row.captureSession, gatewayFailures: row.gatewayFailures,
        organizingSince: row.organizingSince,
      }
      this.writeRow(id, updated)
    })
  }

  async markSavedToAlbum(id: string): Promise<void> {
    await this.run<void>(async (): Promise<void> => {
      const row: StoredRow | null = this.readRow(id)
      if (row === null) return
      const updated: StoredRow = {
        scratchReleased: row.scratchReleased,
        cloudResumeRequired: row.cloudResumeRequired, kind: row.kind, state: row.state, progress: row.progress, manifest: row.manifest,
        lastError: row.lastError, savedToAlbum: true, project: row.project,
        accountScope: row.accountScope, captureSession: row.captureSession, gatewayFailures: row.gatewayFailures,
        organizingSince: row.organizingSince,
      }
      this.writeRow(id, updated)
    })
  }

  /**
   * dev-board#2949: record `scope` as the account of captures that have none yet. Never overwrites a recorded
   * account — a capture of another account stays theirs. `ids` null = every capture of `session` (same sign-in,
   * account verified afterwards). Returns how many changed.
   */
  async claimAccount(ids: string[] | null, scope: string, session: string | null = null): Promise<number> {
    return await this.run<number>(async (): Promise<number> => this.claimLocked(ids, scope, session))
  }

  /** What a retry of `ids` (null = all) would do for `account`. */
  async retryPlan(ids: string[] | null, account: UploadAccount | null): Promise<RetryPlan> {
    return await this.run<RetryPlan>(async (): Promise<RetryPlan> => {
      const items: CaptureItem[] = this.loadAllLocked().reverse()
      return buildRetryPlan(items, ids, account)
    })
  }

  /**
   * Carry out `plan`: `confirmed` = the user accepted its account for the unrecorded captures, which then get it
   * recorded. Every capture retried goes back to waiting with its pause cleared. Returns the ids queued.
   */
  async retry(plan: RetryPlan, confirmed: boolean): Promise<string[]> {
    return await this.run<string[]>(async (): Promise<string[]> => {
      const account: UploadAccount | null = plan.account
      const ids: string[] = plan.ready.slice()
      if (confirmed && account !== null && plan.needsConfirmation.length > 0) {
        this.claimLocked(plan.needsConfirmation, account.scope, null)
        for (const id of plan.needsConfirmation) ids.push(id)
      }
      const queued: string[] = []
      for (const id of ids) {
        const row: StoredRow | null = this.readRow(id)
        if (row === null || row.project === undefined) continue
        if (row.state !== TransferState.failed && row.state !== TransferState.waiting) continue
        if (account !== null && row.accountScope !== account.scope &&
          !(row.accountScope === undefined && row.captureSession === account.session)) continue
        const updated: StoredRow = {
          scratchReleased: row.scratchReleased,
          cloudResumeRequired: false, kind: row.kind, state: TransferState.waiting, progress: 0, manifest: row.manifest,
          lastError: undefined, savedToAlbum: row.savedToAlbum, project: row.project,
          accountScope: row.accountScope, captureSession: row.captureSession,
        }
        this.writeRow(id, updated)
        queued.push(id)
      }
      return queued
    })
  }

  /** 用户主动删除：原件与 manifest 一起删。记录留着而原件没了，图集里会出现永远打不开的空格。 */
  async remove(ids: string[]): Promise<void> {
    await this.run<void>(async (): Promise<void> => {
      this.ensureDirs()
      const doomed: Set<string> = new Set<string>(ids)
      for (const name of this.list(this.mediaDir)) {
        if (doomed.has(baseName(name))) this.unlinkQuiet(`${this.mediaDir}/${name}`)
      }
      for (const id of ids) this.unlinkQuiet(`${this.manifestDir}/${id}.json`)
    })
  }

  /**
   * 清理孤儿原件：有文件没 manifest，说明上次写到一半崩了；没有哈希与采集环境，留着只会误导。
   *
   * 保留名单按磁盘上的 manifest **文件名**算，而不是 loadAllAccounts 解析出来的记录：解析不了的
   * manifest（写坏了、字段对不上）会被 loadAllAccounts 跳过，照那份名单扫就等于把还有 manifest 的
   * 原件也删了——现场不可复现，宁可留着一份待人工捞的原件。
   */
  async sweepOrphans(): Promise<number> {
    return await this.run<number>(async (): Promise<number> => {
      this.ensureDirs()
      const known: Set<string> = new Set<string>()
      for (const name of this.list(this.manifestDir)) {
        if (name.endsWith('.json')) known.add(baseName(name))
      }
      let removed: number = 0
      for (const name of this.list(this.mediaDir)) {
        if (known.has(baseName(name))) continue
        this.unlinkQuiet(`${this.mediaDir}/${name}`)
        removed++
      }
      return removed
    })
  }

  // ---- 内部 ----

  /** 一把 Promise 链锁。前一段无论成败都放行下一段，返回值仍走各自的 Promise。 */
  private run<R>(work: () => Promise<R>): Promise<R> {
    const result: Promise<R> = this.chain.then(work)
    this.chain = result.then((): void => {}, (): void => {})
    return result
  }

  private ensureDirs(): void {
    if (this.dirsReady) return
    for (const dir of [this.root, this.mediaDir, this.manifestDir]) {
      try {
        if (!fs.accessSync(dir)) fs.mkdirSync(dir, true)
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'mkdir failed: %{public}s', (e as Error).message)
      }
    }
    this.dirsReady = true
  }

  private list(dir: string): string[] {
    try {
      return fs.listFileSync(dir)
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'listFile failed: %{public}s', (e as Error).message)
      return []
    }
  }

  private unlinkQuiet(path: string): void {
    try {
      fs.unlinkSync(path)
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'unlink failed: %{public}s', (e as Error).message)
    }
  }

  /** The current session's stamp, for a recording to keep from its start. */
  async stampNow(): Promise<CaptureStamp> {
    return await this.currentStamp()
  }

  private async currentStamp(): Promise<CaptureStamp> {
    const provider: (() => Promise<CaptureStamp>) | null = this.stamp
    const none: CaptureStamp = { accountScope: null, captureSession: null }
    if (provider === null) return none
    try {
      return await provider()
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'capture stamp unavailable: %{public}s', (e as Error).message)
      return none
    }
  }

  private claimLocked(ids: string[] | null, scope: string, session: string | null): number {
    let changed: number = 0
    const targets: string[] = ids ?? this.loadAllLocked().map((i: CaptureItem): string => i.id)
    for (const id of targets) {
      const row: StoredRow | null = this.readRow(id)
      if (row === null || row.accountScope !== undefined) continue
      if (ids === null && (session === null || row.captureSession !== session)) continue
      const updated: StoredRow = {
        scratchReleased: row.scratchReleased,
        cloudResumeRequired: row.cloudResumeRequired, kind: row.kind, state: row.state, progress: row.progress,
        manifest: row.manifest, lastError: row.lastError, savedToAlbum: row.savedToAlbum, project: row.project,
        accountScope: scope, captureSession: undefined, gatewayFailures: row.gatewayFailures,
        organizingSince: row.organizingSince,
      }
      this.writeRow(id, updated)
      changed++
    }
    return changed
  }

  private loadAllLocked(): CaptureItem[] {
    this.ensureDirs()
    const items: CaptureItem[] = []
    for (const name of this.list(this.manifestDir)) {
      if (!name.endsWith('.json')) continue
      const row: StoredRow | null = this.readRow(baseName(name))
      if (row === null) continue
      items.push(this.toItem(row.manifest.clientMediaId, row))
    }
    items.sort((a: CaptureItem, b: CaptureItem): number => b.capturedAtMs() - a.capturedAtMs())
    return items
  }

  private readRow(id: string): StoredRow | null {
    const path: string = `${this.manifestDir}/${id}.json`
    try {
      if (!fs.accessSync(path)) return null
      const o: Record<string, Object> | null = asRecord(ArkJson.parse(fs.readTextSync(path)))
      if (o === null) return null
      const row: StoredRow | null = decodeRow(o)
      if (row === null) hilog.warn(DOMAIN, TAG, 'skipped unreadable manifest %{public}s', id)
      return row
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'skipped unreadable manifest: %{public}s', (e as Error).message)
      return null
    }
  }

  private writeRow(id: string, row: StoredRow): void {
    const target: string = `${this.manifestDir}/${id}.json`
    const tmp: string = `${target}.tmp`
    const file: fs.File = fs.openSync(tmp,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
    try {
      fs.writeSync(file.fd, ArkJson.stringify(row))
    } finally {
      fs.closeSync(file)
    }
    try {
      fs.renameSync(tmp, target)
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'rename fell back to copy: %{public}s', (e as Error).message)
      fs.copyFileSync(tmp, target)
      this.unlinkQuiet(tmp)
    }
  }

  /**
   * 解不出的 state（既非正式名也非别名）视为 failed，并把原始值记进 lastError 方便排查。
   * 这条 lastError 会显示在队列页上，故意写英文：它是内部诊断串，不是词典里的界面文案。
   */
  private toItem(id: string, row: StoredRow): CaptureItem {
    const state: TransferState | null = TransferStateOps.fromRaw(row.state)
    const kind: MediaKind | null = parseKind(row.kind)
    const resolvedKind: MediaKind = kind === null ? MediaKind.photo : kind
    const lastError: string | null = state === null
      ? `unknown state: ${row.state}`
      : (row.lastError === undefined ? null : row.lastError)
    const item: CaptureItem = new CaptureItem(
      id,
      resolvedKind,
      state === null ? TransferState.failed : state,
      row.manifest,
      `${this.mediaDir}/${id}.${MediaKindOps.ext(resolvedKind)}`,
      row.progress,
      lastError,
      row.savedToAlbum === true,
      row.project === undefined ? null : row.project,
      row.cloudResumeRequired === true,
    )
    item.accountScope = row.accountScope ?? null
    item.captureSession = row.captureSession ?? null
    item.scratchReleased = row.scratchReleased === true
    item.gatewayFailures = row.gatewayFailures ?? 0
    item.organizingSince = row.organizingSince ?? 0
    return item
  }
}
