/**
 * 后端 API 封装 —— 全小程序唯一网络出口。
 *
 * 契约见 docs/specs/2026-08-20-miniprogram-real-api.md §2；
 * 响应判读语义照抄 iOS 端 ios/Sources/Services/Backend.swift（信封与裸数组两种形状、
 * 网络层失败与业务失败分开说）。鉴权用 X-Session-Id 请求头，与桌面端同门
 * （见 docs/specs/2026-08-20-project-sync-relay.md）。
 */

import { pauseCloudUploads } from './queue'
import { t, wireCodeFor } from './i18n'
import { BACKUP_CONSENT_VERSION } from './contract/capabilities'
import { SITE } from './contract/brand'
import { maintenanceLine, maintenanceText, maybeProcessed, observeAnswer } from './maintenance'
import { isOrganizing } from './organizing'
import { postpaidEntry, type PostpaidEntry } from './cloud-access'
import { fromCatalog, sameProject, type CatalogProject, type ProjectLocation } from './project-catalog'

export const BASE_URL = SITE.backend

/** 官网（Next.js 站点）。引流页换号走这里，与插件云后端不是一个服务。 */
export const WEB_BASE_URL = SITE.shortWeb

/** Envelope.kind：机器可读判别位，contract/schema/billing.schema.json 的 $defs.kind 同一套取值。
 *  各端一律按 kind 分支，禁止匹配 message 措辞——message 经 LangText 在英文部署下会整条变英文。 */
export type ApiErrorKind =
  | 'DISABLED'
  | 'UNAVAILABLE'
  | 'NOT_CONNECTED'
  | 'NOT_FOUND'
  | 'REJECTED'
  | 'REVIEW_ACCOUNT'
  | 'ALREADY_PAID'
  | 'IDEMPOTENCY_CONFLICT'

/** 统一错误：code 是信封里的业务 code；网络层/HTTP 层失败固定为 -1。
 *  kind 是可选的机器可读判别位（缺席多半是非 billing 专有的失败，走通用 handler）；
 *  outTradeNo 仅 kind 为 ALREADY_PAID / IDEMPOTENCY_CONFLICT 时有值。 */
export class ApiError extends Error {
  code: number
  kind: ApiErrorKind | null
  outTradeNo: string | null
  /** HTTP 层失败时的状态码；信封失败为 0。 */
  httpStatus = 0
  /** The upload request itself was answered 502 (not one of the checks before it). */
  uploadGateway = false
  constructor(code: number, message: string, kind: ApiErrorKind | null = null, outTradeNo: string | null = null) {
    super(message)
    this.code = code
    this.kind = kind
    this.outTradeNo = outTradeNo
    this.name = 'ApiError'
  }
}

/** 服务器正在维护（dev-board#3198）：message 就是要显示的那句话。登录不变，等恢复后再试。 */
export class MaintenanceError extends ApiError {
  constructor(until: string | null) {
    super(-1, maintenanceLine(until))
    this.httpStatus = 503
    this.name = 'MaintenanceError'
  }
}

/** 502 且服务器说「可能已经处理」：先看结果再决定要不要重试，不自动重发。 */
export class MaybeProcessedError extends ApiError {
  constructor() {
    super(-1, t('error.maybeProcessed'))
    this.httpStatus = 502
    this.name = 'MaybeProcessedError'
  }
}

/** 这份采集的上一次上传还在整理：不是失败，稍后用同一编号再传。 */
export class CaptureOrganizingError extends ApiError {
  constructor(code: number) {
    super(code, t('queue.stillOrganizing'))
    this.name = 'CaptureOrganizingError'
  }
}

/** A page's own sentence for something the user asked for, unless maintenance or "may already be done" was the reason. */
export function knownOr(e: unknown, key: string): string {
  return e instanceof MaybeProcessedError ? e.message : maintenanceText() || t(key)
}

// ---------- 会话 / 用户 / 选中项目：全部走 wx.*StorageSync ----------

const KEY_SESSION = 'awd.session'
const KEY_USER = 'awd.user'
const KEY_PROJECT = 'awd.project'
const KEY_PHONE = 'awd.phone'

export interface AccountUser {
  id: number
  username: string
  displayName: string
}

export interface LoginResult {
  sessionId: string
  isNewUser: boolean
  user: AccountUser
}

/** 统一项目身份与采集目标快照。旧 deviceId/key 保留作实际上传路由，不能按名称合并。 */
export interface RelayProject {
  isDefault?: boolean
  projectType?: string
  projectUid?: string
  locations?: ProjectLocation[]
  deviceId: string
  deviceName: string | null
  key: string
  name: string
}

export interface MediaStatus {
  projectUid?: string
  fileUid?: string
  fileId?: number
  clientMediaId: string
  delivered: boolean
  waitingSeconds: number
  /** 中转区到期时刻（ISO 本地时间字符串），仅未投递件带；投递后不再有意义 */
  expiresAt?: string
}

export function getSession(): string | null {
  const v = wx.getStorageSync(KEY_SESSION)
  return typeof v === 'string' && v ? v : null
}

export function personalAccountScope(): string | null {
  const user = wx.getStorageSync(KEY_USER) as AccountUser | undefined
  return getSession() && user?.id != null ? BASE_URL + ':' + String(user.id) : null
}

const KEY_SESSION_TAG = 'awd.sessionTag'
/** Random tag of the current sign-in (never the token itself). A capture taken before the account is
 *  known keeps it, so the account later confirmed for this same sign-in can claim it (dev-board#2949). */
