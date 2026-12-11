// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { t, getLocale } from './i18n'
import type { LoginRegion } from './region'

/** Same pages as iOS Backend.swift privacyURL/termsURL and Android mobilePrivacyUrl/mobileTermsUrl.
 *  The mini program has no 业务域名 for web-view, so these are copied to the clipboard instead of opened. */
const LEGAL = {
  cn: { terms: 'https://www.aiworkdeck.com/zh/legal/terms?site=cn', privacy: 'https://www.aiworkdeck.com/zh/legal/mobile-privacy?site=cn' },
  intl: { terms: 'https://workdeck.ai/mobile-account/en/terms?site=intl', privacy: 'https://workdeck.ai/mobile-account/en/privacy?site=intl' },
}

/** Outside the login page there is no region switch: Chinese UI reads the mainland pages, other languages the international ones. */
export function legalRegion(): LoginRegion {
  return getLocale().startsWith('zh') ? 'cn' : 'intl'
}

export interface LegalLink { kind: 'terms' | 'privacy'; label: string; url: string }

export function legalLinks(region: LoginRegion = legalRegion()): LegalLink[] {
  return [
    { kind: 'terms', label: t('login.terms'), url: LEGAL[region].terms },
    { kind: 'privacy', label: t('privacy.policy'), url: LEGAL[region].privacy },
  ]
}

export function copyLegalLink(url: string): void {
  wx.setClipboardData({ data: url, success: () => wx.showToast({ icon: 'none', title: t('download.copied') }) })
}
