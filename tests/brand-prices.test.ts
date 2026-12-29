// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// What each app sells comes from pricing.json of the brand; what is absent there is neither sold nor shown nor asked for.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { cpSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { loadContract, brandOutputs } from '../contract/tools/lib.mjs'
import { ensureBrandKit } from '../scripts/fetch-brand-kit.mjs'

const ROOT = join(import.meta.dirname, '..')
const KIT = ensureBrandKit()
const ACME = join(KIT, 'fixtures', 'acme'), ONESITE = join(KIT, 'fixtures', 'onesite')
const load = (dir?: string) => loadContract(ROOT, { env: dir ? { AWD_BRAND_DIR: dir } : {} })
const KT = 'android/generated/kotlin/com/aiworkdeck/contract'

/** A copy of a brand with changed prices; null removes the file. */
function priced(t: { after(fn: () => void): void }, change: ((p: any) => void) | null, from = ACME, brand?: (b: any) => void): string {
  const dir = mkdtempSync(join(tmpdir(), 'awd-prices-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  cpSync(from, dir, { recursive: true })
  const edit = (name: string, fn: (json: any) => void) => {
    const json = JSON.parse(readFileSync(join(dir, name), 'utf8')); fn(json); writeFileSync(join(dir, name), JSON.stringify(json))
  }
  if (change) edit('pricing.json', change)
  else rmSync(join(dir, 'pricing.json'))
  if (brand) edit('brand.json', brand)
  return dir
}

const pairs = (text: string, re: RegExp) => Object.fromEntries([...text.matchAll(re)].map(([, id, cents]) => [id, Number(cents)]))
/** What the generated files let each app sell, read back from their text. */
function sold(dir?: string) {
  const files = brandOutputs(load(dir)), text = (path: string) => String(files.get(path) ?? '')
  const swift = text('ios/Generated/Products.swift'), kt = text(`${KT}/Products.kt`), ts = text('miniprogram/utils/contract/products.ts')
  const [, subscriptions = '', topUp = ''] = /appstoreSubscriptions[^=]*= \[([\s\S]*?)\n    \]\n[\s\S]*?appstore:[^=]*= \[([\s\S]*?)\n    \]/.exec(swift) ?? []
  const swiftRow = /productId: "([^"]+)", amountCents: (\d+)/g
  return {
    ios: { subscriptions: pairs(subscriptions, swiftRow), topUp: pairs(topUp, swiftRow) },
    miniprogram: pairs(ts, /"productId": "([^"]+)",\s+"amountCents": (\d+)/g),
    androidCn: (/wxpayApp: List<Long> = listOf\((.*)\)/.exec(kt)?.[1] ?? '').split(', ').filter(Boolean).map((n) => parseInt(n, 10)),
    androidIntl: pairs(kt, /productId = "([^"]+)", amountCents = (\d+)/g),
  }
}
/** The switches: what the app sells itself, and what the website of each site sells. */
function switches(dir?: string) {
  const files = brandOutputs(load(dir)), text = (path: string) => String(files.get(path) ?? '')
  const flag = (path: string, name: string) => new RegExp(`${name}\\b[^=\\n]*= (true|false)`).exec(text(path))?.[1] === 'true'
  const swift = 'ios/Generated/Brand.swift', kt = `${KT}/Brand.kt`, ts = 'miniprogram/utils/contract/brand.ts', ets = 'harmony/contract/src/main/ets/Brand.ets'
  const edition = (name: string) => /Sells\(plan = (true|false), topUp = (true|false)\)/.exec(text(kt).split(`val ${name}: Sells`)[1] ?? '')?.slice(1).map((v) => v === 'true')
  return {
    ios: [flag(swift, 'sellsPlan'), flag(swift, 'sellsTopUp')],
    androidCn: edition('cn'), androidIntl: edition('intl'),
    miniprogram: [flag(ts, 'PLAN'), flag(ts, 'RECHARGE')],
    harmony: [flag(ets, 'BRAND_PLAN'), flag(ets, 'BRAND_RECHARGE')],
    sites: Object.fromEntries([...text(swift).matchAll(/"(cn|intl)": Site\(.*plan: (true|false), topUp: (true|false)\)/g)].map(([, id, ...v]) => [id, v.map((x) => x === 'true')])),
  }
}

test('default brand: product ids and amounts are those of the released apps', () => {
  const { _source, ...released } = JSON.parse(readFileSync(join(ROOT, 'tests/fixtures/products-default.json'), 'utf8'))
  assert.deepEqual(sold(), released)
  assert.deepEqual(switches(), {
    ios: [true, true], androidCn: [true, true], androidIntl: [false, true], miniprogram: [true, true], harmony: [true, true],
    sites: { cn: [true, true], intl: [true, true] },
  })
})