export function captureSessionTag(): string | null {
  if (!getSession()) return null
  const v = wx.getStorageSync(KEY_SESSION_TAG)
  if (typeof v === 'string' && v) return v
  const tag = uuid()
  wx.setStorageSync(KEY_SESSION_TAG, tag)
  return tag
}

/** The signed-in account; asks the server once when an older version stored the session without it. */
export async function ensureAccountScope(): Promise<string | null> {
  const known = personalAccountScope()
  const session = getSession()
  if (known || !session) return known
  let user: AccountUser | null = null
  try { user = await request<AccountUser>('/api/auth/me', 'GET') } catch { return null }
  if (session !== getSession() || !user || !Number.isSafeInteger(user.id) || user.id <= 0) return null
  setUser(user)
  return personalAccountScope()
}

/** ask 整理前先问；blocked 说过不；ok 照常（留在内地的模型、已同意、国际站，以及还没有这个接口的旧服务器）。 */
export interface CloudConsent { state: 'ask' | 'blocked' | 'ok'; answer: 'yes' | 'no' | '' }
export async function cloudConsent(method: 'GET' | 'POST' | 'DELETE' = 'GET'): Promise<CloudConsent> {
  try {
    return await request<CloudConsent>('/api/mobile/ai-consent', method)
  } catch (e) {
    if (method === 'GET' && e instanceof ApiError && e.httpStatus === 404) return { state: 'ok', answer: '' }
    throw e
  }
}
export function captureOrganizationEnabled(): boolean {
  const scope = personalAccountScope()
  return !!scope && wx.getStorageSync('awd.captureOrganize') === scope
}
export function setCaptureOrganizationEnabled(enabled: boolean): void {
  const scope = personalAccountScope()
  if (enabled && scope) wx.setStorageSync('awd.captureOrganize', scope)
  else wx.removeStorageSync('awd.captureOrganize')
}
/** notice: the server's own sentence for a refusal the user can act on (dev-board#2377), in the request language. Absent on other failures. */
export interface CaptureOrganization { state: string; originalName?: string; fileName?: string; archiveName?: string; tags?: string[]; notice?: string }
function organizationKey(result: CaptureOrganization): string {
  return result.state === 'ready' ? 'ready' : result.state === 'needs_review' ? 'review' : result.state === 'unknown' ? 'unknown' : 'notApplied'
}
/** The server's notice when it replaces organize.notApplied, else ''. */
export function captureOrganizationNotice(result: CaptureOrganization): string {
  const notice = typeof result.notice === 'string' ? result.notice.trim() : ''
  return organizationKey(result) === 'notApplied' ? notice : ''
}
export function captureOrganizationCaption(result: CaptureOrganization): string {
  return captureOrganizationNotice(result) || t('organize.' + organizationKey(result))
}

function clearFilePreviews(): void {
  const pulls = wx.getStorageSync('awd.filePulls') || {}
  for (const row of Object.values(pulls) as { path?: string }[]) {
    if (row.path) wx.getFileSystemManager().unlink({ filePath: row.path, fail: () => {} })
  }
  wx.removeStorageSync('awd.filePulls')
}

export function setSession(v: string | null): void {
  if (getSession() !== v) {
    // Signing in or out no longer pauses the queue (dev-board#2949): each capture carries the account it
    // was taken under and only that account uploads it; invalidating still fails a write prepared before.
    invalidateCloudEpoch()
    if (v) wx.setStorageSync(KEY_SESSION_TAG, uuid()); else wx.removeStorageSync(KEY_SESSION_TAG)
    clearFilePreviews()
    wx.removeStorageSync('awd.personalConversation')
    wx.removeStorageSync('awd.captureOrganize')
    setSelectedProject(null)
  }
  if (v) {
    wx.setStorageSync(KEY_SESSION, v)
  } else {
    wx.removeStorageSync(KEY_SESSION)
  }
}

function setUser(u: AccountUser | null): void {
  if (u) {
    wx.setStorageSync(KEY_USER, u)
  } else {
    wx.removeStorageSync(KEY_USER)
  }
}

/** 登录时存下的账号（设置页顶部显示名字用）；没登录或旧版本没存就是 null。 */
export function getAccountUser(): AccountUser | null {
  const v = wx.getStorageSync(KEY_USER)
  return v && typeof v === 'object' ? (v as AccountUser) : null
}

/** 登录时记下的手机号，「我的」页脱敏展示用。取不到（一键登录且服务端没把号当用户名）就是 null，
 *  页面只显示「账号」两个字，不编一个号码出来。 */
export function getPhone(): string | null {
  const v = wx.getStorageSync(KEY_PHONE)
  return typeof v === 'string' && /^\d{11}$/.test(v) ? v : null
}

/** 只认大陆 11 位数字；别的形态（邮箱用户名等）不记，免得「我的」页脱敏出一串乱码。 */
function rememberPhone(candidate: string | null): void {
  if (candidate && /^\d{11}$/.test(candidate)) {
    wx.setStorageSync(KEY_PHONE, candidate)
  } else {
    wx.removeStorageSync(KEY_PHONE)
  }
}

/** 138****0000。不是 11 位就原样回，不做半吊子脱敏。 */
export function maskPhone(phone: string | null): string {
  if (!phone || !/^\d{11}$/.test(phone)) return phone || ''
  return phone.slice(0, 3) + '****' + phone.slice(7)
}

export function getSelectedProject(): RelayProject | null {
  const v = wx.getStorageSync(KEY_PROJECT)
  return v ? (v as RelayProject) : null
}

export function setSelectedProject(p: RelayProject | null): void {
  if (p) {
    wx.setStorageSync(KEY_PROJECT, p)
  } else {
    wx.removeStorageSync(KEY_PROJECT)
  }
}

// ---------- 统一响应判读 ----------

