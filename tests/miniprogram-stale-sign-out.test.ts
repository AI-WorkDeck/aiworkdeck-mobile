// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#3091 follow-up: "please sign in again" for a request the previous account sent must not sign out whoever
// is signed in now. The capture stays with its owner and goes up when they are back.
import { test } from 'node:test'
import assert from 'node:assert/strict'

const ORIGIN = 'https://addin.aiworkdeck.com'
let storage: Record<string, any> = {}
let reLaunches: string[] = []
/** Uploads on the wire, oldest first. */
let wire: any[] = []
let me = 71
let held: any = null
let holdCatalog = false
;(globalThis as any).wx = {
  getStorageSync: (key: string) => structuredClone(storage[key]),
  setStorageSync: (key: string, value: any) => { storage[key] = structuredClone(value) },
  removeStorageSync: (key: string) => { delete storage[key] },
  getFileSystemManager: () => ({ saveFile: (o: any) => o.success({ savedFilePath: '/saved/' + o.tempFilePath }), removeSavedFile() { assert.fail('a kept file was removed') }, unlink() { assert.fail('a kept file was removed') } }),
  showModal() {}, showToast() {}, navigateTo() {}, onNetworkStatusChange() {}, offNetworkStatusChange() {},
  reLaunch: (o: any) => { reLaunches.push(o.url) },
  uploadFile: (o: any) => { wire.push(o); return { onProgressUpdate() {} } },
  request: (o: any) => {
    if (holdCatalog && o.url.endsWith('/mobile/catalog')) { held = o; return }
    if (o.url.endsWith('/auth/me')) { o.success({ statusCode: 200, data: { code: 0, data: { id: me, username: 'u' + me, displayName: '合成律师' + me } } }); return }
    if (o.url.endsWith('/billing/cloud-state')) { o.success({ statusCode: 200, data: { cloudAccess: { epoch: 3 } } }); return }
    o.success({ statusCode: 200, data: {} })
  },
}
const { enqueueCapture, listItems, processQueue, pauseCloudUploads } = await import('../miniprogram/utils/queue.ts')
const api = await import('../miniprogram/utils/api.ts')

const project = { deviceId: 'synthetic-desktop', key: '7', projectUid: 'synthetic-uid', name: '合成项目甲', deviceName: null }
const settle = async () => { for (let i = 0; i < 12; i++) await new Promise(r => setTimeout(r, 2)) }
const SIGNED_OUT = { statusCode: 200, data: JSON.stringify({ code: 4010, message: 'unauthorized' }) }
const OK = { statusCode: 200, data: JSON.stringify({ code: 0 }) }
function signIn(id: number) { api.logout(); me = id; api.setSession('session-' + id + '-' + Math.random()); storage['awd.user'] = { id, username: 'u' + id, displayName: '合成律师' + id } }
const item = (id: string) => (storage['awd.queue'] as any[]).find(it => it.clientMediaId === id)
/** The queue is one at a time across the whole file: whatever is still on the wire is answered before the next test. */
async function reset() {
  while (wire.length) { wire.shift().success(OK); await settle() }
  storage = {}; reLaunches = []; held = null; holdCatalog = false
}

test('A\'s upload is refused after B signed in: B stays, B\'s queue goes on, A gets the capture back', async () => {
  await reset(); signIn(71)
  const a = enqueueCapture('a.jpg', 'image', project).clientMediaId; await settle()
  assert.equal(wire.length, 1)
  signIn(72)
  const session = api.getSession()
  const b = enqueueCapture('b.jpg', 'image', project).clientMediaId; await settle()
  wire.shift().success(SIGNED_OUT); await settle()

  assert.equal(api.getSession(), session, 'B is still signed in')
  assert.deepEqual(reLaunches, [])
  assert.deepEqual(listItems().map(it => it.clientMediaId), [b])
  assert.equal(item(a).state, 'waiting')
  assert.equal(item(a).accountScope, ORIGIN + ':71')
  assert.equal(item(a).errorMessage, undefined)
  assert.equal(wire.length, 1, 'B\'s own capture went next')
  assert.equal(wire[0].formData.clientMediaId, b)
  wire.shift().success(OK); await settle()

  signIn(71); processQueue(); await settle()
  assert.equal(wire[0]?.formData.clientMediaId, a, 'A is back and the capture goes up again')
  wire.shift().success(OK); await settle()
  assert.equal(item(a).state, 'uploaded')
})

test('the account\'s own refusal still signs it out, and its capture waits for the next sign-in', async () => {
  await reset(); signIn(71)
  const a = enqueueCapture('own.jpg', 'image', project).clientMediaId; await settle()
  wire.shift().success(SIGNED_OUT); await settle()
  assert.equal(api.getSession(), null)
  assert.deepEqual(reLaunches, ['/pages/login/login'])
  assert.equal(item(a).state, 'waiting')
  assert.equal(wire.length, 0)
  signIn(71); processQueue(); await settle()
  assert.equal(wire[0]?.formData.clientMediaId, a)
})

test('a capture paused for the plan while it was on the wire stays paused', async () => {
  await reset(); signIn(71)
  const a = enqueueCapture('paused.jpg', 'image', project).clientMediaId; await settle()
  pauseCloudUploads()
  signIn(72)
  wire.shift().success(SIGNED_OUT); await settle()
  assert.equal(item(a).state, 'failed')
  assert.equal(item(a).cloudResumeRequired, true)
})

test('any other late answer for A leaves B signed in too', async () => {
  await reset(); signIn(71)
  holdCatalog = true
  const late = api.myProjects().then(() => null, (e: any) => e); await settle()
  assert.ok(held)
  signIn(72)
  const session = api.getSession()
  held.success({ statusCode: 200, data: { code: 4010 } })
  assert.equal((await late).code, 4010)
  assert.equal(api.getSession(), session)
  assert.deepEqual(reLaunches, [])
})
