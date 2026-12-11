// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// WeChat review rejected 1.12.2 (2026-11-16) for forced login. Signed out, every page in app.json must open
// without sending to login/start, without a network call and without a popup; account calls are refused
// before they leave the phone; guest tabs switch and explain; legal pages are reachable as copyable links.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let storage: Record<string, unknown> = {}
const log: string[] = []
let clipboard = ''
let stack = 1
;(globalThis as any).wx = new Proxy({
  getStorageSync: (k: string) => storage[k],
  setStorageSync: (k: string, v: unknown) => { storage[k] = v },
  removeStorageSync: (k: string) => { delete storage[k] },
  getSystemInfoSync: () => ({ language: 'zh_CN', windowWidth: 375, windowHeight: 667 }),
  getAppBaseInfo: () => ({ language: 'zh_CN' }),
  getAccountInfoSync: () => ({ miniProgram: { version: '' } }),
  request: (o: { url: string; success?: (r: unknown) => void }) => { log.push('request ' + o.url) },
  uploadFile: (o: { url: string }) => { log.push('uploadFile ' + o.url); return { onProgressUpdate() {}, abort() {} } },
  downloadFile: (o: { url: string }) => { log.push('downloadFile ' + o.url); return { onHeadersReceived() {}, onProgressUpdate() {}, abort() {} } },
  reLaunch: (o: { url: string }) => { log.push('reLaunch ' + o.url) },
  redirectTo: (o: { url: string }) => { log.push('redirectTo ' + o.url) },
  navigateTo: (o: { url: string }) => { log.push('navigateTo ' + o.url) },
  navigateBack: () => { log.push('navigateBack') },
  showModal: (o: { title?: string; content?: string }) => { log.push('showModal ' + (o.title || o.content || '')); return Promise.resolve({ confirm: false }) },
  showToast: (o: { title: string }) => { log.push('toast ' + o.title) },
  setClipboardData: (o: { data: string; success?: () => void }) => { clipboard = o.data; o.success?.() },
  login: () => { log.push('wx.login') },
  authorize: (o: { scope: string }) => { log.push('authorize ' + o.scope) },
  getRecorderManager: () => new Proxy({}, { get: () => () => {} }),
  getFileSystemManager: () => new Proxy({}, { get: () => () => ({}) }),
}, { get: (t: any, k: string) => (k in t ? t[k] : () => ({})) })
;(globalThis as any).getApp = () => ({ globalData: { metrics: { navTotalHeight: 64, statusBarHeight: 20, navContentHeight: 44, bottomInset: 0 }, glassMode: 'solid' } })
;(globalThis as any).getCurrentPages = () => new Array(stack)
const defs: Record<string, any> = {}
let current = ''
;(globalThis as any).Page = (v: any) => { defs[current] = v }
;(globalThis as any).Component = (v: any) => { defs[current] = v }

const { setLocale } = await import('../miniprogram/utils/i18n.ts')
const api = await import('../miniprogram/utils/api.ts')
const pages: string[] = JSON.parse(readFileSync(new URL('../miniprogram/app.json', import.meta.url), 'utf8')).pages
for (const p of pages) { current = p; await import(`../miniprogram/${p}.ts`) }
current = 'guest-card'; await import('../miniprogram/components/guest-card/guest-card.ts')

function reset(locale: 'zh-Hans' | 'en' = 'zh-Hans') { storage = {}; log.length = 0; clipboard = ''; stack = 1; setLocale(locale) }
async function open(path: string) {
  const def = defs[path]
  const page = { ...def, data: structuredClone(def.data ?? {}), setData(v: any, cb?: () => void) { Object.assign(this.data, v); cb?.() } }
  await page.onLoad?.({})
  await page.onShow?.()
  await new Promise(r => setTimeout(r, 20))
  return page
}
const network = () => log.filter(l => /^(request|uploadFile|downloadFile) /.test(l))