/** 每个 HTTP 回答先过这一道：是维护回答就抛 MaintenanceError，其余交给原来的判读。 */
function refuseMaintenance(base: string, statusCode: number, body: unknown, header?: Record<string, unknown>): void {
  const down = observeAnswer(base, statusCode, body, header)
  if (down) throw new MaintenanceError(down.until)
}

/**
 * 信封与裸数组共用一套判读，五条规则（维护回答在这之前先认，见 refuseMaintenance）：
 * 1. HTTP 非 2xx → ApiError(-1, '服务器返回 N')；`writes`（不是只读的请求）遇到「可能已经处理」的 502 → MaybeProcessedError。
 * 2. 体是数组 → 直接成功（裸数组端点：/projects、/media/status）。
 * 3. 体是对象且有数字 code：0 成功取 data；4010 清会话并跳登录后抛错；
 *    其他 code 原样抛错。
 * 4. 体是对象但没有数字 code：默认按解析失败处理——大多数端点的信封必然带数字
 *    code，一个没有 code 的对象体更可能是网关 interstitial / 代理注入 / 后端改了形状，
 *    不是合法响应。只有调用点显式传 `{ bare: true }`（当前只有 /billing/balance 这一条
 *    裸对象端点）才把它当成功直接返回。**不要为了让某个端点跑通而放宽这条判读**——
 *    放宽是全局的，会让登录接口把网关异常响应当登录成功、myProjects/mediaStatus
 *    把非数组交给 groupByDevice 变成运行时 TypeError（dev-board#425 二轮复审 N5）。
 * 5. 都不匹配（HTTP 层正常但体既非数组也非对象，如 null/字符串/数字）→ 解析失败。
 * 网络层失败（wx.request/wx.uploadFile 的 fail 回调）不在这里处理，由调用方分开说。
 *
 * export 仅为了 tests/contract.test.ts 拿 contract/fixtures/billing.json 的
 * envelope 夹具直接跑判读逻辑，不是给业务代码外部调用的公开 API。
 */
export function readEnvelope<T>(statusCode: number, body: unknown, opts: { bare?: boolean; session?: string | null; header?: Record<string, unknown>; writes?: boolean } = {}): T {
  refuseMaintenance(BASE_URL, statusCode, body, opts.header)
  if (opts.writes && maybeProcessed(statusCode, body)) throw new MaybeProcessedError()
  if (statusCode < 200 || statusCode >= 300) {
    const error = new ApiError(-1, t('error.httpStatus', { code: statusCode }))
    error.httpStatus = statusCode
    throw error
  }
  if (Array.isArray(body)) {
    return body as T
  }
  if (body && typeof body === 'object') {
    if (typeof (body as { code?: unknown }).code !== 'number') {
      if (opts.bare) return body as T
      throw new ApiError(-1, t('error.badResponse'))
    }
    const env = body as { code: number; message?: string; data?: T; kind?: ApiErrorKind; outTradeNo?: string }
    if (env.code === 0) {
      return env.data as T
    }
    if (env.code === 4010) {
      // 鉴权失败是 HTTP 200 + {code:4010}，不是 401——实测行为，见契约红线。
      // Only for the sign-in the request was sent with: a late answer for the previous account must not
      // sign out whoever is signed in now.
      if (opts.session === undefined || opts.session === getSession()) {
        setSession(null)
        wx.reLaunch({ url: '/pages/login/login' })
      }
      throw new ApiError(4010, t('error.signInRequired'))
    }
    throw new ApiError(env.code, env.message || t('error.generic'), env.kind ?? null, env.outTradeNo ?? null)
  }
  throw new ApiError(-1, t('error.badResponse'))
}

function authHeader(): Record<string, string> {
  const session = getSession()
  const headers: Record<string, string> = { 'X-App-Language': wireCodeFor() }
  if (session) headers['X-Session-Id'] = session
  return headers
}

let cloudGeneration = 0
export function invalidateCloudEpoch(): void { cloudGeneration++; cloudEpochs.clear() }
const cloudEpochs = new Map<string, Promise<string | null>>()
function needsCloudEpoch(path: string, method: string): boolean {
  return method !== 'GET' && !/^\/api\/(auth|account|feedback|mobile\/billing)(\/|$)/.test(path)
}
export async function cloudWriteHeaders(path: string, method = 'POST', explicit = false, expectAccount?: string): Promise<Record<string, string>> {
  const session = getSession(), headers = authHeader()
  if (!session || !needsCloudEpoch(path, method)) return headers
  const revision = cloudGeneration
  const key = BASE_URL + '\n' + session
  let pending = cloudEpochs.get(key)
  if (!pending || explicit) {
    pending = new Promise<string | null>((resolve, reject) => wx.request({
      url: BASE_URL + '/api/mobile/billing/cloud-state', method: 'GET', header: headers,
      success: res => {
        try { refuseMaintenance(BASE_URL, res.statusCode, res.data, res.header) } catch (e) { reject(e); return }
        if (res.statusCode === 404) { resolve(null); return }
        const state = res.data as {cloudAccess?: {epoch?: number}}
        const epoch = state?.cloudAccess?.epoch
        if (res.statusCode === 200 && Number.isSafeInteger(epoch) && epoch! >= 0) resolve(String(epoch))
        else reject(new ApiError(1, t('postpaid.refresh')))
      }, fail: () => reject(new ApiError(-1, t('error.unreachable'))),
    }))
    cloudEpochs.set(key, pending)
    pending.catch(() => { if (cloudEpochs.get(key) === pending) cloudEpochs.delete(key) })
  }
  const epoch = await pending
  const identity = await request<AccountUser>('/api/auth/me', 'GET')
  if (!identity?.id || revision !== cloudGeneration) throw new ApiError(1, t('postpaid.refresh'))
  // Last check before a capture leaves: the server's account must be the one it was taken under.
  if (expectAccount && BASE_URL + ':' + String(identity.id) !== expectAccount) throw new ApiError(1, t('queue.retryAccountChanged'))
  const binding = 'awd.cloudEpoch.v1.' + BASE_URL + ':' + identity.id
  const current = epoch ?? 'legacy'
  const old = wx.getStorageSync(binding) as string | undefined
  // Only a real change of the recorded epoch pauses everything. A first record no longer pauses captures
  // kept from before it (dev-board#2949): which account may send each capture is decided per capture.
  if (!explicit && !!old && old !== current) {
    pauseCloudUploads(); throw new ApiError(1, t('postpaid.refresh'))
  }
  if (revision !== cloudGeneration || session !== getSession()) throw new ApiError(1, t('postpaid.refresh'))
  wx.setStorageSync(binding, current)
  if (session !== getSession()) throw new ApiError(1, t('files.error.closed'))
  return epoch === null ? headers : {...headers, 'X-Cloud-Epoch': epoch}
}

