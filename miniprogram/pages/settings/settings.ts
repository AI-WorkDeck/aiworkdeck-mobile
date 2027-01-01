import { COLOR, PLAN, RECHARGE } from '../../utils/contract/brand'
import { MaintenanceError, cloudBillingState, knownOr } from '../../utils/api'
import { captureOrganizationEnabled, setCaptureOrganizationEnabled, personalAccountScope } from '../../utils/api'
import { chooseBackupConsent } from '../../utils/backup-consent'
import { openCloudConsent } from '../../utils/cloud-consent'
import { postpaidEntry } from '../../utils/cloud-access'
/**
 * 「我的」页（dev-board#535）。
 *
 * 起因是第二期上线后的实测反馈：充值入口挂在项目页页脚、且只在余额行可见时才渲染，
 * 而没有官网账户的用户余额是 NOT_CONNECTED、整行不渲染——充值口在界面上根本找不到。
 * 现在账户相关的东西（手机号、余额、充值、退出登录、版本）统一收进这一页，
 * 项目页只管选项目。
 *
 * 余额行与充值入口的显隐规则一律走契约（contract/schema/billing.schema.json 的 UI 映射，
 * 实现在 utils/money.ts 的 balanceRowForError），按 kind 分支，不匹配 message 措辞。
 */
import { billingBalance, getAccountUser, getPhone, logout, maskPhone, backupConsent, setBackupConsent, getSession, cloudConsent } from '../../utils/api'
import type { ApiError, BillingBalance } from '../../utils/api'
import type { Metrics } from '../../utils/layout'
import {
  t,
  getLocalePreference,
  setLocalePreference,
  getCurrentLanguageLabel,
  getLanguagePickerOptions,
  isRtl,
  type LocalePreference,
} from '../../utils/i18n'
import { balanceRowForError, formatMoney } from '../../utils/money'
import { followMaintenance, maintenanceText } from '../../utils/maintenance'
import { personalName } from '../../utils/identity'
import { CAPS } from '../../utils/contract/capabilities'
import { legalLinks, openLegal, type LegalLink } from '../../utils/legal'

interface AppGlobal {
  globalData: { metrics: Metrics }
}

/** 本端有没有充值通道：contract/capabilities.json 的 recharge，**非 false 即有**
 *  （小程序当前是微信虚拟支付 virtual）。生成物把它收窄成了字面量类型，这里放宽一档再比——
 *  页面不该写死某一种通道名，将来多一种通道也不用改这一页。 */
const CAN_RECHARGE: boolean = RECHARGE && (CAPS.recharge as string | false) !== false

/** 金额格式化按契约统一口径（contract/schema/billing.schema.json），不在这里重写。 */
function formatBalance(b: BillingBalance): string {
  return t('balance.amount', { amount: formatMoney(b.balanceCents, b.currency) })
}

/** 小程序版本号。体验版 / 开发版拿不到，回落 settings.devBuild。 */
function miniProgramVersion(): string {
  try {
    const info = wx.getAccountInfoSync()
    return info.miniProgram.version || t('settings.devBuild')
  } catch {
    return t('settings.devBuild')
  }
}

/** 分组标题：费用 / 云端存储 / 影像 / 通用 / 关于 */
function groupLabels() {
  return {
    billingLabel: t('settings.billing'),
    cloudLabel: t('settings.cloud'),
    mediaLabel: t('settings.media'),
    generalLabel: t('settings.general'),
    aboutLabel: t('settings.about'),
  }
}

/** 顶部账号名：显示名优先，其次用户名；手机号 / 邮箱 / 桌面端占位名不当名字（dev-board#2256），
 *  都不是名字时显示「已登录」。脱敏手机号固定在名字下面一行。 */
function accountState() {
  const user = getAccountUser()
  const phoneText = maskPhone(getPhone())
  const accountName = personalName(user?.displayName) || personalName(user?.username) || t('settings.signedIn')
  return { accountName, phoneText: phoneText === accountName ? '' : phoneText }
}

