// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#2949: each capture is sent only under the account it was taken with. A capture kept from an older
// version (no account recorded) waits for the user to confirm the account and project; it never holds up the rest.
import { test } from 'node:test'
import assert from 'node:assert/strict'

const ORIGIN = 'https://addin.aiworkdeck.com'
let storage: Record<string, any> = {}
let uploads: Array<{ id: string; epoch?: string }> = []
let me = 71
let modals: any[] = []
let toasts: string[] = []
let answer = false
// 临时项目 storage check: no persistent storage unless a test says otherwise.
let usageAsks = 0
const NO_STORAGE = { usedBytes: 0, quotaBytes: 200, persistentUsedBytes: 0, persistentQuotaBytes: 0 }
const HAS_STORAGE = { usedBytes: 0, quotaBytes: 200, persistentUsedBytes: 0, persistentQuotaBytes: 3221225472 }
let onUsage = (o: any) => o.success({ statusCode: 200, data: NO_STORAGE })
// Account check (round three, R2-1): /auth/me can be unreachable; the network can come back.
let meReachable = true
let meAsks = 0
const networkListeners: Array<(res: { isConnected: boolean; networkType: string }) => void> = []
;(globalThis as any).wx = {
  getStorageSync: (key: string) => structuredClone(storage[key]),
  setStorageSync: (key: string, value: any) => { storage[key] = structuredClone(value) },
  removeStorageSync: (key: string) => { delete storage[key] },
  getFileSystemManager: () => ({ saveFile: (o: any) => o.success({ savedFilePath: '/saved/' + o.tempFilePath }), removeSavedFile() {}, unlink() {} }),
  showModal: (o: any) => { modals.push(o); o.success?.({ confirm: answer, cancel: !answer }) },
  showToast: (o: any) => { toasts.push(o.title) }, reLaunch() {}, navigateTo() {},
  uploadFile: (o: any) => { uploads.push({ id: o.formData.clientMediaId, epoch: o.header['X-Cloud-Epoch'] }); o.success({ statusCode: 200, data: JSON.stringify({ code: 0 }) }); return {} },
  onNetworkStatusChange: (cb: any) => { networkListeners.push(cb) },
  offNetworkStatusChange: (cb: any) => { const i = networkListeners.indexOf(cb); if (i >= 0) networkListeners.splice(i, 1) },
  request: (o: any) => o.url.endsWith('/auth/me') ? (meAsks++, meReachable ? o.success({ statusCode: 200, data: { code: 0, data: { id: me, username: 'user' + me, displayName: '合成律师' + me } } }) : o.fail({ errMsg: 'request:fail' }))
    : o.url.endsWith('/billing/cloud-state') ? o.success({ statusCode: 200, data: { cloudAccess: { epoch: 3 } } })
    : o.url.endsWith('/media/usage') ? (usageAsks++, onUsage(o))
    : o.success({ statusCode: 200, data: {} }),
}
let definition: any
;(globalThis as any).Page = (page: any) => { definition = page }
;(globalThis as any).getApp = () => ({ globalData: { metrics: {} } })
const { enqueueCapture, unrecordedCaptures, viewUnrecorded, processQueue, retryPlan, retryWith, holdOf } = await import('../miniprogram/utils/queue.ts')
const { setSession, invalidateCloudEpoch } = await import('../miniprogram/utils/api.ts')
const { t } = await import('../miniprogram/utils/i18n.ts')
await import('../miniprogram/pages/queue/queue.ts')
const queuePage = definition
const project = { deviceId: 'synthetic-desktop', key: '7', projectUid: 'synthetic-uid', name: '合成项目', deviceName: null }
const settle = async () => { for (let i = 0; i < 10; i++) await new Promise(r => setTimeout(r, 2)) }
const scope = (id: number) => ORIGIN + ':' + id
const user = (id: number) => ({ id, username: 'user' + id, displayName: '合成律师' + id })
const kept = (id: string, extra: Record<string, unknown> = {}) => ({ clientMediaId: id, fileName: id + '.jpg', mediaType: 'image', filePath: '/kept/' + id,
  saved: true, deviceId: project.deviceId, projectKey: project.key, projectUid: project.projectUid, projectName: project.name, capturedAt: '2026-12-01T10:00:00Z', createdAt: 1, ...extra })