/**
 * Signed out, nothing but /api/auth/ leaves the phone (WeChat review 1.12.2: browsing must work without login).
 * Throws without navigating: a background poll must never pop the login page; pages show their own sign-in prompt.
 */
function requireSession(url: string): void {
  if (!getSession() && !url.startsWith('/api/auth/')) throw new ApiError(4010, t('error.signInRequired'))
}

async function request<T>(
  url: string,
  method: 'GET' | 'POST' | 'PUT' | 'DELETE',
  data?: Record<string, unknown>,
  opts: { bare?: boolean; rootEnvelope?: boolean; timeout?: number } = {},
): Promise<T> {
  requireSession(url)
  const headers = needsCloudEpoch(url, method) ? await cloudWriteHeaders(url, method) : authHeader()
  return new Promise((resolve, reject) => {
    wx.request({
      url: BASE_URL + url,
      method,
      timeout: opts.timeout ?? 30000,
      data,
      header: {
        ...headers,
        ...(method !== 'GET' ? { 'Content-Type': 'application/json' } : {}),
      },
      success: (res) => {
        try {
          const value = readEnvelope<T>(res.statusCode, res.data, { bare: opts.bare, session: headers['X-Session-Id'] ?? null, header: res.header, writes: method !== 'GET' })
          resolve(opts.rootEnvelope ? res.data as T : value)
        } catch (e) {
          reject(e)
        }
      },
      fail: () => {
        // 网络层失败要与业务失败分开说：用户看到「验证码错误」和看到
        // 「连不上服务器」会做完全不同的事。
        reject(new ApiError(-1, t('error.unreachable')))
      },
    })
  })
}

// ---------- 登录 ----------

const REPORT_DRAFT_STORAGE_KEY = 'awd.personalReportDraft'
function pruneForeignReportDraft(): void {
  const raw = wx.getStorageSync(REPORT_DRAFT_STORAGE_KEY) as { scope?: unknown } | undefined
  if (raw && (typeof raw !== 'object' || raw.scope !== personalAccountScope())) {
    wx.removeStorageSync(REPORT_DRAFT_STORAGE_KEY)
  }
}

/** Website account authority; only a complete mobile identity may be persisted. */
export async function accountLogin(account: string, password: string): Promise<LoginResult> {
  const result = await request<LoginResult>('/api/auth/account-login', 'POST', { account, password })
  if (!result || typeof result.sessionId !== 'string' || !result.sessionId ||
      !result.user || !Number.isSafeInteger(result.user.id) || result.user.id <= 0 ||
      typeof result.user.username !== 'string' || typeof result.user.displayName !== 'string') {
    throw new ApiError(1, t('error.loginNoData'))
  }
  setSession(result.sessionId)
  setUser(result.user)
  pruneForeignReportDraft()
  rememberPhone(account)
  return result
}

export function sendLoginCode(phone: string): Promise<void> {
  return request<void>('/api/auth/sms-login/send-code', 'POST', { phone })
}

/**
 * 微信手机号一键登录（dev-board#534）。
 *
 * 入参是 button open-type="getPhoneNumber" 回调里的 e.detail.code，服务端拿它去官网
 * 换手机号再发会话；**响应与 sms-login/verify 完全同形**（LoginResult），所以成功路径
 * 与 accountLogin 相同：存会话、存用户、记手机号。
 *
 * 手机号明文不回传，这里只能退而求其次：服务端把手机号当用户名时（findOrCreateByPhone
 * 的既有口径）rememberPhone 会认出来，认不出就不记，「我的」页少显示一行号码而已。
 *
 * 业务失败一律走信封 code 1（本服务器没开通 / 授权过期 / 非大陆号），调用方 toast
 * message 并把短信表单展开——一键登录不可用不是死路。
 */
export function wxPhoneLogin(code: string): Promise<LoginResult> {
  return request<LoginResult>('/api/auth/wx-phone-login', 'POST', { code }).then((result) => {
    setSession(result.sessionId)
    setUser(result.user)
    pruneForeignReportDraft()
    rememberPhone(result.user ? result.user.username : null)
    return result
  })
}

/** 清会话 + 用户 + 已选项目 + 记下的手机号，登出必须一起清，不然守门逻辑会判断错、
 *  「我的」页还会挂着上一个人的号码。 */
export function logout(): void {
  setSession(null)
  setUser(null)
  wx.removeStorageSync(REPORT_DRAFT_STORAGE_KEY)
  setSelectedProject(null)
  rememberPhone(null)
}

