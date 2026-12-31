import { AssignmentRequest } from './AssignmentRequest'
import { fileUri } from '@kit.CoreFileKit'
import { Prefs } from '../services/Prefs'
import { CaptureOrganization, organizationCaptionKey, organizationNotice } from '../services/ApiTypes'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { HiddenCaptures, hasHidden, nothingHidden } from '../model/CaptureVisibility'
import { HiddenCaptureLines } from './HiddenCaptureLines'
import { AppModel } from '../AppModel'
import { StatusDot } from '../design/Components'
import { tr } from '../design/L10n'
import { Tk } from '../design/Tokens'
import { CaptureItem, MediaKind, RelayProject } from '../model/Capture'
import { formatHm } from '../model/Format'
import { EXPIRY_WARN_DAYS, expiryDaysLeft } from '../model/QueueExpiry'
import { TransferPhase, TransferState, TransferStateOps } from '../model/TransferState'
import { ServiceLocator } from '../services/ServiceLocator'
import { probeMaintenance } from '../services/Maintenance'
import { verifiedUser } from '../services/CloudEpoch'
import { AccountUser } from '../services/ApiTypes'
import { baseUrlOf, currentAppLanguage } from '../model/AccountRegion'
import {
  CaptureStamp, ProjectCount, RetryPlan, UploadHold, holdMessageKey, isHeldOnPhone, retryPlanIsEmpty, uploadHoldOf,
} from '../model/UploadAccount'

const DOMAIN: number = 0x0000
const TAG: string = 'Queue'

/**
 * 开着队列页时每 20 秒问一次投递回执——「已暂存」翻成「已落盘」的那一下应该发生在
 * 用户眼前，而不是下次冷启动。与安卓 `QueueScreen.kt` 同值。
 */
const POLL_MS: number = 20000
/** 行缩略图边长。 */
const ROW_THUMB: number = 56
/** 进度条永远给一点起始宽度：0% 的条看起来像卡死了，实际是刚开始。 */
const PROGRESS_FLOOR: number = 5
/** 进度按 5% 一档进键——键变才重画，逐字节刷新只会让缩略图闪。 */
const PROGRESS_STEP: number = 5
const PROGRESS_BAR_HEIGHT: number = 2
const EMPTY: string = ''

/**
 * 一行要画的东西，全部先算好。
 *
 * ForEach 只认键：键不变就复用旧组件，行里的值再怎么变都不上屏——而这一页的全部意义
 * 就在于让状态在用户眼前翻过去。所以把状态、进度、到期提醒都编进 `key`，
 * 让「内容变了」等价于「键变了」。
 */
interface QueueRowVM {
  id: string
  unassigned: boolean
  hint: string
  key: string
  isAudio: boolean
  localPath: string
  dotColor: string
  detail: string
  time: string
  showProgress: boolean
  progress: number
  /** 失败原因；无则空串。 */
  error: string
  /** 到期提醒；不该提醒时空串。 */
  expires: string
  organization: string
}

/** 一段。`key` 含全部行键，段内任何一行变了整段重画——队列不长，这点代价换确定性。 */
interface QueueSection {
  key: string
  title: string
  count: number
  tint: string
  rows: QueueRowVM[]
}

/**
 * 上传队列。存在的理由只有一个：**出事的时候能看懂、能自救。**
 * 只给一个红点，用户既不知道该重试还是该找人，也不知道是自己网络的问题还是我们的问题。
 *
 * 只列当前项目——进度跟着项目走。别的项目的未落盘件在末尾提一句，不完全藏起来。
 * 镜像安卓 `QueueScreen.kt` 与 iOS `QueueView`。
 */
@Component
export struct Queue {
  stack: NavPathStack = new NavPathStack()

