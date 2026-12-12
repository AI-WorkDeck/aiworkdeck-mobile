// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { t, isRtl } from '../../utils/i18n'
import { legalRegion } from '../../utils/legal'
import { LEGAL_TEXT, type LegalBlock } from '../../legal/text'

/** 用户协议 / 隐私政策 shown in the mini program (WeChat review 1.12.3: no copied external links).
 *  The text is the published page, copied by scripts/sync-mp-legal.mjs; no network call. */
Page({
  data: { dir: 'ltr', blocks: [] as LegalBlock[] },
  onLoad(query: { kind?: string; region?: string }) {
    const kind = query.kind === 'privacy' ? 'privacy' : 'terms'
    const region = query.region === 'cn' || query.region === 'intl' ? query.region : legalRegion()
    wx.setNavigationBarTitle({ title: kind === 'privacy' ? t('privacy.policy') : t('login.terms') })
    this.setData({ dir: isRtl() ? 'rtl' : 'ltr', blocks: LEGAL_TEXT[region][kind] })
  },
})
