// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
/** What the phone apps say about prices (dev-board#2911): money instead of points, both ways to cloud services. */
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

const root = join(import.meta.dirname, '..')
const read = (p: string): string => readFileSync(join(root, p), 'utf8')
const locales = readdirSync(join(root, 'contract/strings')).filter((f) => f.endsWith('.json'))
  .map((f) => ({ code: f.slice(0, -5), s: JSON.parse(read(`contract/strings/${f}`)) as Record<string, string> }))
const holes = (text: string | undefined): string[] => [...(text ?? '').matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort()

test('no phone text counts in points or credits', () => {
  assert.equal(locales.length, 20)
  for (const { code, s } of locales) {
    assert.ok(!('subscription.credits' in s), code)
    for (const [key, text] of Object.entries(s)) {
      assert.doesNotMatch(text, /\bcredits\b|crédits\b|クレジット|크레딧|积分|積分|AI 额度|AI 額度|кредиты ИИ/i, `${code} ${key}`)
    }
  }
})

test('cloud services name both ways in: Personal Pro or pay as you go', () => {
  for (const { code, s } of locales) {
    for (const key of ['backup.subscriptionRequired', 'personal.subscription', 'personal.subscription.mainland',
      'guest.assistant', 'guest.calendar', 'intro.overview']) {
      assert.match(s[key], /Pro\b/, `${code} ${key}`)
      assert.ok(s[key].toLowerCase().includes(s['postpaid.title'].toLowerCase()), `${code} ${key}: ${s['postpaid.title']}`)
    }
  }
})

test('a price sentence carries both prices and the days; every amount is filled in', () => {
  for (const { code, s } of locales) {
    assert.deepEqual(holes(s['subscription.wxpay.intro']), ['days', 'months', 'price', 'standard'], code)
    assert.deepEqual(holes(s['subscription.wxpay.priceDays']), ['days', 'price'], code)
    assert.deepEqual(holes(s['subscription.store.intro']), ['months', 'price', 'standard'], code)
    assert.ok(s['recharge.desc'], code)
    for (const key of Object.keys(s).filter((k) => /^(subscription|recharge)\./.test(k))) {
      // Japanese "1回" means "each time", not an amount.
      assert.doesNotMatch(s[key].replace(/1 ?回/, ''), /[¥$€]|\d/, `${code} ${key} has a fixed amount`)
    }
  }
})

test('money given to try things is not called a free quota', () => {
  const by = Object.fromEntries(locales.map((l) => [l.code, l.s['postpaid.notice']]))
  assert.match(by['zh-Hans'], /赠送的钱/)
  assert.match(by['zh-Hant'], /贈送的錢/)
  assert.match(by.en, /money we gave you/)
  for (const [code, text] of Object.entries(by)) {
    assert.doesNotMatch(text, /赠送额度|贈送額度|Freikontingent|मुफ़्त कोटे|allowance|الحصة المجانية|kuota hadiah|hediye kota/i, code)
    for (const n of ['72', '120']) assert.ok(text.includes(n), `${code} keeps ${n} hours`)
  }
})

test('iPhone: automatic renewal and where to cancel stand directly above the buy button', () => {
  const view = read('ios/Sources/Features/Settings/SubscriptionView.swift')
  const pinned = view.slice(view.indexOf('.pinnedActions('), view.indexOf('.sheetTopBar('))
  const renewal = pinned.indexOf('tr("subscription.store.renewal")')
  assert.ok(renewal > 0 && renewal < pinned.indexOf('tr("subscription.store.buy"'))
  assert.equal(view.split('tr("subscription.store.renewal")').length, 2, 'said once')
  for (const { code, s } of locales) assert.match(s['subscription.store.renewal'], /Apple/, code)
  assert.ok(!view.includes('subscription.wxpay.term'), 'the WeChat sentence "no automatic renewal" is not for the App Store')
})

test('every recharge page says that the money does not expire', () => {
  for (const f of ['ios/Sources/Features/Settings/RechargeView.swift',
    'android/app/src/main/kotlin/com/aiworkdeck/mobile/features/settings/RechargeScreen.kt',
    'android/app/src/main/kotlin/com/aiworkdeck/mobile/features/settings/PlayRechargeScreen.kt']) {
    assert.ok(read(f).includes('tr("recharge.desc")'), f)
  }
  assert.ok(read('miniprogram/pages/recharge/recharge.ts').includes("t('recharge.desc')"))
  assert.ok(read('miniprogram/pages/recharge/recharge.wxml').includes('{{descText}}'))
})

test('mini program: subscription rows show money in the currency of the balance', async () => {
  let page: any
  ;(globalThis as any).Page = (value: any) => { page = value }
  const wx: any = { getStorageSync: (k: string) => k === 'awd.session' ? 'test-account' : undefined }
  ;(globalThis as any).wx = wx
  await import('../miniprogram/pages/settings/settings.ts')
  for (const [currency, sign] of [['CNY', '¥'], ['USD', '$']]) {
    wx.request = (o: any) => o.success({ statusCode: 200, data: { balanceCents: 0, currency, plan: 'paid',
      subscription: { active: true, availableCents: 2500, monthlyLimitCents: 74500, monthlyUsedCents: 22, weeklyLimitCents: 20000, weeklyUsedCents: 18600 } } })
    const p = { ...page, data: structuredClone(page.data), setData(v: any) { Object.assign(this.data, v) } }
    p.loadBalance()
    await new Promise((r) => setTimeout(r, 0))
    assert.deepEqual(p.data.subscriptionRows.slice(1).map((r: any) => r.value),
      [`${sign}25.00`, `${sign}186.00 / ${sign}200.00`, `${sign}0.22 / ${sign}745.00`])
  }
})
