// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// Behaviour that depends on the brand the files were generated for. CI runs this file for the default brand, acme and onesite.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { BRAND_DEFAULT_LOCALE, BRAND_TOKENS, PLAN, RECHARGE, SITE, SUPPORTED_LOCALES } from '../miniprogram/utils/contract/brand'
import { STRINGS } from '../miniprogram/utils/contract/strings'
import { applyRegionLocale, getLocale, normalizeLocale, resolveSystemLocale, setLocale, setLocalePreference, type Locale } from '../miniprogram/utils/i18n'
import { L10n, tr } from '../harmony/entry/src/main/ets/design/L10n.ets'
import { BRAND_PLAN, BRAND_RECHARGE, SITES } from '../harmony/contract/src/main/ets/Brand.ets'
import { AccountRegion, billingAvailableIn, noticeLinksAccount, postpaidShownIn, regionOffered } from '../harmony/entry/src/main/ets/model/AccountRegion.ets'
import { t } from '../miniprogram/utils/i18n'
import { NOTICE_LINKS_ACCOUNT } from '../miniprogram/utils/cloud-access'

const g = globalThis as any
const pages: Record<string, any> = {} // a page registers itself once, on its first import
async function pageOf(name: string) {
  g.Page = (value: any) => { pages[name] = value }
  g.getApp = () => ({ globalData: { metrics: {} } })
  g.wx = { getStorageSync: () => undefined }
  await import(`../miniprogram/pages/${name}/${name}.ts`)
  return { ...pages[name], data: structuredClone(pages[name].data), setData(value: any) { Object.assign(this.data, value) } }
}
function signedIn() {
  const seen = { requests: [] as string[], back: 0, opened: [] as string[] }
  g.wx = {
    getStorageSync: (key: string) => key === 'awd.session' ? 'session' : undefined, setStorageSync() {}, setNavigationBarTitle() {},
    request: (r: any) => { seen.requests.push(r.url); r.fail?.({ errMsg: 'offline' }) },
    navigateBack: () => { seen.back++ }, navigateTo: ({ url }: { url: string }) => { seen.opened.push(url) },
  }
  return seen
}

test('recharge switch: off means no balance, subscription, postpaid or recharge, and no request for them', { skip: RECHARGE && 'on in this brand' }, async () => {
  const settings = await pageOf('settings')
  let seen = signedIn()
  settings.loadBalance(); await settings.loadPostpaid(); settings.onPostpaid(); settings.onRecharge()
  assert.deepEqual([seen.requests, seen.opened, settings.data.billingVisible], [[], [], false])
  const postpaid = await pageOf('postpaid')
  seen = signedIn()
  postpaid.onShow(); await postpaid.loadPostpaid(); postpaid.onRepay()
  assert.deepEqual([seen.requests, seen.opened, seen.back], [[], [], 1])
  const recharge = await pageOf('recharge')
  seen = signedIn()
  recharge.onLoad(); await recharge.onPay()
  assert.deepEqual([seen.requests, seen.back], [[], 1])
})

test('recharge switch: on keeps the group and its loads', { skip: !RECHARGE && 'off in this brand' }, async () => {
  const settings = await pageOf('settings')
  const seen = signedIn()
  await settings.loadPostpaid(); settings.onPostpaid()
  assert.equal(settings.data.billingVisible, true)
  assert.ok(seen.requests.length > 0)
  assert.deepEqual(seen.opened, ['/pages/postpaid/postpaid'])
})

test('the state of a plan is shown only when the site sells one', { skip: !RECHARGE && 'no billing in this brand' }, async () => {
  const settings = await pageOf('settings')
  signedIn()
  const balance = { balanceCents: 100, currency: 'CNY', subscription: { active: true, availableCents: 1, weeklyUsedCents: 1, weeklyLimitCents: 2, monthlyUsedCents: 1, monthlyLimitCents: 8 } }
  g.wx.request = (r: any) => r.success({ statusCode: 200, data: balance, header: {} })
  settings.loadBalance()
  await new Promise((done) => setTimeout(done, 20))
  assert.equal(settings.data.balanceVisible, true)
  assert.equal(settings.data.subscriptionRows.length, PLAN ? 4 : 0)
})

test('HarmonyOS: billing and pay-later rows follow what the brand sells', () => {
  assert.equal(billingAvailableIn(AccountRegion.cn), BRAND_RECHARGE)
  assert.equal(billingAvailableIn(AccountRegion.intl), false)
  for (const region of [AccountRegion.cn, AccountRegion.intl].filter(regionOffered)) {
    assert.equal(postpaidShownIn(region), BRAND_RECHARGE && SITES.find((s) => s.id === region)!.topUp)
  }
  if (!BRAND_RECHARGE) assert.equal(BRAND_PLAN, false)
})