async function reset(id = 71, extra: Record<string, any> = {}) {
  await settle()
  storage = { 'awd.session': 'session-' + id, 'awd.user': user(id), ...extra }; uploads = []; modals = []; toasts = []; me = id; answer = false
  invalidateCloudEpoch()
}
function page() {
  storage['awd.project'] = project
  const p = Object.create(queuePage); p.data = structuredClone(queuePage.data); p.setData = (d: any) => Object.assign(p.data, d); return p
}
/** What is kept on the phone, whoever is signed in; pages only get listItems (dev-board#3091). */
const item = (id: string) => (storage['awd.queue'] as any[]).find(it => it.clientMediaId === id)!

test('a capture kept from before the first epoch record is not paused, and a new capture is sent past it', async () => {
  // The reported case: no epoch recorded yet, an older capture still queued. It used to pause everything.
  await reset(71, { 'awd.queue': [kept('old', { state: 'failed', cloudResumeRequired: true, errorMessage: t('postpaid.uploadPaused') })] })
  const fresh = enqueueCapture('new.jpg', 'image', project)
  await settle()
  assert.deepEqual(uploads, [{ id: fresh.clientMediaId, epoch: '3' }])
  assert.equal(item(fresh.clientMediaId).state, 'uploaded')
  assert.equal(item(fresh.clientMediaId).accountScope, scope(71))
  assert.equal(storage['awd.cloudEpoch.v1.' + ORIGIN + ':71'], '3')
  assert.equal(item('old').filePath, '/kept/old')
  assert.equal(holdOf(item('old'), scope(71)), 'confirmAccount')
})

test('a capture without a recorded account goes only after the user confirms account and project', async () => {
  await reset(71, { 'awd.queue': [kept('old', { state: 'failed', cloudResumeRequired: true, errorMessage: t('postpaid.uploadPaused') })] })
  const p = page()
  p.refresh()
  assert.deepEqual(p.data.sections, [], 'not shown until the user chose to view it (dev-board#3091)')
  viewUnrecorded(unrecordedCaptures())
  p.refresh()
  const row = p.data.sections[0].items[0]
  assert.equal(row.errorText, t('queue.confirmAccount'))
  assert.equal(row.canRetry, true)
  await p.onRetry({ currentTarget: { dataset: { id: 'old' } } })
  await settle()
  assert.equal(modals.length, 1)
  assert.equal(modals[0].title, t('queue.confirmOne.title'))
  assert.equal(modals[0].content, t('queue.confirmOne.text', { account: '合成律师71', project: '合成项目' }))
  assert.deepEqual(uploads, [], 'cancel sends nothing and deletes nothing')
  assert.equal(item('old').filePath, '/kept/old')
  assert.equal(item('old').accountScope, undefined)
  answer = true
  await p.onRetry({ currentTarget: { dataset: { id: 'old' } } })
  await settle()
  assert.deepEqual(uploads, [{ id: 'old', epoch: '3' }])
  assert.equal(item('old').state, 'uploaded')
  assert.equal(item('old').cloudResumeRequired, false)
  assert.equal(item('old').accountScope, scope(71))
})