// ---------- 统一账户余额（dev-board#425/#429） ----------

export interface SubscriptionBalance {
  active: boolean
  availableCents: number
  monthlyLimitCents: number
  monthlyUsedCents: number
  weeklyLimitCents: number
  weeklyUsedCents: number
}

export interface BillingBalance {
  balanceCents: number
  currency: 'CNY' | 'USD'
  plan: string | null
  subscription?: SubscriptionBalance
  /** 计费线 standard / circle / bqt；旧服务器缺席时按 standard */
  billingLine?: 'standard' | 'circle' | 'bqt'
}

/**
 * 统一账户余额。裸对象成功；未登录/未关联/官网不可达等一律 Envelope(code 1) 走
 * readEnvelope 的信封分支抛错，绝不会用余额 0 冒充失败。本期只读余额，不放充值入口
 * （App Store 3.1.3 硬约束，站外充值行动号召会触发强制内购）。
 *
 * 唯一传 `{ bare: true }` 的调用点：裸对象响应没有数字 code，其余端点一律走默认的
 * 严格判读（见 readEnvelope 规则 4，dev-board#425 二轮复审 N5）。
 */
export function billingBalance(): Promise<BillingBalance> {
  return request<BillingBalance>('/api/mobile/billing/balance', 'GET', undefined, { bare: true })
}

/** For the "no cloud access" sentence; a balance that cannot be read never fails the page. */
export function billingEntry(): Promise<PostpaidEntry> {
  return billingBalance().then(postpaidEntry, () => 'unknown' as const)
}

// ---------- 充值（dev-board#427，小程序走微信虚拟支付） ----------

/** 充值通道。不传这个字段是第一期行为（走站点默认通道）；小程序一律传 wxvp。 */
export type RechargeChannel = 'wxvp'

/** 契约的 present 全集（contract/schema/billing.schema.json）。小程序只会收到 virtual，
 *  其余取值照样解码：解码器是契约的实现，不是本页的实现。 */
export type RechargePresent = 'qrcode' | 'redirect' | 'virtual' | 'native' | 'app'

/** 服务端裸响应原文：不适用的键**不出现**（服务端 putIfPresent 对 null 与空串都不出键）。 */
export interface RawRechargeOrder {
  present: RechargePresent
  outTradeNo: string
  amountCents: number
  codeUrl?: string
  qrCode?: string
  redirectUrl?: string
  signData?: string
  paySig?: string
  signature?: string
  appAccountToken?: string
  appId?: string
  partnerId?: string
  prepayId?: string
  packageValue?: string
  nonceStr?: string
  timeStamp?: string
  sign?: string
}

/** 解码后的充值单：缺席的可选键一律是 null，不是空串也不是 undefined
 *  （contract/schema/billing.schema.json 的 recharge 段把这条钉死，
 *  contract/fixtures/billing.json 的 recharge 用例逐条对拍）。 */
export interface RechargeOrder {
  present: RechargePresent
  outTradeNo: string
  amountCents: number
  codeUrl: string | null
  qrCode: string | null
  redirectUrl: string | null
  /** present=virtual：签名原文，**必须原样透传**给 wx.requestVirtualPayment。
   *  端上重新 JSON.stringify 一遍键序/空白就变了，paySig 与 signature 立刻对不上。 */
  signData: string | null
  paySig: string | null
  signature: string | null
  /** present=native（iOS 内购，dev-board#426）：订单与 StoreKit 交易的挂钩 UUID。
   *  小程序侧永远是 null，留在这里是因为解码器实现的是契约而不是某一端。 */
  appAccountToken: string | null
  /** present=app（安卓微信 APP 支付，dev-board#428）：OpenSDK PayReq 的七个字段。小程序侧永远是 null。 */
  appId: string | null
  partnerId: string | null
  prepayId: string | null
  packageValue: string | null
  nonceStr: string | null
  timeStamp: string | null
  sign: string | null
}

export interface RechargeStatus {
  status: 'pending' | 'paid' | 'closed' | 'expired'
  paid: boolean
  amountCents: number
}

const optional = (v: string | undefined): string | null => (v ? v : null)

/** 生产解码路径。tests/contract.test.ts 拿 contract/fixtures/billing.json 的 recharge 段对拍它，
 *  不在测试里另抄一份结构体。 */
export function decodeRechargeOrder(raw: RawRechargeOrder): RechargeOrder {
  return {
    present: raw.present,
    outTradeNo: raw.outTradeNo,
    amountCents: raw.amountCents,
    codeUrl: optional(raw.codeUrl),
    qrCode: optional(raw.qrCode),
    redirectUrl: optional(raw.redirectUrl),
    signData: optional(raw.signData),
    paySig: optional(raw.paySig),
    signature: optional(raw.signature),
    appAccountToken: optional(raw.appAccountToken),
    appId: optional(raw.appId),
    partnerId: optional(raw.partnerId),
    prepayId: optional(raw.prepayId),
    packageValue: optional(raw.packageValue),
    nonceStr: optional(raw.nonceStr),
    timeStamp: optional(raw.timeStamp),
    sign: optional(raw.sign),
  }
}

/**
 * 创建充值单。裸对象成功，业务失败走信封（code 1 + kind）：
 * ALREADY_PAID / IDEMPOTENCY_CONFLICT 会连 outTradeNo 一起回来，调用方按 kind 分支恢复。
 *
 * idempotencyKey 由客户端生成并**先落盘再发**（服务端不代生成，缺失即 code 1 无 kind）。
 */
