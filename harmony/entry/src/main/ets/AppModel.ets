import { Prefs } from './services/Prefs'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { CaptureItem, MediaKind, RelayProject, ProjectLocation, sameProject } from './model/Capture'
import { TransferState, TransferStateOps } from './model/TransferState'
import { Tally, tallyForItems } from './model/TransferTally'
import { CaptureStamp, RetryPlan, isHeldOnPhone, ownsCapture } from './model/UploadAccount'
import { CaptureSplit, HiddenCaptures, nothingHidden, splitCaptures } from './model/CaptureVisibility'
import { isDesktopOnline, otherPendingCount } from './model/AppModelLogic'
import { Unauthorized } from './model/Envelope'
import { AlbumSaver } from './services/AlbumSaver'
import { AccountUser, MediaUsage } from './services/ApiTypes'
import { Loc } from './model/Loc'
import { RecorderService } from './services/RecorderService'
import { ScreenshotMode } from './ScreenshotMode'
import { ServiceLocator } from './services/ServiceLocator'
import { probeMaintenance, subscribeMaintenance } from './services/Maintenance'
import { PersonalConversationStore } from './services/PersonalConversationStore'
import { CalendarReminders } from './services/CalendarReminders'

const DOMAIN: number = 0x0000
const TAG: string = 'AppModel'
const HEARTBEAT_MS: number = 60000

/** 存相册无状态，一份就够。 */
const ALBUM: AlbumSaver = new AlbumSaver()

/** 根路由的四态，互斥、按顺序判定。boot 是「还没恢复完」，不画任何一屏。 */
export enum Route {
  boot = 'boot',
  login = 'login',
  projects = 'projects',
  home = 'home',
}

/**
 * 全局状态。界面只读它，写入一律经过这里，保证磁盘上的库与屏幕上的画面不会各说各话。
 * 镜像安卓 `AppModel.kt`（与 iOS `AppModel.swift`），差别只在通知界面的机制。
 *
 * **不用状态装饰器**：这是个进程级单例，录音服务（Task 5）与相机（Task 6）都要拿同一份，
 * 而 V1 的 `@State` 会把对象包一层代理、V2 的 `@Trace` 只在 `@ComponentV2` 里被观察，
 * 现有 `design/Components.ets` 又是 V1 组件——混着用是编不过或者「编过了但不刷新」的两头风险。
 * 这里退回最笨也最确定的一招：谁要跟着变，谁 `subscribe` 一个回调，在回调里把值抄进自己的 `@State`。
 */
export class AppModel {
  static readonly shared: AppModel = new AppModel()

  route: Route = Route.boot
  /** 当前账号能看的影像，跨项目（dev-board#3091）。页面只从这里取；其余的只有件数，见 hiddenCaptures。 */
  items: CaptureItem[] = []
  hiddenCaptures: HiddenCaptures = nothingHidden()
  selectedProject: RelayProject | null = null
  /** 最近一次 myProjects() 成功、且返回里含当前项目那台设备的时刻。 */
  desktopLastSeenMs: number | null = null
  usage: MediaUsage | null = null
  /** 本次登录拿到的账号。冷启动只恢复会话不恢复账号（那要多打一次网络），所以可能为 null。 */
  account: AccountUser | null = null
  /** Goes up with every sign-in and sign-out: a question asked before that is void (dev-board#2949). */
  accountGeneration: number = 0
  /** The session's account as of the last refresh; tells which captures wait for theirs. */
  private stamp: CaptureStamp = { accountScope: null, captureSession: null }

  private signedIn: boolean = false
  private booted: boolean = false
  private heartbeatId: number = -1
  /** 刷新节流：队列一轮里会连发好几次 onChange，没必要每次都把磁盘重读一遍。 */
  private refreshPending: boolean = false
  private nextToken: number = 1
  private readonly listeners: Map<number, () => void> = new Map<number, () => void>()
  private nextLifeToken: number = 1
  private readonly lifeListeners: Map<number, (foreground: boolean) => void> =
    new Map<number, (foreground: boolean) => void>()

  /** 订阅状态变化。返回的号用来退订（页面 aboutToDisappear 里退，免得回调打在已销毁的组件上）。 */
  subscribe(cb: () => void): number {
    const token: number = this.nextToken
    this.nextToken = token + 1
    this.listeners.set(token, cb)
    return token
  }