  @State sections: QueueSection[] = []
  @State total: number = 0
  @State canRetryAll: boolean = false
  @State maintenance: string = ''
  @State otherPending: number = 0
  @State hidden: HiddenCaptures = nothingHidden()
  @State projectName: string = EMPTY
  /**
   * 回执带回来的中转区到期时刻（键 clientMediaId 小写）。不放 @State：Map 的内容变化
   * V1 观察不到，改完统一走 syncModel 重算分段，靠键换新触发刷新。
   */
  private expiry: Map<string, string> = new Map<string, string>()
  private token: number = -1
  private pollId: number = -1
  /** 这一屏还在不在。异步回调回来时组件可能已经销毁，往里写 @State 是错误日志甚至崩溃。 */
  private alive: boolean = false
  private organizationScope: string = ''
  /** Stamp of the current session, for the per-capture account notes (dev-board#2949). */
  private stamp: CaptureStamp = { accountScope: null, captureSession: null }
  /** Stamp reads are numbered: an older answer arriving late must not bring back an old note. */
  private stampSeq: number = 0
  private stampShown: number = 0
  /** The retry being prepared; only the last one asked for may answer. */
  private retrySeq: number = 0
  /** The confirmation is on screen; a second one must not open over it. */
  private asking: boolean = false

  aboutToAppear(): void {
    this.alive = true
    ServiceLocator.session.current().then((sid: string | null): void => {
      if (!this.alive) return
      this.organizationScope = Prefs.organizationScope(ServiceLocator.baseUrl(), sid)
      this.syncModel()
    }).catch((): void => {})
    this.refreshStamp()
    // The account may be verified (or the session changed) while the page is open: re-read the stamp, which rebuilds.
    this.token = AppModel.shared.subscribe((): void => this.refreshStamp())
    this.syncModel()
    // 进页面先问一次，再按 20 秒续问：用户是带着「到底传没传到」的疑问推开这一页的
    this.poll()
    this.pollId = setInterval((): void => this.poll(), POLL_MS)
  }

  aboutToDisappear(): void {
    this.alive = false
    if (this.token >= 0) AppModel.shared.unsubscribe(this.token)
    if (this.pollId >= 0) {
      clearInterval(this.pollId)
      this.pollId = -1
    }
  }

