// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { t, isRtl } from '../../utils/i18n'
import { legalLinks, copyLegalLink, type LegalLink } from '../../utils/legal'

/** Signed-out stand-in for a feature (WeChat review 1.12.2): what it does, one way to sign in, and the legal pages.
 *  Login opens with navigateTo so the user can always come back. */
Component({
  properties: { text: { type: String, value: '' } },
  data: { dir: 'ltr', loginText: '', registerText: '', links: [] as LegalLink[] },
  lifetimes: { attached() { this.refresh() } },
  pageLifetimes: { show() { this.refresh() } },
  methods: {
    refresh() { this.setData({ dir: isRtl() ? 'rtl' : 'ltr', loginText: t('login.title'), registerText: t('login.register'), links: legalLinks() }) },
    onLogin() { wx.navigateTo({ url: '/pages/login/login' }) },
    onRegister() { wx.navigateTo({ url: '/pages/account/account?flow=register' }) },
    onLegal(e: { currentTarget: { dataset: { url: string } } }) { copyLegalLink(e.currentTarget.dataset.url) },
  },
})
