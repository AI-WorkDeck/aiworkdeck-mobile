import { getSession } from '../../utils/api'
import type { Metrics } from '../../utils/layout'
import { t, isRtl } from '../../utils/i18n'

interface AppGlobal { globalData: { metrics: Metrics } }
/** Signed-out entry from a scan. Accounts are set up on the desktop or website; the login page explains that in place
 *  (WeChat review 1.12.3: no copied links, nothing that sends the visitor elsewhere). */
Page({
  data: {
    metrics: {} as Metrics,
    title: '', hint: '', registerText: '', loginText: '', notNowText: '', direction: 'ltr',
  },
  onLoad() {
    this.setData({ metrics: getApp<AppGlobal>().globalData.metrics })
  },
  onShow() {
    this.setData({ title: t('intro.title'), hint: t('intro.overview'), registerText: t('login.register'), loginText: t('login.title'), notNowText: t('login.notNow'), direction: isRtl() ? 'rtl' : 'ltr' })
  },
  onRegister() { wx.navigateTo({ url: '/pages/login/login?help=register' }) },
  onEnterApp() {
    // navigateTo, not reLaunch: the login page must keep a way back (WeChat review, 2026-11-16).
    if (getSession()) wx.reLaunch({ url: '/pages/index/index' })
    else wx.navigateTo({ url: '/pages/login/login' })
  },
  onNotNow() { wx.reLaunch({ url: '/pages/personal/personal' }) },
})
