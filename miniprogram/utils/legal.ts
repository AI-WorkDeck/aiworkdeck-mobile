// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { t, getLocale } from './i18n'
import type { LoginRegion } from './region'

/** Outside the login page there is no region switch: Chinese UI reads the mainland pages, other languages the international ones. */
export function legalRegion(): LoginRegion {
  return getLocale().startsWith('zh') ? 'cn' : 'intl'
}

export interface LegalLink { kind: 'terms' | 'privacy'; label: string; region: LoginRegion }

export function legalLinks(region: LoginRegion = legalRegion()): LegalLink[] {
  return [
    { kind: 'terms', label: t('login.terms'), region },
    { kind: 'privacy', label: t('privacy.policy'), region },
  ]
}

/** The texts are the published pages (iOS Backend.swift privacyURL/termsURL, Android mobilePrivacyUrl/mobileTermsUrl),
 *  bundled by scripts/sync-mp-legal.mjs: the mini program has no 业务域名 for web-view, and WeChat review 1.12.3
 *  rejected copied external links, so they open as an in-app page. */
export function openLegal(link: { kind: string; region: string }): void {
  wx.navigateTo({ url: `/pages/legal/legal?kind=${link.kind}&region=${link.region}` })
}