test('texts that ask for a plan or a top-up change when the account site sells none', () => {
  const before = L10n.site
  const variant = (key: string, sold: boolean, suffix: string) => STRINGS[sold ? key : key + suffix]!['zh-Hans']!.replace(/\[\[(.+?)\]\]/g, (_, name) => BRAND_TOKENS['zh-Hans']![name]!)
  setLocale('zh-Hans'); L10n.locale = 'zh-Hans'
  for (const key of ['personal.subscription', 'backup.subscriptionRequired', 'intro.overview', 'guest.assistant', 'guest.calendar']) {
    assert.equal(t(key), variant(key, SITE.plan, '.noPlan'), key)
    for (const site of SITES) { L10n.site = site.id; assert.equal(tr(key), variant(key, site.plan, '.noPlan'), `${site.id} ${key}`) }
  }
  assert.equal(t('assistants.chat.noBalance'), variant('assistants.chat.noBalance', SITE.topUp, '.noTopUp'))
  for (const site of SITES) { L10n.site = site.id; assert.equal(tr('assistants.chat.noBalance'), variant('assistants.chat.noBalance', site.topUp, '.noTopUp')) }
  L10n.site = before
})

test('the "no cloud access" notice links to the account only where something is sold', () => {
  const read = (file: string) => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  assert.equal(NOTICE_LINKS_ACCOUNT, SITE.plan || SITE.topUp)
  for (const site of SITES) assert.equal(noticeLinksAccount(site.id as AccountRegion), site.plan || site.topUp, site.id)
  const wxml = read('miniprogram/pages/personal/personal.wxml'), ets = read('harmony/entry/src/main/ets/pages/Personal.ets'), swift = read('ios/Sources/Features/Personal/PersonalWorkspaceView.swift')
  const links = [...wxml.matchAll(/<button wx:if="{{([^}]*)}}" bindtap="onSettings">/g)].map((m) => m[1])
  assert.deepEqual(links, ['assistantAllowed ? !status.backupEnabled : accountLink', '!calendarAllowed && accountLink'])
  assert.equal(ets.split('noticeLinksAccount(ServiceLocator.region)').length - 1, 2)
  assert.equal(swift.split('} else if subscriptionNoticeLinksAccount() {').length - 1, 2)
  assert.equal(swift.split('Button(tr("settings.account"))').length - 1, 4, 'two next to the Pro button, two alone')
})

test('the whole billing group of the settings page depends on the switch', () => {
  const wxml = readFileSync(new URL('../miniprogram/pages/settings/settings.wxml', import.meta.url), 'utf8')
  const group = /<block wx:if="{{billingVisible}}">([\s\S]*?)<\/block>/.exec(wxml)?.[1] ?? ''
  for (const part of ['billingLabel', 'balanceVisible', 'subscriptionRows', 'onPostpaid']) assert.ok(group.includes(part), part)
})

test('every phone language and region ends in a language this brand offers', () => {
  const offered = SUPPORTED_LOCALES.map((l) => l.code)
  assert.ok(offered.includes(BRAND_DEFAULT_LOCALE))
  const before = getLocale()
  for (const tag of ['pt', 'pt_PT', 'zh-HK', 'zh_CN', 'zh', 'in', 'id-ID', 'tr-TR', 'en-GB', 'sv-SE', '']) {
    for (const fallback of ['zh-Hans', 'en'] as Locale[]) {
      assert.ok(offered.includes(normalizeLocale(tag, fallback)), `mini program ${tag} ${fallback}: ${normalizeLocale(tag, fallback)}`)
      assert.ok(offered.includes(L10n.normalize(tag, fallback)), `HarmonyOS ${tag} ${fallback}: ${L10n.normalize(tag, fallback)}`)
      g.wx = { getSystemInfoSync: () => ({ language: tag }), getStorageSync: () => undefined, setStorageSync() {}, removeStorageSync() {} }
      assert.ok(offered.includes(resolveSystemLocale(fallback)), `system ${tag} ${fallback}`)
      for (const code of [setLocalePreference('system', fallback), applyRegionLocale(fallback)]) assert.ok(offered.includes(code), `preference ${tag} ${fallback}: ${code}`)
    }
  }
  for (const code of Object.keys(STRINGS['login.region.cn']!)) { setLocale(code as Locale); assert.ok(offered.includes(getLocale()), code) }
  setLocale(before)
})
