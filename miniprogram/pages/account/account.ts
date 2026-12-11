import { t } from '../../utils/i18n'
import { accountFlowUrl } from '../../utils/account-flow'

/** Fixed origin only: never accept an arbitrary URL or pass credentials in the URL.
 *  No 业务域名 is configured, so the site is never embedded: show the address and copy it. */
Page({
  data: { url: '', hint: t('login.webFallback'), copyText: t('login.copyWebAddress') },
  onLoad(query: Record<string, string | undefined>) {
    this.setData({
      url: accountFlowUrl(query.flow, query.ref),
      hint: t('login.webFallback'),
      copyText: t('login.copyWebAddress'),
    })
  },
  onCopyUrl() { wx.setClipboardData({ data: this.data.url, success: () => wx.showToast({ icon: 'none', title: t('download.copied') }) }) },
})