export function billingRecharge(opts: {
  channel: RechargeChannel
  productId: string
  amountCents: number
  idempotencyKey: string
  wxCode: string
}): Promise<RechargeOrder> {
  return request<RawRechargeOrder>('/api/mobile/billing/recharge', 'POST', { ...opts }, { bare: true }).then(
    decodeRechargeOrder,
  )
}

/** 查充值单状态。裸对象，三个字段都必有，没有可选键要补 null。 */
export function billingRechargeStatus(outTradeNo: string): Promise<RechargeStatus> {
  return request<RechargeStatus>('/api/mobile/billing/recharge/status', 'GET', { outTradeNo }, { bare: true })
}

// ---------- 引流页：一键手机号建号（dev-board#305） ----------

export interface WxStartResult {
  username: string
  displayName: string
  isNewUser: boolean
  /** 一次性登录票据（10 分钟有效），官网 /api/auth/wx-ticket 可换会话；手机号明文不回传 */
  ticket: string
}

/**
 * 把 button open-type="getPhoneNumber" 的 code 交给官网换号建号。
 *
 * 打的是官网（WEB_BASE_URL）不是插件云后端：响应是官网风格的裸 JSON
 * （成功含 user，失败含 error），不走 readEnvelope 那套信封判读。
 */
export function wxPhoneStart(code: string, ref: string): Promise<WxStartResult> {
  return new Promise((resolve, reject) => {
    wx.request({
      url: WEB_BASE_URL + '/api/auth/wx-phone',
      method: 'POST',
      data: { code, ref },
      header: { 'Content-Type': 'application/json' },
      success: (res) => {
        try { refuseMaintenance(WEB_BASE_URL, res.statusCode, res.data, res.header) } catch (e) { reject(e); return }
        if (maybeProcessed(res.statusCode, res.data)) { reject(new MaybeProcessedError()); return }
        const body = (res.data ?? {}) as {
          user?: { username: string; displayName: string }
          isNewUser?: boolean
          ticket?: string
          error?: string
          message?: string
        }
        if (res.statusCode >= 200 && res.statusCode < 300 && body.user) {
          resolve({
            username: body.user.username,
            displayName: body.user.displayName,
            isNewUser: body.isNewUser === true,
            ticket: body.ticket || '',
          })
          return
        }
        // 官网端错误码翻译成用户能行动的话（文案红线：不出现「登录/未授权/请先」）
        const msg =
          body.error === 'invalid_wx_code'
            ? t('error.wxAuthExpired')
            : body.error === 'unsupported_region'
              ? body.message || t('error.regionCnOnly')
              : body.error === 'rate_limited'
                ? t('error.rateLimited')
                : t('error.serviceUnavailable')
        reject(new ApiError(-1, msg))
      },
      fail: () => {
        reject(new ApiError(-1, t('error.unreachable')))
      },
    })
  })
}

// ---------- 项目与上传 ----------

/** 账号级云目录，裸数组。仅补旧记录的身份元数据，不修改其已锁定的上传地址。 */
export function defaultProject(): Promise<RelayProject> {
  return request<CatalogProject>('/api/mobile/catalog/default', 'POST', {}).then(fromCatalog)
}

export function myProjects(): Promise<RelayProject[]> {
  return request<CatalogProject[]>('/api/mobile/catalog', 'GET').then(items => {
    const projects = items.map(fromCatalog)
    const selected = getSelectedProject()
    const match = selected && projects.find(p => sameProject(p, selected))
    if (selected && match) setSelectedProject({ ...selected, projectUid: match.projectUid, locations: match.locations })
    const queue: unknown = wx.getStorageSync('awd.queue')
    if (Array.isArray(queue)) {
      for (const row of queue) {
        const target = projects.find(p => sameProject(p, { deviceId: row.deviceId, key: row.projectKey,
          name: row.projectName, deviceName: null, projectUid: row.projectUid }))
        if (target) row.projectUid = target.projectUid
      }
      wx.setStorageSync('awd.queue', queue)
    }
    return projects
  })
}

/** 影像投递状态，裸数组。ids 为空直接返回 []，不发请求。 */
export function mediaStatus(ids: string[]): Promise<MediaStatus[]> {
  if (ids.length === 0) return Promise.resolve([])
  return request<MediaStatus[]>('/api/mobile/media/status', 'GET', { clientMediaIds: ids.join(',') })
}

/** 上传一件现场影像到中转区。幂等键是 clientMediaId，弱网重传不会产生重复件。 */
export async function uploadMedia(opts: {
  filePath: string
  deviceId: string
  projectKey: string
  clientMediaId: string
  fileName: string
  mediaType: 'image' | 'video' | 'audio'
  capturedAt: string
  /** The account the capture was taken under; the upload is refused if the server reports another. */
  accountScope?: string
  onProgress?: (percent: number) => void
}): Promise<CaptureOrganization | undefined> {
  requireSession('/api/mobile/media')
  const wanted = captureOrganizationEnabled(), session = getSession(), generation = cloudGeneration
  // 云端 AI 的单独同意（dev-board#2650）：没有得到同意只是不整理，采集件照常上传
  const organize = wanted && (await cloudConsent()).state === 'ok'
  // 等的时候换了账户：这一件是上一个人的，不带着他的回答发给后一个人
  if (session !== getSession() || generation !== cloudGeneration) throw new ApiError(1, t('postpaid.refresh'))
  const headers = await cloudWriteHeaders('/api/mobile/media', 'POST', false, opts.accountScope)
  return new Promise((resolve, reject) => {
    const task = wx.uploadFile({
      url: BASE_URL + '/api/mobile/media',
      filePath: opts.filePath,
      timeout: 180000,
      name: 'file',
      header: headers,
      formData: {
        deviceId: opts.deviceId,
        projectKey: opts.projectKey,
        clientMediaId: opts.clientMediaId,
        fileName: opts.fileName,
        mediaType: opts.mediaType,
        capturedAt: opts.capturedAt,
        organize: organize ? 'true' : 'false',
      },
      success: (res) => {
        // uploadFile 的 res.data 是字符串，先解出来再走同一套信封判读。
        let body: unknown
        try {
          try {
            body = JSON.parse(res.data)
          } catch {
            throw new ApiError(-1, t('error.badResponse'))
          }
          readEnvelope<void>(res.statusCode, body, { session: headers['X-Session-Id'] ?? null })
          const value = (body as { organization?: CaptureOrganization }).organization
          resolve(value ?? (organize ? { state: 'unknown' } : wanted ? { state: 'failed', notice: t('cloudConsent.needed') } : undefined))
        } catch (e) {
          if (res.statusCode === 502 && e instanceof ApiError) e.uploadGateway = true
          reject(res.statusCode === 200 && e instanceof ApiError && e.code !== 4010 && isOrganizing(body) ? new CaptureOrganizingError(e.code) : e)
        }
      },
      fail: () => {
        reject(new ApiError(-1, t('error.unreachable')))
      },
    })
    if (opts.onProgress) {
      const onProgress = opts.onProgress
      task.onProgressUpdate((r) => onProgress(r.progress))
    }
  })
}

