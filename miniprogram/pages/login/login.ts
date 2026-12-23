import { SITES } from '../../utils/contract/brand'
import { accountLogin } from '../../utils/api'
import type { ApiError } from '../../utils/api'
import type { Metrics } from '../../utils/layout'
import {
  t,
  applyRegionLocale,
  getLocalePreference,
  setLocalePreference,
  getCurrentLanguageLabel,
  getLanguagePickerOptions,
  isRtl,
} from '../../utils/i18n'
import { CAPS } from '../../utils/contract/capabilities'
import { localeFor, regionView, type LoginRegion } from '../../utils/region'
import { legalLinks, openLegal } from '../../utils/legal'

interface AppGlobal { globalData: { metrics: Metrics } }
function boundTexts(region: LoginRegion) {
  const options = getLanguagePickerOptions()
  const pref = getLocalePreference()
  const idx = Math.max(0, options.findIndex((o) => o.code === pref))
  return {
    dir: isRtl() ? 'rtl' : 'ltr',
    languageValue: getCurrentLanguageLabel(),
    languageOptions: options,
    languageIndex: idx,
    navTitle: t('login.title'), phoneLabel: t('login.phone'), phonePlaceholder: t('login.phonePlaceholder'),
    passwordLabel: t('login.password'), passwordPlaceholder: t('login.passwordPlaceholder'),
    submitText: t('login.title'), workingText: t('login.working'), hintText: t('login.passwordHint'),
    registerText: t('login.register'), resetText: t('login.forgotPassword'), webHint: t('login.webHintMiniProgram'),
    helpTexts: { register: t('login.accountHelp.register'), reset: t('login.accountHelp.reset') }, keepCapturingText: t('login.keepCapturing'), closeText: t('common.close'),
    regionCnText: t('login.region.cn'), regionIntlText: t('login.region.intl'),
    regionA11y: `${t('login.region.a11y')}: ${t(region === 'intl' ? 'login.region.intl' : 'login.region.cn')}`,
    notNowText: t('login.notNow'), links: legalLinks(region),
  }
}
Page({
  data: {
    metrics: {} as Metrics, phone: '', password: '', loggingIn: false, submitDisabled: true,
    regionChoice: SITES.length > 1, region: 'cn' as LoginRegion, help: '' as '' | 'register' | 'reset', ...boundTexts('cn'), ...regionView('cn', CAPS.intlAccount),
  },
  onLoad(query: { help?: string } = {}) {
    applyRegionLocale(localeFor('cn'))
    const help = query.help === 'register' || query.help === 'reset' ? query.help : ''
    this.setData({ metrics: getApp<AppGlobal>().globalData.metrics, help, ...boundTexts('cn'), ...regionView('cn', CAPS.intlAccount) })
  },
  onUnload() { applyRegionLocale(localeFor('cn')) },
  refreshButtons() {
    this.setData({ submitDisabled: this.data.loggingIn || this.data.phone.length !== 11 || !this.data.password })
  },
  onToggleRegion() {
    if (this.data.loggingIn) return
    const region: LoginRegion = this.data.region === 'cn' ? 'intl' : 'cn'
    applyRegionLocale(localeFor(region))
    this.setData({ region, phone: '', password: '', ...boundTexts(region), ...regionView(region, CAPS.intlAccount) }, () => this.refreshButtons())
  },
  onLanguageChange(e: { detail: { value: string | number } }) {
    if (this.data.loggingIn) return
    const idx = Number(e.detail.value)
    const option = this.data.languageOptions[idx]
    if (!option) return
    const region = this.data.region
    setLocalePreference(option.code, localeFor(region))
    this.setData({ ...boundTexts(region), ...regionView(region, CAPS.intlAccount) })
  },
  onLegal(e: { currentTarget: { dataset: { kind: string; region: string } } }) { openLegal(e.currentTarget.dataset) },
  /** WeChat review: login must be cancellable. Back if there is a page to return to, else the signed-out main page. */
  onNotNow() {
    if (getCurrentPages().length > 1) wx.navigateBack()
    else wx.reLaunch({ url: '/pages/personal/personal' })
  },
  onPhoneInput(e: { detail: { value: string } }) {
    if (this.data.loggingIn) return
    this.setData({ phone: e.detail.value.replace(/\D/g, '').slice(0, 11) }, () => this.refreshButtons())
  },
  onPasswordInput(e: { detail: { value: string } }) {
    if (this.data.loggingIn) return
    this.setData({ password: e.detail.value }, () => this.refreshButtons())
  },
  // WeChat review 1.12.3: nothing a reviewer can reach copies a link or sends them elsewhere. Accounts and passwords are
  // set up on the desktop or website, so these explain that in place, next to a way to keep capturing.
  onRegister() { this.openHelp('register') },
  onReset() { this.openHelp('reset') },
  openHelp(help: 'register' | 'reset') {
    if (this.data.loggingIn) return
    this.setData({ password: '', help }, () => this.refreshButtons())
  },
  onCloseHelp() { this.setData({ help: '' }) },
  /** Signed out, capture works on its own: leave login for the capture page without stacking another login. */
  onKeepCapturing() { wx.redirectTo({ url: '/pages/index/index' }) },
  async onLogin() {
    if (this.data.submitDisabled || !this.data.showLogin) return
    this.setData({ loggingIn: true }, () => this.refreshButtons())
    try {
      await accountLogin(this.data.phone, this.data.password)
      this.setData({ password: '' })
      wx.reLaunch({ url: '/pages/personal/personal' })
    } catch (error) {
      wx.showToast({ icon: 'none', title: (error as ApiError).message })
    } finally {
      this.setData({ loggingIn: false }, () => this.refreshButtons())
    }
  },
})