test('default brand: a missing price file, shop or amount stops the build', (t) => {
  const ours = join(KIT, 'aiworkdeck')
  assert.throws(() => load(priced(t, null, ours)), /pricing\.json/)
  const gaps: [RegExp, (p: any) => void][] = [
    [/cn\.pro\.products\.appstore/, (p) => { delete p.cn.pro.products }],
    [/cn\.topUp\.amounts/, (p) => { delete p.cn.topUp }],
    [/cn\.topUp\.products\.appstore/, (p) => { delete p.cn.topUp.products.appstore }],
    [/cn\.topUp\.products\.wxvp/, (p) => { delete p.cn.topUp.products.wxvp }],
    [/intl\.pro/, (p) => { delete p.intl.pro }],
    [/intl\.topUp\.products\.googleplay/, (p) => { delete p.intl.topUp.products.googleplay }],
  ]
  for (const [name, change] of gaps) assert.throws(() => load(priced(t, change, ours)), name)
})

test('acme sells its own products, only in the shops it names', () => {
  assert.deepEqual(sold(ACME), {
    ios: { subscriptions: { 'plus.monthly.cny.88': 8800 }, topUp: { 'topup.cny.20': 2000, 'topup.cny.70': 7000 } },
    miniprogram: {}, androidCn: [1050, 7000], androidIntl: {},
  })
  assert.deepEqual(switches(ACME), {
    ios: [true, true], androidCn: [true, true], androidIntl: [false, false], miniprogram: [false, false], harmony: [false, false],
    sites: { cn: [true, true], intl: [true, true] },
  })
})

test('onesite, without pricing.json, sells nothing in any app', () => {
  assert.deepEqual(sold(ONESITE), { ios: { subscriptions: {}, topUp: {} }, miniprogram: {}, androidCn: [], androidIntl: {} })
  assert.deepEqual(switches(ONESITE), {
    ios: [false, false], androidCn: [false, false], androidIntl: [false, false], miniprogram: [false, false], harmony: [false, false],
    sites: { cn: [false, false] },
  })
})

test('every block and shop counts by itself', (t) => {
  const plan = switches(priced(t, (p) => { delete p.cn.topUp }))
  assert.deepEqual([plan.ios, plan.androidCn, plan.sites.cn], [[true, false], [true, false], [true, false]])
  const topUp = switches(priced(t, (p) => { delete p.cn.pro }))
  assert.deepEqual([topUp.ios, topUp.androidCn, topUp.sites.cn], [[false, true], [false, true], [false, true]])
  const noIds = switches(priced(t, (p) => { delete p.cn.pro.products; delete p.cn.topUp.products }))
  assert.deepEqual([noIds.ios, noIds.androidCn], [[false, false], [true, true]], 'WeChat Pay needs no product id')
  const wechat = priced(t, (p) => { p.cn.topUp.products.wxvp = { b_60: 6000, a_9: 900 }; delete p.cn.pro })
  assert.deepEqual([switches(wechat).miniprogram, switches(wechat).harmony], [[false, true], [false, true]])
  assert.deepEqual(Object.keys(sold(wechat).miniprogram), ['a_9', 'b_60'], 'in rising order')
  const play = switches(priced(t, (p) => { p.intl.topUp.products = { googleplay: { 'usd.7': 700 } } }))
  assert.deepEqual(play.androidIntl, [false, true])
  const off = switches(priced(t, () => {}, ACME, (b) => { b.features.mobileAssistantUpsell = false }))
  assert.deepEqual([off.ios, off.androidCn, off.androidIntl], [[false, false], [false, false], [false, false]])
  assert.deepEqual(off.sites, { cn: [false, false], intl: [false, false] }, 'texts and links follow the site: with the switch off they name no plan')
  const noMainland = switches(priced(t, () => {}, ACME, (b) => { b.sites.default = 'intl'; b.sites.cn.enabled = false }))
  assert.deepEqual([noMainland.ios, noMainland.androidCn, Object.keys(noMainland.sites)], [[false, false], [false, false], ['intl']])
  const unset = switches(priced(t, () => {}, ACME, (b) => { delete b.features.mobileAssistantUpsell }))
  assert.deepEqual(unset.ios, [true, true], 'the switch is on when absent, as the schema says')
})