test('a capture of another account stays on the phone with the reason, and goes after switching back', async () => {
  await reset(72, { 'awd.queue': [kept('mine', { state: 'waiting', accountScope: scope(71) }),
    kept('mineFailed', { state: 'failed', accountScope: scope(71), createdAt: 0 })] })
  processQueue(); await settle()
  assert.deepEqual(uploads, [])
  const p = page(); p.refresh()
  assert.deepEqual(p.data.sections, [], 'nothing of the other account is on the page (dev-board#3091)')
  assert.equal(p.data.verifyingText, '')
  const plan = (await retryPlan(['mine', 'mineFailed']))!
  assert.equal(plan.skippedOtherAccount, 1)
  assert.deepEqual(plan.ready, [])
  setSession('session-71-again'); storage['awd.user'] = user(71); me = 71
  processQueue(); await settle()
  assert.deepEqual(uploads, [{ id: 'mine', epoch: '3' }])
})

test('signing in again does not pause the queue; a single retry clears a pause on that capture only', async () => {
  await reset(71, { 'awd.queue': [
    kept('a', { state: 'failed', cloudResumeRequired: true, accountScope: scope(71), createdAt: 1 }),
    kept('b', { state: 'failed', cloudResumeRequired: true, accountScope: scope(71), createdAt: 2 })] })
  setSession('session-71-new')
  assert.equal(item('a').cloudResumeRequired, true, 'nothing un-paused by signing in')
  const fresh = enqueueCapture('c.jpg', 'image', project)
  await settle()
  assert.deepEqual(uploads.map(u => u.id), [fresh.clientMediaId])
  retryWith((await retryPlan(['a']))!, false)
  await settle()
  assert.deepEqual(uploads.map(u => u.id), [fresh.clientMediaId, 'a'])
  assert.equal(item('b').cloudResumeRequired, true)
  assert.equal(item('b').state, 'failed')
})

test('a capture taken before the account was known is claimed by that same sign-in only', async () => {
  await reset(71, { 'awd.queue': [kept('earlier', { state: 'waiting', captureSession: 'tag-of-an-earlier-sign-in' })] })
  delete storage['awd.user']
  const fresh = enqueueCapture('d.jpg', 'image', project)
  assert.equal(item(fresh.clientMediaId).accountScope, undefined)
  assert.ok(item(fresh.clientMediaId).captureSession)
  await settle()
  assert.deepEqual(uploads.map(u => u.id), [fresh.clientMediaId])
  assert.equal(item(fresh.clientMediaId).accountScope, scope(71))
  assert.equal(holdOf(item('earlier'), scope(71)), 'confirmAccount')
})

test('a plan shown under one account is refused once another signs in; the server must name the same account', async () => {
  await reset(71, { 'awd.queue': [kept('x', { state: 'failed', accountScope: scope(71) })] })
  const plan = (await retryPlan(['x']))!
  setSession('session-72'); storage['awd.user'] = user(72); me = 72
  assert.throws(() => retryWith(plan, false), { message: t('queue.retryAccountChanged') })
  assert.equal(item('x').state, 'failed')
  // Stored account says 71 but the server answers 72: the capture is not sent to 72.
  storage['awd.user'] = user(71)
  retryWith((await retryPlan(['x']))!, false)
  await settle()
  assert.deepEqual(uploads, [])
  assert.equal(item('x').state, 'failed')
  assert.equal(item('x').errorMessage, t('queue.retryAccountChanged'))
})

// Round two (dev-board#2949 review F3): the 临时项目 storage check is the verified account's, for its own captures.
const SCRATCH = { deviceId: 'cloud', projectKey: '41', projectUid: undefined, projectName: '临时项目', projectScratch: true }

test('without cloud storage, 临时项目 cleanup moves only the verified account\'s own captures', async () => {
  await reset(71, { 'awd.queue': [kept('mine', { state: 'failed', accountScope: scope(71), ...SCRATCH }),
    kept('theirs', { state: 'failed', accountScope: scope(72), ...SCRATCH, createdAt: 2 })] })
  usageAsks = 0; onUsage = (o: any) => o.success({ statusCode: 200, data: NO_STORAGE })
  processQueue(); await settle()
  assert.equal(usageAsks, 1)
  assert.equal(item('mine').deviceId, '')
  assert.equal(item('theirs').deviceId, 'cloud')
  assert.equal(item('theirs').projectScratch, true)
  assert.equal(item('theirs').state, 'failed')
  assert.deepEqual(uploads, [])
})