/** v4 UUID，小写。小程序没有 crypto.randomUUID 保证，用 Math.random 拼即可
 *  （只作幂等键，非安全用途）。 */
export function uuid(): string {
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
    const r = (Math.random() * 16) | 0
    const v = c === 'x' ? r : (r & 0x3) | 0x8
    return v.toString(16)
  })
}

/** File transfer endpoints keep successful payload fields alongside code. */
export function fileRequest<T>(path: string, data?: Record<string, unknown>, bare = false): Promise<T> {
  return request<T>(path, data ? 'POST' : 'GET', data, { bare, rootEnvelope: true })
}
export function downloadProjectContent(path: string, expectedSize: number): Promise<string> {
  requireSession(path)
  return new Promise((resolve, reject) => {
    let contentType = ''
    const task = wx.downloadFile({ url: BASE_URL + path, header: authHeader(),
      success: result => {
        if (result.statusCode === 503 && contentType === 'application/json') {
          wx.getFileSystemManager().readFile({ filePath: result.tempFilePath, encoding: 'utf8',
            success: ({ data }) => {
              try { refuseMaintenance(BASE_URL, 503, JSON.parse(String(data))) } catch (e) { if (e instanceof MaintenanceError) { reject(e); return } }
              reject(new ApiError(-1, t('files.error.transferFailed')))
            }, fail: () => reject(new ApiError(-1, t('files.error.transferFailed'))),
          })
          return
        }
        if (result.statusCode !== 200 || contentType !== 'application/octet-stream') { reject(new ApiError(-1, t('files.error.transferFailed'))); return }
        wx.getFileSystemManager().getFileInfo({ filePath: result.tempFilePath,
          success: info => {
            if (info.size === expectedSize) resolve(result.tempFilePath)
            else reject(new ApiError(-1, t('files.error.response')))
          }, fail: () => reject(new ApiError(-1, t('files.error.response'))),
        })
      }, fail: () => reject(new ApiError(-1, t('files.error.transferFailed'))),
    })
    task.onHeadersReceived(({ header }) => {
      for (const name of Object.keys(header)) {
        if (name.toLowerCase() === 'content-type') contentType = String(header[name]).split(';')[0].trim().toLowerCase()
      }
      // A JSON answer is let through: it may say the server is under maintenance.
      if (contentType !== 'application/octet-stream' && contentType !== 'application/json') task.abort()
    })
    task.onProgressUpdate(progress => {
      const limit = contentType === 'application/json' ? 65536 : expectedSize
      if (progress.totalBytesWritten > limit || progress.totalBytesExpectedToWrite > limit) task.abort()
    })
  })
}

export interface BackupConsent {
  cloudAccess?: import('./cloud-access').CloudAccess
  billing?: Partial<import('./cloud-access').PostpaidBilling> | null
  enabled: boolean
  decided: boolean
  subscriptionActive: boolean
  consentVersion: string | null
}
export function backupConsent(): Promise<BackupConsent> {
  return request<BackupConsent>('/api/mobile/backup-consent', 'GET', undefined, { bare: true })
}
export function setBackupConsent(enabled: boolean): Promise<BackupConsent> {
  return request<BackupConsent>('/api/mobile/backup-consent', 'PUT', { enabled, consentVersion: BACKUP_CONSENT_VERSION }, { bare: true })
}

/** Account-scoped personal workspace endpoints use code/data envelopes. */
export async function personalRequest<T>(path: string, method: 'GET' | 'POST' | 'PUT' = 'GET', data?: Record<string, unknown>): Promise<T> {
  const account = getSession()
  if (!account) throw new ApiError(4010, t('error.signInRequired'))
  const result = await request<T>('/api/mobile/' + path, method, data, { timeout: 240000 })
  if (getSession() !== account) throw new ApiError(4010, t('files.error.closed'))
  return result
}

const REPORT_UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

export interface AssistantReport {
  id: number
  status: string
  aiContentReport: true
  reporterResponse: string | null
  responsePublishedAt: string | null
}

