// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
/** Acceptance checks of the independent review of dev-board#2911: no text names a way to pay that the reader does not have. */
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import * as mini from '../miniprogram/utils/cloud-access.ts'
import * as harmony from '../harmony/entry/src/main/ets/model/ProjectFiles.ets'
import { AccountRegion } from '../harmony/entry/src/main/ets/model/AccountRegion.ets'

const read = (p: string): string => readFileSync(new URL('../' + p, import.meta.url), 'utf8')
const locales = readdirSync(new URL('../contract/strings/', import.meta.url)).filter((f) => f.endsWith('.json'))
  .map((f) => ({ code: f.slice(0, -5), s: JSON.parse(read(`contract/strings/${f}`)) as Record<string, string> }))
const IOS = 'ios/Sources/', ANDROID = 'android/app/src/main/kotlin/com/aiworkdeck/mobile/', HARMONY = 'harmony/entry/src/main/ets/'

// What the server answers for such an account: its switch is on, only the balance answer names the billing line.
const state = { subscriptionActive: false,
  cloudAccess: { canUse: false, canRead: false, canWrite: false, reason: 'policy_required' },
  billing: { accepted: false, acceptEnabled: true, egressPrice: { cashCentsPerGiB: 60, cashCurrency: 'CNY' as const, gibBytes: 1073741824 } } }
const BASES = ['backup.subscriptionRequired', 'personal.subscription'] as const

test('mini program: no activation entry in Settings for BQT, so its gate advertises neither activation nor Pro', () => {
  assert.match(read('miniprogram/pages/settings/settings.wxml'), /wx:if="\{\{!bqt\}\}"[^>]*bindtap="onPostpaid"/)
  for (const base of BASES) {
    assert.equal(mini.cloudNoticeKey(state, base, mini.postpaidEntry({ billingLine: 'bqt' })), `${base}.intl`)
    assert.equal(mini.cloudNoticeKey(state, base, mini.postpaidEntry(null)), base, 'account kind not known yet')
    for (const billingLine of ['standard', 'circle', undefined]) {
      assert.equal(mini.cloudNoticeKey(state, base, mini.postpaidEntry({ billingLine })), `${base}.postpaid`)
    }
  }
})

test('HarmonyOS: no activation entry in Settings for BQT, so its gate advertises neither activation nor Pro', () => {
  for (const base of BASES) {
    assert.equal(harmony.cloudNoticeKey(base, state as any, AccountRegion.cn, harmony.postpaidEntry('bqt')), `${base}.intl`)
    assert.equal(harmony.cloudNoticeKey(base, state as any, AccountRegion.cn, harmony.postpaidEntry(null)), base, 'account kind not known yet')
    assert.equal(harmony.cloudNoticeKey(base, state as any, AccountRegion.cn, harmony.postpaidEntry('standard')), `${base}.postpaid`)
  }
})

test('an account that already accepted, or is frozen, is still sent to its account status', () => {
  const accepted = { ...state, billing: { ...state.billing, accepted: true } }
  assert.equal(mini.cloudNoticeKey(accepted, 'personal.subscription', 'bqt'), 'postpaid.restricted')
  assert.equal(harmony.cloudNoticeKey('personal.subscription', accepted as any, AccountRegion.cn, 'bqt'), 'postpaid.restricted')
})

test('Settings and the sentence ask the same function in each app', () => {
  const files: Record<string, string[]> = {
    'the mini program': ['miniprogram/pages/settings/settings.ts', 'miniprogram/pages/personal/personal.ts', 'miniprogram/utils/backup-consent.ts'],
    HarmonyOS: [HARMONY + 'pages/Settings.ets', HARMONY + 'pages/Personal.ets', HARMONY + 'services/BackupConsentService.ets'],
    Android: [ANDROID + 'features/settings/SettingsScreen.kt', ANDROID + 'features/personal/PersonalWorkspaceScreen.kt', ANDROID + 'features/settings/BackupConsentScreen.kt'],
    iPhone: [IOS + 'Features/Settings/SettingsView.swift', IOS + 'Features/Personal/PersonalWorkspaceView.swift', IOS + 'Features/Settings/BackupConsentView.swift'],
  }
  for (const [app, paths] of Object.entries(files)) for (const path of paths) {
    assert.match(read(path), /postpaidEntry|billingEntry\(\)/, `${app}: ${path}`)
    assert.doesNotMatch(read(path), /billingLine\s*[!=]==?\s*['"]bqt/, `${app}: ${path} has its own copy of the condition`)
  }
  // What the pages read the account kind through answers with that same function.
  for (const path of ['miniprogram/utils/api.ts', HARMONY + 'services/Backend.ets', ANDROID + 'services/Backend.kt', IOS + 'Services/Backend.swift']) {
    const reader = read(path).split(/(?:billingEntry|async postpaidEntry)\(\)/)[1]?.slice(0, 500) ?? ''
    assert.match(reader, /postpaidEntry\(|then\(postpaidEntry/, path)
  }
})

const NOT_HERE = /computer|website|comput(er|adora?)|\bPC\b|Computer|ordinat(eur|or)|υπολογιστ|कंप्यूटर|komputer|パソコン|컴퓨터|компьютер|คอมพิวเตอร์|[Bb]ilgisayar|máy tính|电脑|電腦|الكمبيوتر|حاسوب/
test('iPhone and Android: a recognised account kind is forgotten with the account or region', () => {
  const app = read(IOS + 'App/AppModel.swift')
  const body = (name: string): string => app.split(`func ${name}(`)[1]?.split('\n    }\n')[0] ?? ''
  assert.match(body('closeWorkspaceFiles'), /accountGeneration = UUID\(\)[\s\S]*postpaidEntry = \.unknown/)
  for (const name of ['switchRegion', 'signOut']) assert.match(body(name), /closeWorkspaceFiles\(\)/, name)
  assert.match(read(IOS + 'App/WorkdeckApp.swift'), /PersonalWorkspaceView\(\)[^\n]*\.id\(model\.accountGeneration\)/)
  assert.match(read(ANDROID + 'MainActivity.kt'), /remember\(isSignedIn\) \{ if \(isSignedIn\) PersonalWorkspaceState\(\)/)
})

test('the no-balance sentence sends nobody to a computer to pay', () => {
  assert.match(read('ios/Sources/Services/AssistantsService.swift'), /case \.noBalance: return "assistants\.chat\.noBalance"/)
  assert.equal(locales.length, 20)
  for (const { code, s } of locales) {
    const whole = s['assistants.chat.noBalance'], half = s['assistants.chat.noBalance.intl']
    assert.doesNotMatch(whole, NOT_HERE, code)
    // iPhone shows no balance to accounts of the international site: there only the first half is true.
    assert.ok(half && whole.startsWith(half) && whole.length > half.length, code)
  }
})

test('iPhone: Settings names no other app to pay in', () => {
  const settings = read(IOS + 'Features/Settings/SettingsView.swift')
  assert.ok(!settings.includes('bqt.rechargeInBqt'))
  assert.ok(settings.includes('tr("bqt.accountManaged")'))
  for (const { code, s } of locales) {
    assert.ok(s['bqt.accountManaged'], code)
    assert.notEqual(s['bqt.accountManaged'], s['bqt.rechargeInBqt'], code)
    assert.doesNotMatch(s['bqt.accountManaged'], /\bapp\b|アプリ|앱|แอป|ứng dụng|ऐप|تطبيق|εφαρμογή|充值|儲值|续费|續費/i, code)
  }
})