test('no own 临时项目 capture, no storage check; a sign-in during the check drops its answer', async () => {
  await reset(71, { 'awd.queue': [kept('theirs', { state: 'waiting', accountScope: scope(72), ...SCRATCH })] })
  usageAsks = 0; onUsage = (o: any) => o.success({ statusCode: 200, data: NO_STORAGE })
  processQueue(); await settle()
  assert.equal(usageAsks, 0)
  assert.equal(item('theirs').deviceId, 'cloud')

  await reset(71, { 'awd.queue': [kept('mine', { state: 'waiting', accountScope: scope(71), ...SCRATCH })] })
  usageAsks = 0
  let reply: () => void = () => {}
  onUsage = (o: any) => { reply = () => o.success({ statusCode: 200, data: NO_STORAGE }) }
  processQueue(); await settle()
  assert.equal(usageAsks, 1)
  setSession('session-72'); storage['awd.user'] = user(72); me = 72
  reply(); await settle()
  assert.equal(item('mine').deviceId, 'cloud', 'the answer was asked for 71, 72 is signed in now')
  assert.equal(item('mine').projectScratch, true)
  assert.deepEqual(uploads, [])
})

test('one account\'s 临时项目 storage answer is not reused for another account', async () => {
  await reset(71, { 'awd.queue': [kept('a', { state: 'waiting', accountScope: scope(71), ...SCRATCH })] })
  usageAsks = 0; onUsage = (o: any) => o.success({ statusCode: 200, data: HAS_STORAGE })
  processQueue(); await settle()
  assert.deepEqual(uploads.map(u => u.id), ['a'])
  assert.equal(usageAsks, 1)
  storage['awd.queue'] = [kept('b', { state: 'waiting', accountScope: scope(72), ...SCRATCH })]
  setSession('session-72'); storage['awd.user'] = user(72); me = 72
  onUsage = (o: any) => o.success({ statusCode: 200, data: NO_STORAGE })
  processQueue(); await settle()
  assert.equal(usageAsks, 2, '72 is asked about its own storage')
  assert.deepEqual(uploads.map(u => u.id), ['a'])
  assert.equal(item('b').deviceId, '')
})

// Round three (dev-board#2949 review R2-1): the account check failing must not leave a capture silently stuck.
const flush = async () => { for (let i = 0; i < 10; i++) await new Promise(r => setImmediate(r)) }
// Each timer test starts its mocked clock an hour after the last one, past any check cooldown an earlier test left (R3-2).
let mockedNow = Date.now()
const mockClock = (t2: any) => { mockedNow = Math.max(mockedNow, Date.now()) + 3_600_000; t2.mock.timers.enable({ apis: ['setTimeout', 'Date'], now: mockedNow }) }
const networkBack = () => { for (const cb of networkListeners) cb({ isConnected: true, networkType: 'wifi' }) }
const rowOf = (p: any, id: string) => p.data.sections.flatMap((s: any) => s.items).find((r: any) => r.clientMediaId === id)

test('account check fails: the capture says why and offers Retry; it goes when the network is back, page still open', async () => {
  await reset(71, { 'awd.queue': [kept('scoped', { state: 'waiting', accountScope: scope(71) })] })
  delete storage['awd.user']; meReachable = false
  const p = page(); p.onShow()
  try {
  processQueue(); await settle()
  assert.deepEqual(uploads, [])
  assert.equal(p.data.verifyingText, t('library.hiddenVerifying', { n: 1 }))
  assert.equal(rowOf(p, 'scoped'), undefined, 'whose it is is not known yet, so it is only counted (dev-board#3091)')
  await p.onRetryAccount(); await settle()
  assert.deepEqual(toasts, [t('queue.accountUnverified')])
  assert.deepEqual(uploads, [], 'still unreachable: nothing sent')
  meReachable = true
  networkBack(); await settle()
  assert.deepEqual(uploads, [{ id: 'scoped', epoch: '3' }])
  assert.equal(item('scoped').state, 'uploaded')
  assert.equal(p.data.verifyingText, '')
  assert.equal(rowOf(p, 'scoped').errorText, '', 'the page dropped the note without being reopened')
  } finally { p.onUnload() }
})