/** Submit an AI content report via the shared /api/feedback multipart endpoint (aligned with iOS/Android/Harmony). */
export async function reportAssistant(conversationId: string, description: string, onAccepted?: (reportId: number) => void): Promise<number> {
  const account = getSession()
  if (!account) throw new ApiError(4010, t('error.signInRequired'))
  const id = typeof conversationId === 'string' ? conversationId.trim().toLowerCase() : ''
  const text = typeof description === 'string' ? description.trim() : ''
  if (!REPORT_UUID_RE.test(id) || !text || text.length > 2000) {
    throw new ApiError(1, t('error.badResponse'))
  }
  const payload = JSON.stringify({
    kind: 'BUG',
    text,
    page: 'mobile/personal/assistant',
    clientContext: { type: 'ai-content-report', platform: 'miniprogram', conversationId: id },
  })
  const boundary = 'awd-' + uuid()
  const body = `--${boundary}\r\nContent-Disposition: form-data; name="payload"\r\n\r\n${payload}\r\n--${boundary}--\r\n`
  const headers = { ...authHeader(), 'Content-Type': `multipart/form-data; boundary=${boundary}` }
  const receipt = await new Promise<{ id?: unknown }>((resolve, reject) => {
    wx.request({
      url: BASE_URL + '/api/feedback',
      method: 'POST',
      timeout: 30000,
      data: body,
      header: headers,
      success: (res) => {
        try {
          if (res.statusCode === 401) {
            const error = new ApiError(4010, t('error.signInRequired'))
            error.httpStatus = 401
            reject(error)
            return
          }
          resolve(readEnvelope<{ id?: unknown }>(res.statusCode, res.data, { session: account, header: res.header, writes: true }))
        } catch (e) {
          reject(e)
        }
      },
      fail: () => reject(new ApiError(-1, t('error.unreachable'))),
    })
  })
  const reportId = receipt?.id
  if (typeof reportId !== 'number' || !Number.isSafeInteger(reportId) || reportId <= 0) {
    throw new ApiError(-1, t('error.badResponse'))
  }
  onAccepted?.(reportId)
  if (getSession() !== account) throw new ApiError(4010, t('files.error.closed'))
  return reportId
}

/** Query the current account's AI content report progress via /api/feedback/mine. */
export async function assistantReport(id: number): Promise<AssistantReport | null> {
  if (!Number.isSafeInteger(id) || id <= 0) throw new ApiError(1, t('error.badResponse'))
  const account = getSession()
  if (!account) throw new ApiError(4010, t('error.signInRequired'))
  let data: { items?: unknown }
  try {
    data = await request<{ items?: unknown }>('/api/feedback/mine', 'GET')
  } catch (e) {
    if (e instanceof ApiError && e.httpStatus === 401) {
      const error = new ApiError(4010, t('error.signInRequired'))
      error.httpStatus = 401
      throw error
    }
    throw e
  }
  if (getSession() !== account) throw new ApiError(4010, t('files.error.closed'))
  if (!Array.isArray(data?.items)) throw new ApiError(-1, t('error.badResponse'))
  for (const raw of data.items) {
    if (!raw || typeof raw !== 'object') continue
    const item = raw as Record<string, unknown>
    if (item.id === id && item.aiContentReport === true && typeof item.status === 'string') {
      return {
        id,
        status: item.status,
        aiContentReport: true,
        reporterResponse: typeof item.reporterResponse === 'string' ? item.reporterResponse : null,
        responsePublishedAt: typeof item.responsePublishedAt === 'string' ? item.responsePublishedAt : null,
      }
    }
  }
  return null
}

// A preview target is not an archive destination. Consume once when opening the file page.
let personalPreview: { session: string | null; project: RelayProject } | null = null
export function setPersonalPreview(project: RelayProject): void { personalPreview = { session: getSession(), project } }
export function takePersonalPreview(): RelayProject | null {
  const value = personalPreview; personalPreview = null
  return value?.session === getSession() ? value?.project ?? null : null
}

export interface MediaUsage { usedBytes: number; quotaBytes: number; persistentUsedBytes?: number; persistentQuotaBytes?: number; persistentQuotaAvailable?: boolean }
/** Unknown or unavailable quota answers false: captures then stay on the phone. */
export function usageAllowsPersistentWrite(u: MediaUsage): boolean {
  if (u.persistentQuotaAvailable === false || typeof u.persistentQuotaBytes !== 'number') return false
  return u.persistentQuotaBytes > (u.persistentUsedBytes ?? 0)
}
/** 临时项目 has no desktop behind it: uploading there needs persistent cloud storage. Fails safe, except
 *  during maintenance: then the answer is unknown and the caller must leave the capture as it is. */
export function persistentCloudWritable(): Promise<boolean> {
  return request<MediaUsage>('/api/mobile/media/usage', 'GET', undefined, { bare: true })
    .then(usageAllowsPersistentWrite, (e: unknown) => { if (e instanceof MaintenanceError) throw e; return false })
}
export function isScratchProject(p: Pick<RelayProject, 'isDefault' | 'projectType'> | null | undefined): boolean {
  return !!p && (p.isDefault === true || p.projectType === 'SCRATCH')
}

export function cloudBillingState(): Promise<import('./cloud-access').PostpaidState> {
  return request('/api/mobile/billing/cloud-state', 'GET', undefined, { bare: true })
}
export async function reconnectCloud(): Promise<void> {
  invalidateCloudEpoch(); pauseCloudUploads()
  await cloudWriteHeaders('/api/mobile/media', 'POST', true)
}
export function resumeCloud(policyVersion: string): Promise<import('./cloud-access').PostpaidState> {
  return request('/api/mobile/billing/resume-cloud', 'POST', { policyVersion }, { bare: true })
}
export function acceptPostpaid(policyVersion: string): Promise<import('./cloud-access').PostpaidState> {
  return request('/api/mobile/billing/postpaid-accept', 'POST', { policyVersion }, { bare: true })
}
