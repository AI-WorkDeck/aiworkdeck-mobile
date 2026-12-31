// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { cloudConsent, getSession, setCaptureOrganizationEnabled } from '../../utils/api'
import { claimCloudConsent } from '../../utils/cloud-consent'
import { isRtl, t } from '../../utils/i18n'
import { maintenanceText } from '../../utils/maintenance'
import type { Metrics } from '../../utils/layout'
import { legalRegion, openLegal } from '../../utils/legal'

interface AppGlobal {
  globalData: { metrics: Metrics }
}

/** 云端功能用 AI 的单独同意（dev-board#2650）。mode：ask 第一次问；blocked 说过不、又打开了；yes 已同意，可撤回。 */
Page({
  session: null as string | null,
  agreed: false,
  closed: false,
  finish: (_agreed: boolean) => {},
  data: {
    metrics: {} as Metrics, dir: 'ltr', mode: 'ask', busy: false, error: '',
    navTitle: '', title: '', needed: '', text: '', agreeText: '', declineText: '', viewText: '', onceText: '',
  },
  onLoad(options: { mode?: string; id?: string }) {
    const mode = options.mode === 'blocked' || options.mode === 'yes' ? options.mode : 'ask'
    this.session = getSession()
    this.finish = claimCloudConsent(options.id)
    this.setData({
      metrics: getApp<AppGlobal>().globalData.metrics, dir: isRtl() ? 'rtl' : 'ltr', mode,
      navTitle: t('cloudConsent.setting'),
      title: t(mode === 'yes' ? 'cloudConsent.yes' : 'cloudConsent.title'),
      needed: mode === 'blocked' ? t('cloudConsent.needed') : '', text: t('cloudConsent.message'), agreeText: t('cloudConsent.agree'),
      declineText: t(mode === 'yes' ? 'cloudConsent.withdraw' : 'cloudConsent.decline'),
      viewText: t('cloudConsent.view'), onceText: t('cloudConsent.once'),
    })
  },
  /** 还在保存就退出：等保存有了结果再回话，不把一个已经给出的回答说成没回答。 */
  onUnload() { this.closed = true; if (!this.data.busy) this.finish(this.agreed) },
  onNotice() { openLegal({ kind: 'privacy', region: legalRegion() }) },
  onAgree() { this.save(true) },
  onDecline() { this.save(false) },
  async save(agree: boolean) {
    if (this.data.busy || this.session !== getSession()) return
    this.setData({ busy: true, error: '' })
    try {
      await cloudConsent(agree ? 'POST' : 'DELETE')
      if (this.session !== getSession()) return
      // 说了不就把自动整理关掉：设置里看得见，重新打开时会再给一次「同意」
      if (!agree) setCaptureOrganizationEnabled(false)
      this.agreed = agree
      if (!this.closed) wx.navigateBack()
    } catch {
      if (this.session !== getSession()) return
      if (this.closed) wx.showToast({ icon: 'none', title: maintenanceText() || t('cloudConsent.failed') })
      else this.setData({ error: maintenanceText() || t('cloudConsent.failed') })
    } finally {
      if (this.closed) this.finish(this.agreed)
      else this.setData({ busy: false })
    }
  },
})
