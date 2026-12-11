// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// No 业务域名 is configured for the mini program, so a web-view can never load the website (unverified on a device
// whether binderror fires or WeChat shows its own page). 注册 / 首次使用 / 忘记密码 therefore show the address with a copy button, never a web-view.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let clipboard = ''
const toasts: string[] = []
;(globalThis as any).wx = new Proxy({
  getStorageSync: () => undefined, setStorageSync() {}, removeStorageSync() {},
  getSystemInfoSync: () => ({ language: 'zh_CN' }), getAppBaseInfo: () => ({ language: 'zh_CN' }),
  setClipboardData: (o: { data: string; success?: () => void }) => { clipboard = o.data; o.success?.() },
  showToast: (o: { title: string }) => { toasts.push(o.title) },
}, { get: (t: any, k: string) => (k in t ? t[k] : () => ({})) })
let def: any
;(globalThis as any).Page = (v: any) => { def = v }
await import('../miniprogram/pages/account/account.ts')

test('account page: no web-view; the site address is shown and copied', () => {
  const wxml = readFileSync(new URL('../miniprogram/pages/account/account.wxml', import.meta.url), 'utf8')
  assert.doesNotMatch(wxml, /web-view/)
  const page = { ...def, data: structuredClone(def.data), setData(v: any) { Object.assign(this.data, v) } }
  page.onLoad({ flow: 'register', ref: 'u-synthetic1' })
  assert.equal(page.data.url, 'https://aiworkdeck.com/zh/account?flow=register&ref=u-synthetic1')
  assert.match(wxml, /\{\{url\}\}/)
  page.onCopyUrl()
  assert.equal(clipboard, page.data.url)
  assert.deepEqual(toasts, ['链接已复制'])
})
