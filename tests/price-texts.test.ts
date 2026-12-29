// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
/** What the phone apps say about prices (dev-board#2911): money instead of points, and only ways that really work. */
import test from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { BRAND_TOKENS } from '../miniprogram/utils/contract/brand.ts'

const root = join(import.meta.dirname, '..')
const read = (p: string): string => readFileSync(join(root, p), 'utf8')
const locales = readdirSync(join(root, 'contract/strings')).filter((f) => f.endsWith('.json'))
  // The name of the plan is filled in as a reader sees it; the other tokens stay.
  .map((f) => ({ code: f.slice(0, -5), s: JSON.parse(read(`contract/strings/${f}`).replace(/\[\[(plan(?:\.full)?)\]\]/g, (_, name) => BRAND_TOKENS[f.slice(0, -5)]![name]!)) as Record<string, string> }))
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

const CLOUD_BASES = ['backup.subscriptionRequired', 'personal.subscription']
const namesPostpaid = (s: Record<string, string>, key: string): boolean => s[key].toLowerCase().includes(s['postpaid.title'].toLowerCase())

test('pay as you go is named only in the sentence for phones that can turn it on', () => {
  for (const { code, s } of locales) {
    for (const key of CLOUD_BASES.map((k) => `${k}.postpaid`)) {
      assert.match(s[key], /Pro\b/, `${code} ${key}`)
      assert.ok(namesPostpaid(s, key), `${code} ${key}: ${s['postpaid.title']}`)
    }
    // The server's switch for pay as you go may be off, and before sign-in nobody can know: only Pro is certain.
    for (const key of [...CLOUD_BASES, 'personal.subscription.mainland', 'guest.assistant', 'guest.calendar', 'intro.overview']) {
      assert.match(s[key], /Pro\b/, `${code} ${key}`)
      assert.ok(!namesPostpaid(s, key), `${code} ${key}`)
    }
  }
})

test('the international site sells no Pro: its sentence names nothing the reader cannot buy', () => {
  for (const { code, s } of locales) {
    for (const key of CLOUD_BASES.map((k) => `${k}.intl`)) {
      assert.ok(s[key], `${code} ${key}`)
      assert.doesNotMatch(s[key], /Pro\b/, `${code} ${key}`)
      assert.ok(!namesPostpaid(s, key), `${code} ${key}`)
    }
  }
})

const USED_UP = /用完|耗尽|用盡|耗盡|run out|used up|empty|aufgebraucht|εξαντλη|agot|épuis|समाप्त|ख़त्म|habis|esaurit|使い切|なくな|소진|모두 사용|\bis op\b|: saldo op|acabou|esgot|закончил|หมด|bitti|tükendi|đã hết|نفد/i
const NOT_ENOUGH = /不足|insufficient|not enough|reicht nicht|nicht ausreichend|επαρκεί|insuficiente|insuffisant|पर्याप्त|tidak mencukupi|insufficiente|부족|onvoldoende|недостаточно|ไม่เพียงพอ|yetersiz|không đủ|غير كافٍ/i
test('a balance too small for this request is not called used up', () => {
  for (const { code, s } of locales) {
    for (const key of ['assistants.chat.noBalance', 'assistants.chat.noBalance.intl', 'assistants.state.pausedBalance']) {
      assert.doesNotMatch(s[key], USED_UP, `${code} ${key}`)
      assert.match(s[key], NOT_ENOUGH, `${code} ${key}`)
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

test('the pay-as-you-go terms stay word for word what people accepted', () => {
  // Accepted under policyVersion 2026-11-04. New wording needs a new version on the server, not only a new digest here.
  const all = locales.map((l) => `${l.code}\n${l.s['postpaid.notice']}`).sort().join('\n')
  assert.equal(createHash('sha256').update(all).digest('hex'), 'd6f0ad580f1f01f4f982874106fc74773bc9bd877620d58386ad3033c460d9d0')
})

test('App Store test products describe the monthly amounts as money', () => {
  const kit = JSON.parse(read('ios/Workdeck.storekit'))
  const pro = kit.subscriptionGroups.flatMap((g: any) => g.subscriptions).find((p: any) => p.productID === 'pro.monthly.cny.149')
  assert.equal(pro.localizations.length, 2)
  for (const l of pro.localizations) {
    assert.doesNotMatch(l.description, /credit/i)
    // A bare ¥ could also be yen, so the currency is written out; "included allowance", not money in the account.
    const parts = l.locale === 'zh_CN' ? ['745 元', '200 元', '3GB', '额度'] : ['CNY745', '200/wk', '3GB', 'allowance']
    for (const part of parts) assert.ok(l.description.includes(part), `${l.locale} ${part}`)
    // Apple's two documents say 45 and 55; the stricter one is kept.
    assert.ok([...l.description].length <= 45, `${l.locale} ${[...l.description].length} characters`)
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
  // dev-board#2991：国际站 Pro 每 30 天 20 Credits、没有每周上限，两个数相同，「每周」那一行不显示
  wx.request = (o: any) => o.success({ statusCode: 200, data: { balanceCents: 0, currency: 'USD', plan: 'paid',
    subscription: { active: true, availableCents: 1500, monthlyLimitCents: 2000, monthlyUsedCents: 500, weeklyLimitCents: 2000, weeklyUsedCents: 500 } } })
  const p = { ...page, data: structuredClone(page.data), setData(v: any) { Object.assign(this.data, v) } }
  p.loadBalance()
  await new Promise((r) => setTimeout(r, 0))
  assert.deepEqual(p.data.subscriptionRows.slice(1).map((r: any) => r.value), ['$15.00', '$5.00 / $20.00'])
  // 少给一个数：没有周上限就不写「每周」（不能写出 $NaN），没有 30 天上限时周上限照样显示
  for (const [limits, rows] of [
    [{ monthlyLimitCents: 2000 }, ['$15.00', '$5.00 / $20.00']],
    [{ monthlyLimitCents: 0, weeklyLimitCents: 2700 }, ['$15.00', '$5.00 / $27.00', '$5.00 / $0.00']],
  ] as const) {
    wx.request = (o: any) => o.success({ statusCode: 200, data: { balanceCents: 0, currency: 'USD', plan: 'paid',
      subscription: { active: true, availableCents: 1500, monthlyUsedCents: 500, weeklyUsedCents: 500, ...limits } } })
    const q = { ...page, data: structuredClone(page.data), setData(v: any) { Object.assign(this.data, v) } }
    q.loadBalance()
    await new Promise((r) => setTimeout(r, 0))
    assert.deepEqual(q.data.subscriptionRows.slice(1).map((r: any) => r.value), rows)
  }
})

test('harmony: the weekly row is shown only below the 30-day limit', () => {
  assert.match(read('harmony/entry/src/main/ets/pages/Settings.ets'),
    /if \(this\.subscription\.weeklyLimitCents > 0 && !\(this\.subscription\.monthlyLimitCents > 0 && this\.subscription\.weeklyLimitCents >= this\.subscription\.monthlyLimitCents\)\) \{\s*this\.infoRow\(this\.t\('subscription\.weekly'\)/)
})
