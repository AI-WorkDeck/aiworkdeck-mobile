// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// WeChat review rejected 1.12.2 (2026-11-16): login must be cancellable and must not be forced on entry.
// Signed out, the main page opens in a guest state (no redirect, no authenticated calls, no previous account's data);
// login is reached by tapping a feature and can always be left with 暂不登录.
import { test } from 'node:test'
import assert from 'node:assert/strict'

let storage: Record<string, unknown> = {}
const nav: string[] = []
const requests: string[] = []
const toasts: string[] = []
let stack = 1
;(globalThis as any).wx = new Proxy({
  getStorageSync: (k: string) => storage[k],
  setStorageSync: (k: string, v: unknown) => { storage[k] = v },
  removeStorageSync: (k: string) => { delete storage[k] },
  getSystemInfoSync: () => ({ language: 'zh_CN' }),
  getAppBaseInfo: () => ({ language: 'zh_CN' }),
  request: (o: { url: string }) => { requests.push(o.url) },
  showToast: (o: { title: string }) => { toasts.push(o.title) },
  reLaunch: (o: { url: string }) => { nav.push('reLaunch ' + o.url) },
  redirectTo: (o: { url: string }) => { nav.push('redirectTo ' + o.url) },
  navigateTo: (o: { url: string }) => { nav.push('navigateTo ' + o.url) },
  navigateBack: () => { nav.push('navigateBack') },
}, { get: (t: any, k: string) => (k in t ? t[k] : () => ({})) })
;(globalThis as any).getApp = () => ({ globalData: { metrics: {} } })
;(globalThis as any).getCurrentPages = () => new Array(stack)
const defs: Record<string, any> = {}
let current = ''
;(globalThis as any).Page = (v: any) => { defs[current] = v }
for (const p of ['personal', 'login', 'start']) { current = p; await import(`../miniprogram/pages/${p}/${p}.ts`) }

function open(name: string) {
  const page = { ...defs[name], data: structuredClone(defs[name].data), setData(v: any, cb?: () => void) { Object.assign(this.data, v); cb?.() } }
  page.onLoad?.({})
  page.onShow?.()
  return page
}
function reset() { storage = {}; nav.length = 0; requests.length = 0; toasts.length = 0; stack = 1 }

test('signed out: the main page opens as a guest, with no redirect and no network calls', () => {
  reset()
  const page = open('personal')
  assert.deepEqual(nav, [])
  assert.equal(page.data.guest, true)
  assert.ok(page.data.loginText && page.data.guestText)
  assert.deepEqual(requests, [])
  assert.deepEqual(toasts, [])
})

test('signed out after a session: nothing from the previous account is shown', () => {
  reset()
  storage['awd.personalConversation'] = { scope: 'x', conversationId: 'c1', pending: { message: 'draft from the last user' } }
  const page = open('personal')
  page.setData({ messages: [{ role: 'user', content: 'old' }], draft: 'old', events: [{ id: 1 }] })
  page.onShow()
  assert.equal(page.data.guest, true)
  assert.deepEqual(page.data.messages, [])
  assert.equal(page.data.draft, '')
  assert.deepEqual(page.data.events, [])
  assert.deepEqual(requests, [])
})

test('guest taps a feature: login opens with navigateTo, so back works', () => {
  reset()
  const page = open('personal')
  page.onGuestLogin()
  assert.deepEqual(nav, ['navigateTo /pages/login/login'])
})

test('login page: 暂不登录 goes back when there is a page behind it', () => {
  reset(); stack = 2
  const page = open('login')
  assert.equal(page.data.notNowText, '暂不登录')
  page.onNotNow()
  assert.deepEqual(nav, ['navigateBack'])
})

test('login page opened on its own (after logout): 暂不登录 opens the guest main page', () => {
  reset(); stack = 1
  open('login').onNotNow()
  assert.deepEqual(nav, ['reLaunch /pages/personal/personal'])
})

test('start page: login keeps a way back, and 暂不登录 opens the guest main page', () => {
  reset()
  const page = open('start')
  page.onEnterApp()
  page.onNotNow()
  assert.deepEqual(nav, ['navigateTo /pages/login/login', 'reLaunch /pages/personal/personal'])
})