/** Signed out (WeChat review 1.12.2): settings stay reachable with language, version and legal pages only; no account requests. */
function guestState() {
  return { guest: !getSession(), signInText: t('login.title'), links: legalLinks() }
}

function languageState() {
  const options = getLanguagePickerOptions()
  const pref = getLocalePreference()
  const idx = Math.max(0, options.findIndex((o) => o.code === pref))
  return {
    dir: isRtl() ? 'rtl' : 'ltr',
    languageLabel: t('settings.language'),
    languageValue: getCurrentLanguageLabel(),
    languageOptions: options,
    languageIndex: idx,
  }
}

Page({
  organizationScope: null as string | null,
  data: {
    postpaidTitle: '', postpaidStatus: '', postpaidStatusFailed: false,
    organizeEnabled: false, cloudConsentAnswer: '', cloudConsentText: '', organizeTitle: t('organize.title'), organizeHint: t('organize.hint'), cloudConsentTitle: t('cloudConsent.setting'),
    metrics: {} as Metrics,
    dir: 'ltr',
    navTitle: t('settings.title'),
    accountLabel: t('settings.account'),
    phoneText: '',
    accountName: '',
    ...groupLabels(),
    balanceTitle: t('balance.title'),
    // 未知态（还没拉到结果）不渲染，避免先出现空壳行再消失的首帧闪烁（与项目页原来同一口径）
    balanceVisible: false,
    balanceText: '',
    subscriptionRows: [] as { label: string, value: string }[],
    // 充值入口跟余额行分开算：NOT_CONNECTED 时行在、入口也要在（dev-board#535）
    /** The brand's switch for balance, subscription, postpaid and recharge. */
    billingVisible: RECHARGE,
    rechargeVisible: false,
    bqt: false,
    bqtHint: '',
    rechargeText: t('recharge.entry'),
    // 「充值后即开通统一账户」只在 NOT_CONNECTED 时说，别的态说这句是废话
    openHint: '',
    languageLabel: t('settings.language'),
    languageValue: '',
    languageOptions: [] as { code: LocalePreference; label: string }[],
    languageIndex: 0,
    versionLabel: t('settings.version'),
    versionText: '',
    signOutText: t('common.signOut'),
    backupTitle: t('backup.title'), backupText: '', backupBusy: false,
    guest: false, signInText: '', links: [] as LegalLink[],
  },

  unfollow: null as (() => void) | null,
  onLoad() {
    this.unfollow = followMaintenance(this, ['balanceText', 'backupText'], () => { this.loadPostpaid(); this.loadBalance(); this.loadBackup(); this.loadCloudConsent() })
    const app = getApp<AppGlobal>()
    this.setData({
      metrics: app.globalData.metrics,
      navTitle: t('settings.title'),
      accountLabel: t('settings.account'),
      ...accountState(),
      ...groupLabels(),
      balanceTitle: t('balance.title'),
      rechargeText: t('recharge.entry'),
      versionLabel: t('settings.version'),
      versionText: miniProgramVersion(),
      signOutText: t('common.signOut'),
      backupTitle: t('backup.title'),
      ...languageState(),
      ...guestState(),
      organizeTitle: t('organize.title'), organizeHint: t('organize.hint'), cloudConsentTitle: t('cloudConsent.setting'),
    })
  },

  onUnload() { this.unfollow?.(); this.unfollow = null },

  onShow() {
    this.organizationScope = personalAccountScope()
    this.setData({
      organizeEnabled: captureOrganizationEnabled(),
      navTitle: t('settings.title'),
      accountLabel: t('settings.account'),
      ...accountState(),
      ...groupLabels(),
      balanceTitle: t('balance.title'),
      rechargeText: t('recharge.entry'),
      versionLabel: t('settings.version'),
      versionText: miniProgramVersion(),
      signOutText: t('common.signOut'),
      backupTitle: t('backup.title'),
      ...languageState(),
      ...guestState(),
      organizeTitle: t('organize.title'), organizeHint: t('organize.hint'), cloudConsentTitle: t('cloudConsent.setting'),
    })
    if (this.data.guest) return
    // 从充值页返回也走这里：付完钱回来余额要是新的
    this.loadPostpaid()
    this.loadBalance()
    this.loadBackup()
    this.loadCloudConsent()
  },

  onOrganizeChange(e: { detail: { value: boolean } }) {
    if (this.organizationScope !== personalAccountScope()) return
    if (e.detail.value) { this.enableOrganize(); return }
    setCaptureOrganizationEnabled(false)
    this.setData({ organizeEnabled: false })
  },
  /** 打开前先要有云端 AI 的单独同意（dev-board#2650）；没有同意开关就弹回去。 */
  async enableOrganize() {
    const scope = this.organizationScope
    try {
      const { state } = await cloudConsent()
      const allowed = state === 'ok' || await openCloudConsent(state)
      if (scope === personalAccountScope() && allowed) setCaptureOrganizationEnabled(true)
    } catch {
      if (scope === personalAccountScope()) wx.showToast({ icon: 'none', title: maintenanceText() || t('cloudConsent.failed') })
    }
    this.setData({ organizeEnabled: captureOrganizationEnabled() })
    this.loadCloudConsent()
  },
  async loadCloudConsent() {
    const session = getSession()
    try {
      const { state, answer } = await cloudConsent()
      if (session !== getSession()) return
      // 在电脑上或 Word 里说了不：这里的开关也跟着关
      if (state === 'blocked') setCaptureOrganizationEnabled(false)
      this.setData({ cloudConsentAnswer: answer, cloudConsentText: answer ? t('cloudConsent.' + answer) : '', organizeEnabled: captureOrganizationEnabled() })
    } catch { /* 查不到就不显示这一行；开关照旧，整理由服务端把关 */ }
  },
  async onCloudConsent() {
    await openCloudConsent(this.data.cloudConsentAnswer === 'yes' ? 'yes' : 'blocked')
    this.setData({ organizeEnabled: captureOrganizationEnabled() })
    this.loadCloudConsent()
  },

  onLanguageChange(e: { detail: { value: string | number } }) {
    const idx = Number(e.detail.value)
    const option = this.data.languageOptions[idx]
    if (!option) return
    setLocalePreference(option.code)
    this.setData({
      navTitle: t('settings.title'),
      accountLabel: t('settings.account'),
      ...accountState(),
      ...groupLabels(),
      balanceTitle: t('balance.title'),
      rechargeText: t('recharge.entry'),
      versionLabel: t('settings.version'),
      versionText: miniProgramVersion(),
      signOutText: t('common.signOut'),
      backupTitle: t('backup.title'),
      ...languageState(),
      ...guestState(),
      organizeTitle: t('organize.title'), organizeHint: t('organize.hint'), cloudConsentTitle: t('cloudConsent.setting'),
    })
    if (this.data.guest) return
    this.loadPostpaid()
    this.loadBalance()
    this.loadBackup()
    this.loadCloudConsent()
  },

  onSignIn() { wx.navigateTo({ url: '/pages/login/login' }) },
  onLegal(e: { currentTarget: { dataset: { kind: string; region: string } } }) { openLegal(e.currentTarget.dataset) },

  /** 成功显示金额、充值入口按本端能力显隐；失败一律按 kind 走 balanceRowForError。 */
  loadBalance() {
    if (!RECHARGE) return
    billingBalance()
      .then((b) => {
        const bqt = postpaidEntry(b) === 'bqt'
        this.setData({
          balanceVisible: true,
          balanceText: formatBalance(b),
          subscriptionRows: bqt || !PLAN ? [] : [
            { label: t('subscription.store.title'), value: t(b.subscription?.active ? 'subscription.status.active' : 'subscription.status.none') },
            ...(b.subscription?.active ? [
              { label: t('subscription.available'), value: formatMoney(b.subscription.availableCents, b.currency) },
              // 国际站 Pro 没有每周上限，官网把周上限写成与每 30 天相同：这一行就不显示（dev-board#2991）
              ...(b.subscription.weeklyLimitCents > 0 && !(b.subscription.monthlyLimitCents > 0 && b.subscription.weeklyLimitCents >= b.subscription.monthlyLimitCents) ? [
                { label: t('subscription.weekly'), value: `${formatMoney(b.subscription.weeklyUsedCents, b.currency)} / ${formatMoney(b.subscription.weeklyLimitCents, b.currency)}` },
              ] : []),
              { label: t('subscription.monthly'), value: `${formatMoney(b.subscription.monthlyUsedCents, b.currency)} / ${formatMoney(b.subscription.monthlyLimitCents, b.currency)}` },
            ] : []),
          ],
          // 包晴天律师只在包晴天 App 充值：本站充值会被服务端以 bqt_recharge_via_bqt 拒绝，
          // 而虚拟支付是先扣钱后到账，所以充值、后付费还款一律收起
          bqt,
          bqtHint: bqt ? t('bqt.rechargeInBqt') : '',
          rechargeVisible: CAN_RECHARGE && !bqt,
          openHint: '',
        })
      })
      .catch((err: ApiError) => {
        const plan = balanceRowForError(err.kind, CAN_RECHARGE)
        this.setData({
          subscriptionRows: [],
          balanceVisible: plan.showRow,
          balanceText: err instanceof MaintenanceError ? err.message : plan.textKey ? t(plan.textKey) : '',
          rechargeVisible: plan.showRecharge,
          openHint: plan.textKey === 'balance.notConnected' ? t('recharge.openHint') : '',
        })
      })
  },

  async loadBackup() {
    const session = getSession()
    try {
      const state = await backupConsent()
      if (session === getSession()) this.setData({ backupText: t(state.enabled ? 'backup.enabled' : 'backup.disabled') })
    } catch { if (session === getSession()) this.setData({ backupText: maintenanceText() || t('backup.error') }) }
  },

  async onBackup() {
    if (this.data.backupBusy) return
    const session = getSession()
    this.setData({ backupBusy: true })
    try {
      const state = await backupConsent()
      if (session !== getSession()) return
      if (state.enabled) {
        const result = await wx.showModal({ title: t('backup.disable'), content: t('backup.disableMessage') })
        if (result.confirm && session === getSession()) await setBackupConsent(false)
      } else { await chooseBackupConsent(state) }
      if (session === getSession()) await this.loadBackup()
    } catch (e) {
      if (session === getSession()) wx.showToast({ icon: 'none', title: knownOr(e, 'backup.error') })
    } finally { this.setData({ backupBusy: false }) }
  },

  /** 后付费在设置页只占一行：一个词的状态，详情、条款与操作都在 pages/postpaid。 */
  async loadPostpaid() {
    if (!RECHARGE) return
    const session = getSession()
    this.setData({ postpaidTitle: t('postpaid.title') })
    try {
      const state = await cloudBillingState()
      if (session !== getSession()) return
      const b = state.billing
      const restricted = b.accepted && !state.cloudAccess.canUse
      this.setData({
        postpaidStatus: b.debtCents > 0 ? formatMoney(b.debtCents, b.cashCurrency)
          : !b.accepted ? t('postpaid.status.off')
          : restricted ? t('postpaid.status.restricted') : t('postpaid.status.on'),
        postpaidStatusFailed: b.debtCents > 0 || restricted,
      })
    } catch { if (session === getSession()) this.setData({ postpaidStatus: '—', postpaidStatusFailed: false }) }
  },
  onPostpaid() { if (RECHARGE) wx.navigateTo({ url: '/pages/postpaid/postpaid' }) },

  onRecharge() {
    if (!RECHARGE || this.data.bqt) return
    wx.navigateTo({ url: '/pages/recharge/recharge' })
  },

  onLogout() {
    wx.showModal({
      title: t('common.signOut'),
      content: t('settings.signOut.confirm'),
      confirmText: t('settings.signOut.action'),
      confirmColor: COLOR.danger, // 原生 API 参数无法用 CSS 变量
      success: (res) => {
        if (res.confirm) {
          logout()
          wx.reLaunch({ url: '/pages/login/login' })
        }
      },
    })
  },
})