  unsubscribe(token: number): void {
    this.listeners.delete(token)
  }

  /**
   * 订阅前后台切换。取景页要在退后台时停录像、放开相机，回前台再把预览重开——
   * 摄像头在后台留不住，而这两个事件只有 UIAbility 收得到。
   */
  subscribeLifecycle(cb: (foreground: boolean) => void): number {
    const token: number = this.nextLifeToken
    this.nextLifeToken = token + 1
    this.lifeListeners.set(token, cb)
    return token
  }

  unsubscribeLifecycle(token: number): void {
    this.lifeListeners.delete(token)
  }

  // MARK: - 启动

  /**
   * 冷启动恢复。只判断本地「有没有会话」，会话是否还有效交给第一次真实请求的 4010——
   * 启动多打一次网络请求会让离线开 App 卡住，而离线拍照正是主场景。
   */
  async bootstrap(): Promise<void> {
    if (this.booted) return
    this.booted = true
    // 上架截图模式：不碰网络、不起心跳，只把界面摆到「已登录 + 桌面端在线」这一格。
    // 影像与当前项目由 ScreenshotMode.seed() 摊进沙盒，这里照常从磁盘读。
    if (ScreenshotMode.enabled) {
      this.signedIn = true
      this.account = ScreenshotMode.account
      this.desktopLastSeenMs = Date.now()
      this.selectedProject = await this.readSelectedProject()
      // 先把磁盘读完再换路由：Root 在换路由那一下就要按 items 决定查看器看哪一段
      await this.refresh()
      this.route = this.routeForState()
      this.emit()
      return
    }
    try {
      await ServiceLocator.store.sweepOrphans()
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'sweepOrphans failed: %{public}s', messageOf(e))
    }
    try {
      this.signedIn = await ServiceLocator.backend.hasSession()
    } catch (e) {
      this.signedIn = false
    }
    this.selectedProject = await this.readSelectedProject()
    await RecorderService.shared.recoverDrafts()
    this.route = this.routeForState()
    this.emit()
    await this.refresh()
    subscribeMaintenance((base: string, text: string): void => {
      if (base !== ServiceLocator.baseUrl()) return
      this.emit()
      if (text.length === 0) this.beat().catch((e: Object): void => {
        hilog.warn(DOMAIN, TAG, 'resume after maintenance failed: %{public}s', messageOf(e))
      })
    })
    ServiceLocator.queue.onChange = (): void => {
      this.scheduleRefresh()
    }
    // 录音落库走的是录音服务自己那条链（它可能在页面已经销毁时完成），库变了就得重读
    RecorderService.shared.onStored = (): void => {
      this.scheduleRefresh()
    }
    this.startHeartbeat()
    if (this.signedIn && this.stamp.accountScope === null) await this.verifyAccount()
  }

  /**
   * 上传自愈心跳（dev-board#241 的鸿蒙对应）：滞留的「传输中」与失败件不能等用户来点，
   * 现场拍完手机就揣兜里了。顺带刷新桌面端在线判定。
   */
  private startHeartbeat(): void {
    if (this.heartbeatId >= 0) return
    this.heartbeatId = setInterval((): void => {
      this.beat().catch((e: Object): void => {
        hilog.warn(DOMAIN, TAG, 'heartbeat failed: %{public}s', messageOf(e))
      })
    }, HEARTBEAT_MS)
  }

  private stopHeartbeat(): void {
    if (this.heartbeatId < 0) return
    clearInterval(this.heartbeatId)
    this.heartbeatId = -1
  }

  private async beat(): Promise<void> {
    if (!this.signedIn) return
    // Only the one question of Maintenance.ets is asked meanwhile; everything here runs once it is over (dev-board#3198).
    if (ServiceLocator.maintenanceLine().length > 0) return
    await ServiceLocator.queue.autoKick()
    await this.refreshDesktopOnline()
    if (this.stamp.accountScope === null) await this.verifyAccount()
    else await this.refresh()
    if (ServiceLocator.queue.consumeUnauthorized()) await this.sessionExpired()
  }

  /** 统一目录长期保留项目；在线状态只认来源位置的真实心跳。 */
  private async refreshDesktopOnline(): Promise<void> {
    const current: RelayProject | null = this.selectedProject
    if (current === null) return
    try {
      const projects: RelayProject[] = await ServiceLocator.backend.myProjects()
      const seen: boolean = projects.some((p: RelayProject): boolean => (p?.locations ?? []).some(
        (l: ProjectLocation): boolean => l.kind === 'desktop' && l.deviceId === current.deviceId && l.online === true))
      this.desktopLastSeenMs = seen ? Date.now() : null
      this.emit()
    } catch (e) {
      if (e instanceof Unauthorized) {
        await this.sessionExpired()
        return
      }
      // 读不到不等于对面不在——网络抖一下就宣布离线是噪音，交给三分钟窗口自己过期
      hilog.info(DOMAIN, TAG, 'myProjects skipped: %{public}s', messageOf(e))
    }
  }

  // MARK: - 账号与项目

  /** 登录成功。已经选过项目的（换手机重装之外的情形）直接回取景器，不再问一遍。 */
  async didLogin(user: AccountUser): Promise<void> {
    this.signedIn = true
    this.accountGeneration++
    this.clearCaptures()
    this.account = user
    try {
      await ServiceLocator.rememberSignedIn(user.id)
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'rememberSignedIn failed: %{public}s', messageOf(e))
    }
    this.selectedProject = await this.readSelectedProject()
    this.route = this.routeForState()
    this.emit()
    this.startHeartbeat()
    await this.refresh()
  }

  async selectProject(p: RelayProject | null): Promise<void> {
    await ServiceLocator.prefs.setSelectedProject(p)
    this.selectedProject = p
    const online: boolean = (p?.locations ?? []).some((l: ProjectLocation): boolean =>
      l.kind === 'desktop' && l.deviceId === p?.deviceId && l.online === true)
    this.desktopLastSeenMs = online ? Date.now() : null
    this.route = Route.home
    this.emit()
    await this.refresh()
    await ServiceLocator.queue.kick()
  }

  /**
   * A request was refused with "sign in again". The session it was sent with is gone by then; if there is one, somebody
   * signed in meanwhile and stays signed in (dev-board#3091). True when this phone was signed out.
   */
  async sessionExpired(): Promise<boolean> {
    if (await ServiceLocator.backend.hasSession()) return false
    await this.signOut()
    return true
  }

  /** Videos that were stopped and are being written to the library. */
  savingVideos: number = 0

  /** A recording belongs to the account that made it: no signing out until it is stopped and saved (dev-board#3091). */
  isCapturing(): boolean {
    return RecorderService.shared.isActive || this.savingVideos > 0
  }

  /**
   * 退出登录。**不清本地影像**——退出不等于放弃已经拍到的东西，现场是不可复现的，
   * 登出就删是灾难性的默认。
   */
  async signOut(): Promise<void> {
    // At once, not after the requests below: a question asked while signing out is void too.
    this.accountGeneration++
    const organizationScope: string = Prefs.organizationScope(ServiceLocator.baseUrl(), await ServiceLocator.session.current())
    await ServiceLocator.backend.logout()
    await ServiceLocator.prefs.clearOrganization(organizationScope)
    await PersonalConversationStore.clear()
    await CalendarReminders.clear()
    await ServiceLocator.prefs.setSelectedProject(null)
    this.stopHeartbeat()
    this.signedIn = false
    this.accountGeneration++
    this.clearCaptures()
    this.account = null
    this.selectedProject = null
    this.desktopLastSeenMs = null
    this.usage = null
    this.route = Route.login
    this.emit()
    await this.refresh()
  }

  /**
   * 注销账号。删的是**云端**的账号与数据；手机本地的影像不动——理由同 signOut。
   * 各应用商店的账号删除要求（与 App Store 5.1.1(v)）都指向这个入口。
   */
  async deleteAccount(): Promise<void> {
    const organizationScope: string = Prefs.organizationScope(ServiceLocator.baseUrl(), await ServiceLocator.session.current())
    await ServiceLocator.backend.deleteAccount()
    await this.signOut()
    await ServiceLocator.prefs.clearOrganization(organizationScope)
  }

  /** Saves a copy of what the library shows before the account is deleted (dev-board#3091). See AlbumSaver.saveCopies. */
  async saveCopies(): Promise<void> {
    const generation: number = this.accountGeneration
    await ALBUM.saveCopies(this.items, (): boolean => generation === this.accountGeneration)
    await this.refresh()
  }

  /** 云端中转区用量。设置页进页面拉一次；失败让调用方自己决定怎么显示（那里用「—」占位）。 */
  async mediaUsage(): Promise<MediaUsage> {
    const u: MediaUsage = await ServiceLocator.backend.mediaUsage()
    this.usage = u
    this.emit()
    return u
  }

  // MARK: - 影像

  /**
   * 落一件。顺序是「先进库、再存相册、最后排上传」：库是唯一可信的那一份，
   * 相册与上传都从它派生，任何一条失败都不该回滚已经落好的原件。
   *
   * **项目由调用方在按下的那一瞬快照后传进来**，这里不读 `this.selectedProject`：
   * 落库是异步的（录像更是几分钟之后才停），中途换了项目，这一件该记的仍是按下时
   * 屏幕上显示的那一个。与安卓 `HomeScreen.kt` 的 `target` 快照、录音服务的
   * `RecorderService.start(project, loc)` 同口径。
   */
  async store(kind: MediaKind, tempPath: string, capturedAtMs: number, loc: Loc | null,
    project: RelayProject | null): Promise<CaptureItem> {
    const item: CaptureItem = await ServiceLocator.store.save(
      kind, tempPath, capturedAtMs, loc, project)
    await this.refresh()
    // 存相册与上传是两条互不影响的链，都不 await：存相册要弹系统确认（spec H8），
    // 等用户点完再排上传等于让网络传输迁就一次点击
    ALBUM.saveIfEnabled(item).then((): void => this.scheduleRefresh()).catch((e: Object): void => {
      hilog.warn(DOMAIN, TAG, 'album save failed: %{public}s', messageOf(e))
    })
    // 截图模式下队列里摆的是灌进去的假件，一上传就会被打成 failed，那正是要拍的三段状态
    if (!ScreenshotMode.enabled) {
      ServiceLocator.queue.kick().catch((e: Object): void => {
        hilog.warn(DOMAIN, TAG, 'kick failed: %{public}s', messageOf(e))
      })
    }
    return item
  }

  /**
   * The one place that turns the phone's captures into what the signed-in account sees (dev-board#3091).
   * 从磁盘重读一遍。读不出来不清空界面——宁可显示上一次的状态。
   */
  async refresh(): Promise<void> {
    const generation: number = this.accountGeneration
    let now: CaptureStamp
    let split: CaptureSplit
    try {
      const all: CaptureItem[] = await ServiceLocator.store.loadAllAccounts()
      now = await ServiceLocator.sessionStamp()
      const viewed: string[] = await ServiceLocator.prefs.viewedOldCaptures(now.accountScope)
      split = ScreenshotMode.enabled ? { visible: all, hidden: nothingHidden() } : splitCaptures(all, now, viewed)
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'refresh failed: %{public}s', messageOf(e))
      return
    }
    // Somebody signed in or out meanwhile: that answer is about the previous account.
    if (generation !== this.accountGeneration) return
    this.stamp = now
    this.items = split.visible
    this.hiddenCaptures = split.hidden
    this.emit()
    // Taken in this session before its account was known: write the account down before the session ends.
    const scope: string | null = now.accountScope
    if (scope === null) return
    const unclaimed: string[] = split.visible.filter((i: CaptureItem): boolean =>
      i.accountScope === null && ownsCapture(i, now)).map((i: CaptureItem): string => i.id)
    if (unclaimed.length > 0) await ServiceLocator.store.claimAccount(unclaimed, scope)
  }

  /** Deletes only what this account can see: a selection can be older than the last sign-in (dev-board#3091). */
  async remove(ids: string[]): Promise<void> {
    const seen: string[] = this.items.map((i: CaptureItem): string => i.id).filter((id: string): boolean => ids.includes(id))
    if (seen.length > 0) {
      await ServiceLocator.store.remove(seen)
      await ServiceLocator.prefs.removeOrganizationResults(seen)
    }
    await this.refresh()
  }

  /** Before another account's page is drawn: nothing of the previous one is left in memory (dev-board#3091). */
  private clearCaptures(): void {
    this.items = []
    this.hiddenCaptures = nothingHidden()
    this.stamp = { accountScope: null, captureSession: null }
  }

  /** Finds out whose session this is; until then some captures cannot be shown. False when it cannot be known now. */
  async verifyAccount(): Promise<boolean> {
    let known: boolean = false
    try {
      known = await ServiceLocator.uploadAccount() !== null
    } catch (e) {
      hilog.info(DOMAIN, TAG, 'account not verified: %{public}s', messageOf(e))
    }
    await this.refresh()
    return known
  }

  /** Shows the captures without a recorded account that the user was asked about, to the account that was asked. */
  async viewUnrecorded(asked: HiddenCaptures): Promise<void> {
    const scope: string | null = asked.accountScope
    if (scope === null || scope !== this.stamp.accountScope) return
    await ServiceLocator.prefs.addViewedOldCaptures(scope, asked.unrecorded)
    await this.refresh()
  }

  /** "Retry all" means all this account can see: the question names projects (dev-board#3091). */
  async retryPlan(): Promise<RetryPlan> {
    if (this.stamp.accountScope === null) await this.verifyAccount()
    return await ServiceLocator.queue.retryPlan(this.items.map((i: CaptureItem): string => i.id))
  }

  /** 三段计数只数当前项目——进度跟着项目走。 */
  tally(): Tally {
    return tallyForItems(this.currentItems(), this.stamp)
  }

  /** Waiting for its account, so not on its way (dev-board#2949). */
  isHeld(item: CaptureItem): boolean {
    return isHeldOnPhone(item, this.stamp)
  }

  /** The status word of a capture in the library and the viewer. */
  statusOf(item: CaptureItem): string {
    return this.isHeld(item) ? TransferStateOps.whereItIs(item.state) : item.queueCaption
  }

  currentItems(): CaptureItem[] {
    const selected: RelayProject | null = this.selectedProject
    return this.items.filter((i: CaptureItem): boolean => selected === null ? i.project === null
      : (i.project !== null && sameProject(i.project, selected)))
  }

  otherPending(): number {
    return otherPendingCount(this.items, this.selectedProject)
  }

  desktopOnline(): boolean {
    return isDesktopOnline(this.desktopLastSeenMs, Date.now())
  }

  /** 回到前台：磁盘可能被后台上传任务改过，队列也可能停在半路。 */
  onForeground(): void {
    this.emitLifecycle(true)
    if (!this.booted) return
    this.refresh().catch((e: Object): void => {
      hilog.warn(DOMAIN, TAG, 'foreground refresh failed: %{public}s', messageOf(e))
    })
    if (!ScreenshotMode.enabled) {
      probeMaintenance(ServiceLocator.baseUrl())
      ServiceLocator.queue.autoKick().catch((e: Object): void => {
        hilog.warn(DOMAIN, TAG, 'foreground autoKick failed: %{public}s', messageOf(e))
      })
    }
    // 通话结束后用户直接切回应用的那条路上不一定有状态事件，回前台补问一次续录
    RecorderService.shared.resumeIfInterrupted().catch((e: Object): void => {
      hilog.warn(DOMAIN, TAG, 'foreground resume failed: %{public}s', messageOf(e))
    })
  }

  // MARK: - 内部

  private routeForState(): Route {
    if (!this.signedIn) return Route.login
    return Route.home
  }

  private async readSelectedProject(): Promise<RelayProject | null> {
    try {
      return await ServiceLocator.prefs.selectedProject()
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'selectedProject failed: %{public}s', messageOf(e))
      return null
    }
  }

  /** 队列一轮里会连发好几次 onChange；合并成一次磁盘重读。 */
  private scheduleRefresh(): void {
    if (this.refreshPending) return
    this.refreshPending = true
    setTimeout((): void => {
      this.refreshPending = false
      this.refresh().catch((e: Object): void => {
        hilog.warn(DOMAIN, TAG, 'scheduled refresh failed: %{public}s', messageOf(e))
      })
    }, 0)
  }

  /**
   * 退到后台。**不停录音**——录音靠 AUDIO_RECORDING 长时任务继续录（#407）；
   * 相机与录像的停止由取景页在这个广播里自己做。
   */
  onBackground(): void {
    this.emitLifecycle(false)
  }

  private emit(): void {
    for (const cb of this.listeners.values()) cb()
  }

  private emitLifecycle(foreground: boolean): void {
    for (const cb of this.lifeListeners.values()) cb(foreground)
  }
}

function messageOf(e: Object): string {
  if (e instanceof Error) {
    const err: Error = e as Error
    return err.message.length > 0 ? err.message : err.name
  }
  return `${e}`
}