  build() {
    NavDestination() {
      Column() {
        this.topBar()

        List() {
          ForEach(this.sections, (s: QueueSection): void => {
            ListItemGroup({ header: this.sectionHeader(s) }) {
              ForEach(s.rows, (r: QueueRowVM): void => {
                ListItem() {
                  this.row(r)
                }
              }, (r: QueueRowVM): string => r.key)
            }
            .divider({ strokeWidth: 1, color: Tk.L.rule })
          }, (s: QueueSection): string => s.key)

          if (this.total === 0 && this.hidden.verifying === 0) {
            ListItem() {
              Text(tr('library.empty'))
                .fontSize(Tk.Ty.body)
                .fontColor(Tk.L.fg)
                .margin({ top: Tk.Sp.s16 })
            }
          }
          if (hasHidden(this.hidden)) {
            ListItem() {
              HiddenCaptureLines({ hidden: this.hidden, retry: true })
            }
          }
          // 队列只看当前项目，但别的项目的未落盘件不能完全藏起来——至少说一声有多少
          if (this.otherPending > 0) {
            ListItem() {
              Text(tr('library.otherPending', { 'n': this.otherPending }))
                .fontSize(Tk.Ty.nano)
                .fontColor(Tk.L.fgFaint)
                .margin({ top: Tk.Sp.s6, bottom: Tk.Sp.s4 })
            }
          }
        }
        .layoutWeight(1)
        .width('100%')
        .padding({ left: Tk.Sp.gutter, right: Tk.Sp.gutter, bottom: Tk.Sp.s2 })
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .backgroundColor(Tk.L.bg)
  }

  // MARK: - 顶栏

  @Builder
  topBar() {
    Column() {
      Row({ space: Tk.Sp.s2 }) {
        Text('✕')
          .fontSize(Tk.Ty.body)
          .fontColor(Tk.L.fg)
          .width(Tk.touchMin)
          .height(Tk.touchMin)
          .textAlign(TextAlign.Center)
          .accessibilityText(tr('common.close'))
          .onClick((): void => {
            this.stack.pop()
          })

        Column() {
          Text(tr('queue.title'))
            .fontSize(Tk.Ty.heading)
            .fontColor(Tk.L.fg)
          if (this.projectName.length > 0) {
            Text(this.projectName)
              .fontSize(Tk.Ty.nano)
              .fontColor(Tk.L.fgFaint)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        // 失败段有件才给这一下：没有可重试的东西时，一个可点的「全部重试」只让人怀疑自己漏看了
        if (this.canRetryAll) {
          Text(tr('queue.retryAll'))
            .fontSize(Tk.Ty.small)
            .fontColor(Tk.L.accent)
            .height(Tk.touchMin)
            .padding({ left: Tk.Sp.s2, right: Tk.Sp.s2 })
            .onClick((): void => this.retryAll())
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: Tk.Sp.s2, right: Tk.Sp.gutter, bottom: Tk.Sp.s2 })

      Divider().color(Tk.L.rule)
      if (this.maintenance.length > 0) {
        Text(this.maintenance)
          .fontSize(Tk.Ty.nano)
          .fontColor(Tk.L.fgMuted)
          .width('100%')
          .padding({ left: Tk.Sp.gutter, right: Tk.Sp.gutter, top: Tk.Sp.s2, bottom: Tk.Sp.s2 })
      }
    }
    .width('100%')
  }

  // MARK: - 分段

  /** 段头。件数放右边：`queue.section.*` 里没有 {n} 占位，不在端上手拼中文。 */
  @Builder
  sectionHeader(s: QueueSection) {
    Row() {
      Text(s.title)
        .fontSize(Tk.Ty.nano)
        .fontColor(Tk.L.fgMuted)
        .layoutWeight(1)
      Text(`${s.count}`)
        .fontSize(Tk.Ty.small)
        .fontColor(s.tint)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .backgroundColor(Tk.L.bg)
    .padding({ top: Tk.Sp.s6, bottom: Tk.Sp.s2 })
  }

  // MARK: - 行

  @Builder
  row(r: QueueRowVM) {
    Row({ space: Tk.Sp.s3 }) {
      Stack() {
        this.thumb(r)
      }
      .width(ROW_THUMB)
      .height(ROW_THUMB)
      .backgroundColor(Tk.L.sunken)

      Column({ space: Tk.Sp.s1 }) {
        Row({ space: Tk.Sp.s1 }) {
          StatusDot({ color: r.dotColor })
          Text(r.detail)
            .fontSize(Tk.Ty.small)
            .fontColor(Tk.L.fg)
            .layoutWeight(1)
          Text(r.time)
            .fontSize(Tk.Ty.small)
            .fontColor(Tk.L.fgFaint)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (r.hint.length > 0) { Text(r.hint).fontSize(Tk.Ty.nano).fontColor(Tk.L.fgMuted) }
        if (r.unassigned) {
          Text(tr('library.assign')).fontColor(Tk.L.accent).height(Tk.touchMin)
            .onClick((): void => {
              AssignmentRequest.ids = [r.id]
              this.stack.pushPath(new NavPathInfo('ProjectAssign', ''))
            })
        }
        if (r.showProgress) {
          Progress({ value: r.progress, total: 100, type: ProgressType.Linear })
            .color(Tk.S.moving)
            .backgroundColor(Tk.L.sunken)
            .height(PROGRESS_BAR_HEIGHT)
            .width('100%')
        }

        // 失败原因照实显示。区分「你的网络」与「我们这边」，用户才知道是该换个地方重试还是该找人
        // fgMuted: the notice is an instruction to act on, so it must be readable (>= 4.5:1), not the faint step (dev-board#2377).
        if (r.organization.length > 0) { Text(r.organization).fontSize(Tk.Ty.nano).fontColor(Tk.L.fgMuted) }
        if (r.error.length > 0) {
          Text(r.error)
            .fontSize(Tk.Ty.nano)
            .fontColor(Tk.L.fgMuted)
        }

        // 中转区不是网盘：到期未被桌面端取走就会被清理。只在还剩不到三天时说话
        if (r.expires.length > 0) {
          Text(r.expires)
            .fontSize(Tk.Ty.nano)
            .fontColor(Tk.S.waiting)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ top: Tk.Sp.s3, bottom: Tk.Sp.s3 })
  }

  /** 缩略图。录音没有画面，用音符占位。 */
  @Builder
  thumb(r: QueueRowVM) {
    if (r.isAudio) {
      Text('♪')
        .fontSize(Tk.Ty.body)
        .fontColor(Tk.L.fgMuted)
        .width('100%')
        .height('100%')
        .textAlign(TextAlign.Center)
    } else {
      Image(fileUri.getUriFromPath(r.localPath))
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)
    }
  }

  // MARK: - 行为

  /**
   * dev-board#2949: one plan for everything retryable. Captures of this account go at once; ones with no recorded
   * account need one confirmation naming the account and, per project, how many; unfiled ones and those of another
   * account are skipped with the reason. (This page has no per-row retry.)
   */
  private retryAll(): void {
    if (this.asking) return
    probeMaintenance(ServiceLocator.baseUrl())
    const generation: number = AppModel.shared.accountGeneration
    const asked: number = ++this.retrySeq
    // The page, the account and the request itself can change during every wait below.
    const current = (): boolean =>
      this.alive && asked === this.retrySeq && generation === AppModel.shared.accountGeneration
    AppModel.shared.retryPlan().then(async (plan: RetryPlan): Promise<void> => {
      if (!current()) return
      const skipped: string[] = this.skippedLines(plan)
      if (plan.needsConfirmation.length === 0) {
        if (skipped.length > 0) this.toast(skipped.join('\n'))
        if (!retryPlanIsEmpty(plan)) await ServiceLocator.queue.retry(plan, false)
        this.refreshStamp()
        return
      }
      const account: string | null = await this.accountName()
      if (!current()) return
      if (account === null) {
        this.toast(this.unverifiedLine())
        return
      }
      const lines: string[] = plan.projects.map((p: ProjectCount): string =>
        tr('queue.confirmAll.project', { 'project': p.name, 'count': p.count }))
      lines.push(tr('queue.confirmAll.note'))
      for (const line of skipped) lines.push(line)
      this.asking = true
      this.getUIContext().showAlertDialog({
        title: tr('queue.confirmAll.title', {
          'count': plan.ready.length + plan.needsConfirmation.length, 'account': account,
        }),
        message: lines.join('\n'),
        autoCancel: true,
        cancel: (): void => { this.asking = false },
        primaryButton: { value: tr('common.cancel'), action: (): void => { this.asking = false } },
        secondaryButton: {
          value: tr('queue.confirmUpload'),
          action: (): void => {
            this.asking = false
            this.confirmRetry(plan, account, generation)
          },
        },
      })
    }).catch((e: Object): void => { if (current()) this.retryFailedWith(e) })
  }

  /** Sends the captures to the account the user confirmed by name; refused without a name, and once somebody signed in or out. */
  private confirmRetry(plan: RetryPlan, account: string, generation: number): void {
    if (account.trim().length === 0) {
      this.toast(this.unverifiedLine())
      return
    }
    if (generation !== AppModel.shared.accountGeneration) {
      this.toast(tr('queue.retryAccountChanged'))
      return
    }
    ServiceLocator.queue.retry(plan, true).then((): void => this.refreshStamp()).catch((e: Object): void => this.retryFailedWith(e))
  }

  /** Why there is no account to name: maintenance if that is it. */
  private unverifiedLine(): string {
    const line: string = ServiceLocator.maintenanceLine()
    return line.length > 0 ? line : tr('queue.accountUnverified')
  }

  private retryFailedWith(e: Object): void {
    hilog.warn(DOMAIN, TAG, 'retry failed: %{public}s', `${e}`)
    if (this.alive && e instanceof Error && (e as Error).message.length > 0) this.toast((e as Error).message)
  }

  private skippedLines(plan: RetryPlan): string[] {
    const out: string[] = []
    if (plan.skippedUnassigned > 0) out.push(tr('queue.skippedUnassigned', { 'count': plan.skippedUnassigned }))
    if (plan.skippedOtherAccount > 0) out.push(tr('queue.skippedOtherAccount', { 'count': plan.skippedOtherAccount }))
    return out
  }

  /** Name shown for the account captures go to: display name, else username; null when there is none to show. */
  private async accountName(): Promise<string | null> {
    const known: string | null = this.nameOf(AppModel.shared.account)
    if (known !== null) return known
    const sid: string | null = await ServiceLocator.session.current()
    if (sid === null) return null
    try {
      const user: AccountUser | null = await verifiedUser(baseUrlOf(ServiceLocator.region), sid, currentAppLanguage(ServiceLocator.region))
      return await ServiceLocator.session.current() === sid ? this.nameOf(user) : null
    } catch (e) {
      hilog.info(DOMAIN, TAG, 'account name unavailable: %{public}s', `${e}`)
      return null
    }
  }

  private nameOf(user: AccountUser | null): string | null {
    if (user === null) return null
    const name: string = user.displayName.trim().length > 0 ? user.displayName.trim() : user.username.trim()
    return name.length > 0 ? name : null
  }

  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message })
  }

  /** Reads the session's stamp, then rebuilds the rows. syncModel never calls back here, so there is no loop. */
  private refreshStamp(): void {
    const seq: number = ++this.stampSeq
    ServiceLocator.sessionStamp().then((stamp: CaptureStamp): void => {
      if (!this.alive) return
      if (seq > this.stampShown) {
        this.stamp = stamp
        this.stampShown = seq
      }
      this.syncModel()
    }).catch((): void => {
      // No stamp now: still show the model's change, with the last known stamp.
      if (this.alive) this.syncModel()
    })
  }

  /** 回执查询失败静默——它只是状态汇报，不该产生任何打扰。 */
  private poll(): void {
    ServiceLocator.queue.checkDelivered().then((m: Map<string, string>): void => {
      // 20 秒的轮询发出去之后用户随时可能退这一页，回来时组件已经销毁
      if (!this.alive) return
      this.expiry = m
      this.refreshStamp()
    }).catch((e: Object): void => {
      hilog.info(DOMAIN, TAG, 'checkDelivered skipped: %{public}s', `${e}`)
    })
  }

  // MARK: - 同步

  /**
   * 把模型摊成各段视图数据。分桶走契约的 `phaseOf`，只把 `failed` 单独摘出来——
   * 契约把失败也归在 uploading 这一相里，但用户要先看到「需要处理」的那一堆。
   */
  private syncModel(): void {
    const model: AppModel = AppModel.shared
    this.maintenance = ServiceLocator.maintenanceLine()
    const scoped: CaptureItem[] = model.currentItems()
    const failed: CaptureItem[] = []
    const unassigned: CaptureItem[] = []
    const held: CaptureItem[] = []
    const active: CaptureItem[] = []
    const staged: CaptureItem[] = []
    const landed: CaptureItem[] = []
    for (const it of scoped) {
      if (it.isUnassignedWaiting) { unassigned.push(it); continue }
      if (it.state === TransferState.failed) {
        failed.push(it)
        continue
      }
      if (isHeldOnPhone(it, this.stamp)) { held.push(it); continue }
      const phase: TransferPhase = TransferStateOps.phaseOf(it.state)
      if (phase === TransferPhase.uploading) active.push(it)
      else if (phase === TransferPhase.staged) staged.push(it)
      else landed.push(it)
    }

    const now: number = Date.now()
    const built: QueueSection[] = []
    this.pushSection(built, tr('library.unknownProject'), Tk.L.fgMuted, unassigned, now)
    this.pushSection(built, tr('queue.section.failed'), Tk.S.failed, failed, now)
    this.pushSection(built, tr('where.waiting'), Tk.L.fgMuted, held, now)
    this.pushSection(built, tr('queue.section.uploading'), Tk.S.waiting, active, now)
    this.pushSection(built, tr('queue.section.staged'), Tk.S.moving, staged, now)
    this.pushSection(built, tr('queue.section.landed'), Tk.S.arrived, landed, now)

    this.sections = built
    this.total = scoped.length
    // Waiting captures that need the account confirmed can only move through a retry, so offer it for them too.
    this.canRetryAll = failed.length > 0 ||
      held.some((i: CaptureItem): boolean => {
        const hold: UploadHold | null = uploadHoldOf(i, this.stamp)
        return hold === UploadHold.confirmAccount || hold === UploadHold.verifyingAccount || hold === UploadHold.organizing
      })
    this.otherPending = model.otherPending()
    this.hidden = model.hiddenCaptures
    const p: RelayProject | null = model.selectedProject
    this.projectName = p === null ? EMPTY : p.name
  }

  /** 空段不画——四段全画会让「失败」段在最需要被看见的时候排在一堆空标题里。 */
  private pushSection(into: QueueSection[], title: string, tint: string,
    items: CaptureItem[], now: number): void {
    if (items.length === 0) return
    const rows: QueueRowVM[] = items.map((i: CaptureItem): QueueRowVM => this.rowOf(i, now))
    const keys: string[] = rows.map((r: QueueRowVM): string => r.key)
    const section: QueueSection = {
      key: `${title}#${keys.join(',')}`,
      title: title,
      count: items.length,
      tint: tint,
      rows: rows,
    }
    into.push(section)
  }

  private rowOf(item: CaptureItem, now: number): QueueRowVM {
    const uploading: boolean = item.state === TransferState.uploading
    const progress: number = uploading ? this.progressOf(item) : 0
    const hold: UploadHold | null = uploadHoldOf(item, this.stamp)
    const error: string = hold !== null ? tr(holdMessageKey(hold))
      : item.state === TransferState.failed && item.lastError !== null ? item.lastError : EMPTY
    const expires: string = this.expiryNotice(item, now)
    const result: CaptureOrganization | undefined = ServiceLocator.prefs.organizationResult(this.organizationScope, item.manifest.clientMediaId)
    let organization: string = ''
    if (result !== undefined) {
      organization = organizationNotice(result) ?? tr('organize.' + organizationCaptionKey(result))
      if (result.state === 'ready') organization += ' · ' + (result.archiveName ?? result.fileName ?? '')
      if (result.tags.length > 0) organization += ' · ' + result.tags.join(' · ')
    }
    const row: QueueRowVM = {
      id: item.id, unassigned: item.isUnassignedWaiting, hint: item.unassignedHint,
      key: `${item.id}|${item.state}|${item.queueCaption}|${item.unassignedHint}|${progress}|${error}|${expires}|${organization}`,
      isAudio: item.kind === MediaKind.audio,
      localPath: item.localPath,
      dotColor: item.isUnassignedWaiting || isHeldOnPhone(item, this.stamp) ? Tk.L.fgMuted : Tk.color(TransferStateOps.dotToken(item.state), false),
      detail: item.isUnassignedWaiting ? item.queueCaption : uploading ? tr('organize.uploading')
        : isHeldOnPhone(item, this.stamp) ? TransferStateOps.whereItIs(item.state) : TransferStateOps.detail(item.state),
      organization: organization,
      time: formatHm(item.capturedAtMs()),
      showProgress: uploading,
      progress: progress,
      error: error,
      expires: expires,
    }
    return row
  }

  /** 队列内存里的实时进度优先；没有就用落盘的那一份（进程刚回来时只有它）。 */
  private progressOf(item: CaptureItem): number {
    const live: number | undefined = ServiceLocator.queue.progress.get(item.id)
    const raw: number = live === undefined ? item.progress : live
    const pct: number = Math.round(raw * 100 / PROGRESS_STEP) * PROGRESS_STEP
    if (pct < PROGRESS_FLOOR) return PROGRESS_FLOOR
    return pct > 100 ? 100 : pct
  }

  /** 到期提醒。不该提醒时给空串——渲染那边只判长度，省得再多一个可空分支。 */
  private expiryNotice(item: CaptureItem, now: number): string {
    if (item.state !== TransferState.uploaded) return EMPTY
    const at: string | undefined = this.expiry.get(item.manifest.clientMediaId.toLowerCase())
    const days: number | null = expiryDaysLeft(at === undefined ? null : at, now)
    if (days === null || days >= EXPIRY_WARN_DAYS) return EMPTY
    return tr('queue.expires', { 'days': days })
  }
}