test('review 3: collecting paid purchases does not depend on what is sold today', () => {
  const read = (file: string) => readFileSync(join(ROOT, file), 'utf8')
  const start = /\.task \{\s*(IAP\.startObservingUpdates\(\)\s*await IAP\.replayUnfinished\(\))\s*\}/.exec(read('ios/Sources/App/WorkdeckApp.swift'))
  assert.ok(start, 'the iPhone app collects at every start, with no condition in front')
  const service = read('ios/Sources/Services/IAPService.swift').replace(/static func isSubscription\(productId[\s\S]*?\n    \}/, '')
  assert.doesNotMatch(service, /ContractProducts|ContractBrand|isSubscription/, 'only the offer page asks what is sold')
  for (const file of ['App.kt', 'AppModel.kt']) {
    const text = read(`android/app/src/main/kotlin/com/aiworkdeck/mobile/${file}`)
    assert.match(text, /recoversPlayPurchases\(/); assert.doesNotMatch(text, /showsPlayRecharge/)
  }
})

test('a product a shop would refuse stops the build and is named', (t) => {
  // Review 5: 40 characters pass, 41 do not, the same in every shop.
  const long = (n: number) => 'a'.repeat(n)
  for (const [site, shop] of [['cn', 'appstore'], ['cn', 'wxvp'], ['intl', 'googleplay']] as const) {
    const put = (id: string) => priced(t, (p) => { p[site].topUp.products = { [shop]: { [id]: 700 } } })
    assert.doesNotThrow(() => load(put(long(40))))
    for (const id of [long(41), 'Credits.7', 'credits-7', '.credits', '_credits']) assert.throws(() => load(put(id)), new RegExp(`${shop}: `), `${shop} ${id}`)
  }
  assert.throws(() => load(priced(t, (p) => { p.cn.pro.products.appstore = long(41) })), /cn\.pro\.products\.appstore/)
  // Review 6: an empty shop is a mistake, not a shop that sells nothing.
  assert.throws(() => load(priced(t, (p) => { p.intl.topUp.products = { googleplay: {} } })), /intl\.topUp\.products\.googleplay.*empty/)
  const bad: [RegExp, (p: any) => void][] = [
    [/wxvp.*credits\.x/, (p) => { p.cn.topUp.products.wxvp = { 'credits.x': 1000 } }],
    [/wxvp.*big.*10000/, (p) => { p.cn.topUp.products.wxvp = { big: 10001 } }],
    [/googleplay.*Usd/, (p) => { p.intl.topUp.products = { googleplay: { 'Usd.7': 700 } } }],
    [/cn\.pro\.monthly.*88\.5/, (p) => { p.cn.pro.monthly = 88.5 }],
    [/cn\.topUp\.amounts.*20\.5/, (p) => { p.cn.topUp.amounts = [20.5] }],
    [/appstore: topup\.cny\.20.*"2000"/, (p) => { p.cn.topUp.products.appstore['topup.cny.20'] = '2000' }],
  ]
  for (const [message, change] of bad) assert.throws(() => load(priced(t, change)), message)
})

test('the plan is called as the brand calls it', () => {
  assert.equal(load().brand.tokens.de.plan, 'Pro')
  const { tokens } = load(ACME).brand
  assert.deepEqual([tokens['zh-Hans'].plan, tokens['zh-Hant'].plan, tokens.en.plan, tokens.ja.plan], ['顶点专业包', '顶点专业包', 'Acme Plus', 'Acme Plus'])
  const strings = load().strings
  // subscription.wxpay.title is the full name of our own plan; another brand shows its plan name there.
  for (const [key, texts] of Object.entries(strings) as [string, Record<string, string>][]) {
    if (key !== 'subscription.wxpay.title') for (const [code, text] of Object.entries(texts)) assert.doesNotMatch(text, /\bPro\b/, `${key} ${code}`)
  }
})

test('a text that asks for a plan or a top-up has a variant for a brand that sells none', () => {
  const strings = load().strings as Record<string, Record<string, string>>
  // Shown only where the plan or the top-up is sold.
  const own = /^(subscription|recharge|postpaid|balance|bqt)\.|^personal\.subscription\.mainland$/
  const plan = /\[\[plan|订阅|訂閱|subscri|サブスクリプション|契約|구독|สมัครสมาชิก|สมัครใช้|แพ็กเกจ|langganan|gói đăng ký|đăng ký đám mây|abonn|abbon|подписк|συνδρομ|abone|assinatura|suscrip|सदस्यता|اشتراك/i
  const topUp = /充值|儲值|查看余额|查看餘額|top up|see your balance|チャージし|충전한|เติมเงิน|tambah nilai|isi ulang|nạp thêm|recharge[zr]|laden sie es|recarga|recarregue|ricarica|пополните|ανανεώστε το|bakiye yükle|waardeer|रिचार्ज|اشحن/i
  for (const [suffix, word] of [['.noPlan', plan], ['.noTopUp', topUp]] as const) {
    let variants = 0
    for (const [key, texts] of Object.entries(strings)) {
      if (own.test(key) || /\.no(Plan|TopUp)$/.test(key)) continue
      if (!word.test(texts.en!) && !word.test(texts['zh-Hans']!)) continue
      variants++
      assert.ok(strings[key + suffix], `${key} has no ${suffix}`)
      for (const code of Object.keys(texts)) {
        assert.ok(strings[key + suffix]![code], `${key}${suffix} ${code}`)
        assert.notEqual(strings[key + suffix]![code], texts[code], `${key}${suffix} ${code}`)
        assert.doesNotMatch(strings[key + suffix]![code]!, word, `${key}${suffix} ${code}`)
      }
    }
    assert.ok(variants > 0, suffix)
  }
})

test('no text names our edition, forum, chat room, quiz or member levels', () => {
  for (const [key, texts] of Object.entries(load().strings) as [string, Record<string, string>][]) {
    for (const [code, text] of Object.entries(texts)) assert.doesNotMatch(text, /community|社区|社區|chat ?room|聊天室|法人格|quiz|会员|會員/i, `${key} ${code}`)
  }
})

test('prices are written in no tracked file', () => {
  assert.equal(existsSync(join(ROOT, 'contract/products.json')), false)
})
