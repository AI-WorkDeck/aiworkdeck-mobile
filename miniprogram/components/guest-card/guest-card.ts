// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { t, isRtl } from '../../utils/i18n'
import { legalLinks, openLegal, type LegalLink } from '../../utils/legal'

/** Signed-out stand-in for a feature (WeChat review 1.12.2 and 1.12.3): what it does, capture that works without an
 *  account (photos, videos and audio stay on the phone), one way to sign in, and the legal pages shown in the app.
 *  Login opens with navigateTo so the user can always come back. */
Component({
  // captureFirst: only where the place is about capturing; elsewhere sign-in leads and capture stays second (dev-board#2337).
  properties: { text: { type: String, value: '' }, captureFirst: { type: Boolean, value: false } },
  data: { dir: 'ltr', captureText: '', loginText: '', links: [] as LegalLink[] },
  lifetimes: { attached() { this.refresh() } },
  pageLifetimes: { show() { this.refresh() } },
  methods: {
    refresh() { this.setData({ dir: isRtl() ? 'rtl' : 'ltr', captureText: t('guest.startCapture'), loginText: t('login.title'), links: legalLinks() }) },
    onCapture() {
      // Opened from the capture page's project picker: go back to it instead of stacking a second capture page.
      const pages = getCurrentPages()
      if (pages.length > 1 && pages[pages.length - 2]?.route === 'pages/index/index') wx.navigateBack()
      else wx.navigateTo({ url: '/pages/index/index' })
    },
    onLogin() { wx.navigateTo({ url: '/pages/login/login' }) },
    onLegal(e: { currentTarget: { dataset: { kind: string; region: string } } }) { openLegal(e.currentTarget.dataset) },
  },
})