test('account check fails: Retry rechecks the account and starts the queue', async () => {
  await reset(71, { 'awd.queue': [kept('scoped', { state: 'waiting', accountScope: scope(71) })] })
  delete storage['awd.user']; meReachable = false
  const p = page(); p.onShow()
  try {
  processQueue(); await settle()
  assert.deepEqual(uploads, [])
  assert.equal(p.data.verifyingText, t('library.hiddenVerifying', { n: 1 }), 'the page says why and offers Retry')
  meReachable = true
  await p.onRetryAccount(); await settle()
  assert.deepEqual(uploads, [{ id: 'scoped', epoch: '3' }])
  assert.equal(rowOf(p, 'scoped').errorText, '')
  } finally { p.onUnload() }
})

test('account check fails: it is asked again on a timer, a bounded number of times', async (t2) => {
  await reset(71, { 'awd.queue': [kept('scoped', { state: 'waiting', accountScope: scope(71) })] })
  delete storage['awd.user']; meReachable = false
  mockClock(t2)
  meAsks = 0
  processQueue(); await flush()
  assert.equal(meAsks, 1)
  for (let i = 0; i < 10; i++) { t2.mock.timers.tick(60_000); await flush() }
  assert.ok(meAsks > 1, 'asked again without the user doing anything')
  assert.ok(meAsks <= 6, 'and not forever: ' + meAsks)
  meReachable = true
  networkBack(); await flush()
  assert.deepEqual(uploads, [{ id: 'scoped', epoch: '3' }], 'the network coming back still works after the timer gave up')
})

// Round four (dev-board#2949 review R3-1): the recheck lives only as long as the queue page and pending work.
test('account check fails: once the queue page unloads, neither the timer nor the network rechecks the account', async (t2) => {
  await reset(71, { 'awd.queue': [kept('scoped', { state: 'waiting', accountScope: scope(71) })] })
  delete storage['awd.user']; meReachable = false
  mockClock(t2)
  const p = page(); p.onShow()
  try {
    meAsks = 0
    processQueue(); await flush()
    assert.equal(meAsks, 1)
    assert.equal(networkListeners.length, 1, 'listening for the network while the check fails')
  } finally { p.onUnload() }
  assert.equal(networkListeners.length, 0, 'the listener was removed with the same handler')
  for (let i = 0; i < 10; i++) { t2.mock.timers.tick(60_000); await flush() }
  meReachable = true
  networkBack(); await flush()
  assert.equal(meAsks, 1, 'nothing asked after unload')
  assert.deepEqual(uploads, [])
  assert.equal(item('scoped').state, 'waiting', 'the capture stays queued for the next start')
})

test('account check fails: once nothing is pending, the timer and the network listener stop', async (t2) => {
  await reset(71, { 'awd.queue': [kept('scoped', { state: 'waiting', accountScope: scope(71) })] })
  delete storage['awd.user']; meReachable = false
  mockClock(t2)
  meAsks = 0
  processQueue(); await flush()
  assert.equal(meAsks, 1)
  storage['awd.queue'] = []
  for (let i = 0; i < 10; i++) { t2.mock.timers.tick(60_000); await flush() }
  assert.equal(meAsks, 1, 'an empty queue does not ask again')
  assert.equal(networkListeners.length, 0)
  networkBack(); await flush()
  assert.equal(meAsks, 1)
})
