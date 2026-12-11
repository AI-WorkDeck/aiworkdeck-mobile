// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#2256: a phone number or email (masked or not) is never shown as the user's name.
// Same rule as the desktop personalName() (aiworkdeck #2206); cases in contract/fixtures/personal-name.json.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const fixture = JSON.parse(readFileSync(new URL('../contract/fixtures/personal-name.json', import.meta.url), 'utf8'))

let storage: Record<string, unknown> = {}
;(globalThis as any).wx = {
  getStorageSync: (k: string) => storage[k],
  setStorageSync: (k: string, v: unknown) => { storage[k] = v },
  removeStorageSync: (k: string) => { delete storage[k] },
  getSystemInfoSync: () => ({ language: 'en' }),
  getAppBaseInfo: () => ({ language: 'en' }),
  request() {},
}
;(globalThis as any).getApp = () => ({ globalData: { metrics: {} } })
let definition: any
;(globalThis as any).Page = (value: any) => { definition = value }
await import('../miniprogram/pages/settings/settings.ts')

function header(user: { displayName: string; username: string } | null, phone: string | null) {
  storage = {}
  if (user) storage['awd.user'] = { id: 1, ...user }
  if (phone) storage['awd.phone'] = phone
  const page = { ...definition, data: structuredClone(definition.data), setData(v: any) { Object.assign(this.data, v) } }
  try { page.onLoad() } catch { /* later onLoad steps need more of wx; the header is set first */ }
  return { name: page.data.accountName, sub: page.data.phoneText }
}

test('fixture: every case resolves to the expected personal name', async () => {
  const { personalName } = await import('../miniprogram/utils/identity.ts')
  for (const c of fixture.cases) assert.equal(personalName(c.input), c.expected, `${c.why}: ${JSON.stringify(c.input)}`)
  for (const p of fixture.placeholders) assert.equal(personalName(p), '', `placeholder: ${p}`)
})

test('settings header: phone-registered account without a name shows the fallback, phone stays on the second line', () => {
  const h = header({ displayName: '', username: '13800001234' }, '13800001234')
  assert.notEqual(h.name, '138****1234')
  assert.doesNotMatch(h.name, /\d{3}\*{4}\d{4}|\d{11}/)
  assert.equal(h.sub, '138****1234')
})

test('settings header: server echoes the masked phone as displayName -> not a name', () => {
  const h = header({ displayName: '138****1234', username: '138****1234' }, null)
  assert.doesNotMatch(h.name, /\*{4}|\d{4}/)
})

test('settings header: email as displayName or username -> not a name', () => {
  const h = header({ displayName: 'l*****@example.com', username: 'lawyer@example.com' }, null)
  assert.doesNotMatch(h.name, /@/)
})

test('settings header: a real name wins and the masked phone is the second line', () => {
  const h = header({ displayName: 'Lin Wei', username: '13800001234' }, '13800001234')
  assert.equal(h.name, 'Lin Wei')
  assert.equal(h.sub, '138****1234')
})

test('settings header: the desktop sign-in placeholder in any language is not a name', () => {
  for (const p of ['Local user', '本机用户', 'مستخدم محلي']) {
    const h = header({ displayName: p, username: p }, null)
    assert.notEqual(h.name, p)
  }
})