test('signed out: every page in app.json opens with no login redirect, no request and no popup', async () => {
  const rows: string[] = []
  for (const path of pages) {
    reset()
    const page = await open(path)
    page.onHide?.(); page.onUnload?.()
    const bad = log.filter(l => /^(request|uploadFile|downloadFile|showModal|wx\.login|authorize) /.test(l) || /^(reLaunch|redirectTo|navigateTo) \/pages\/(login|start)\//.test(l))
    if (bad.length) rows.push(path + ': ' + bad.join(' | '))
  }
  assert.deepEqual(rows, [])
  assert.ok(pages.length >= 14)
})

test('signed out: account calls are refused before they leave the phone; login calls still go out', async () => {
  reset()
  for (const call of [() => api.myProjects(), () => api.billingBalance(), () => api.backupConsent(), () => api.cloudBillingState(),
    () => api.fileRequest('/api/mobile/transfer/list', {}), () => api.downloadProjectContent('/api/mobile/transfer/1/content', 1),
    () => api.uploadMedia({ filePath: 'a', deviceId: 'd', projectKey: 'k', clientMediaId: 'c', fileName: 'f', mediaType: 'image', capturedAt: 'x' })]) {
    await assert.rejects(async () => call(), (e: any) => e.code === 4010)
  }
  assert.deepEqual(log, [])
  void api.sendLoginCode('13800000000')
  await new Promise(r => setTimeout(r, 0))
  assert.deepEqual(log, ['request https://addin.aiworkdeck.com/api/auth/sms-login/send-code'])
})

test('guest main page: the four tabs switch and explain the feature; only the sign-in button opens login', async () => {
  reset()
  const page = await open('pages/personal/personal')
  for (const tab of ['calendar', 'projects', 'capture', 'assistant']) {
    page.onTab({ currentTarget: { dataset: { tab } } })
    assert.equal(page.data.tab, tab)
    assert.ok(page.data.guestTexts[tab]?.length > 10, tab)
  }
  page.onSettings()
  assert.deepEqual(log, ['navigateTo /pages/settings/settings'])
  assert.deepEqual(network(), [])
})

test('guest card: sign-in keeps a way back; legal rows copy the mainland or international link', async () => {
  reset()
  const card = { ...defs['guest-card'], ...defs['guest-card'].methods, data: structuredClone(defs['guest-card'].data), setData(v: any) { Object.assign(this.data, v) } }
  card.lifetimes.attached.call(card)
  assert.deepEqual(card.data.links.map((l: any) => l.label), ['用户协议', '隐私政策'])
  card.onLegal({ currentTarget: { dataset: { url: card.data.links[1].url } } })
  assert.equal(clipboard, 'https://www.aiworkdeck.com/zh/legal/mobile-privacy?site=cn')
  card.onLogin()
  assert.deepEqual(log, ['toast 链接已复制', 'navigateTo /pages/login/login'])
  reset('en'); card.refresh()
  assert.deepEqual(card.data.links.map((l: any) => l.url), ['https://workdeck.ai/mobile-account/en/terms?site=intl', 'https://workdeck.ai/mobile-account/en/privacy?site=intl'])
})

test('settings signed out: language, version and legal links only; sign-in opens login', async () => {
  reset()
  const page = await open('pages/settings/settings')
  assert.equal(page.data.guest, true)
  assert.equal(page.data.links.length, 2)
  assert.ok(page.data.versionText && page.data.languageValue)
  page.onSignIn()
  assert.deepEqual(log, ['navigateTo /pages/login/login'])
  const wxml = readFileSync(new URL('../miniprogram/pages/settings/settings.wxml', import.meta.url), 'utf8')
  const accountOnly = wxml.slice(wxml.indexOf('<block wx:else>'), wxml.indexOf('</block>'))
  for (const handler of ['onRecharge', 'onPostpaid', 'onBackup', 'onOrganizeChange']) assert.ok(accountOnly.includes(handler), handler + ' must be hidden signed out')
  assert.match(wxml, /wx:if="\{\{!guest\}\}" class="footer"/)
})

test('login page: legal links follow the region switch', async () => {
  reset()
  const page = await open('pages/login/login')
  assert.equal(page.data.links[0].url, 'https://www.aiworkdeck.com/zh/legal/terms?site=cn')
  page.onToggleRegion()
  assert.equal(page.data.links[0].url, 'https://workdeck.ai/mobile-account/en/terms?site=intl')
  page.onLegal({ currentTarget: { dataset: { url: page.data.links[1].url } } })
  assert.equal(clipboard, 'https://workdeck.ai/mobile-account/en/privacy?site=intl')
})

test('sign-out clears the saved assistant conversation and selected project', () => {
  reset()
  api.setSession('s1')
  storage['awd.personalConversation'] = { scope: 'x', conversationId: 'c1', pending: { message: 'draft' } }
  api.logout()
  assert.equal(storage['awd.personalConversation'], undefined)
  assert.equal(api.getSession(), null)
  // A server-side 4010 (session expired) clears it the same way.
  api.setSession('s2')
  storage['awd.personalConversation'] = { scope: 'y', conversationId: 'c2' }
  assert.throws(() => api.readEnvelope(200, { code: 4010 }), (e: any) => e.code === 4010)
  assert.equal(storage['awd.personalConversation'], undefined)
  assert.equal(api.getSession(), null)
})
