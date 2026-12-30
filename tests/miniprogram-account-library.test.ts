// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#3091: after another account signs in, the pages show none of the first account's captures or project
// names, only how many are kept; signing back in brings them all back, ready to upload. Nothing is ever deleted.
import { test } from 'node:test'
import assert from 'node:assert/strict'

const ORIGIN = 'https://addin.aiworkdeck.com'
let storage: Record<string, any> = {}
let uploads: string[] = []
let removed: string[] = []
let modals: any[] = []
let answer = false
let me = 71
let online = true
/** What the server received, by account: it only ever answers for the account asking. */
let received: Record<number, Record<string, boolean>> = {}
let asked: string[][] = []
let holdStatus: Array<() => void> | null = null
;(globalThis as any).wx = {
  getStorageSync: (key: string) => structuredClone(storage[key]),
  setStorageSync: (key: string, value: any) => { storage[key] = structuredClone(value) },
  removeStorageSync: (key: string) => { delete storage[key] },
  getFileSystemManager: () => ({ saveFile: (o: any) => o.success({ savedFilePath: '/saved/' + o.tempFilePath }), removeSavedFile: (o: any) => { removed.push(o.filePath) }, unlink: (o: any) => { removed.push(o.filePath) } }),
  showModal: (o: any) => { modals.push(o); o.success?.({ confirm: answer, cancel: !answer }) },
  showToast() {}, reLaunch() {}, navigateTo() {}, onNetworkStatusChange() {}, offNetworkStatusChange() {},
  uploadFile: (o: any) => { if (!online) { o.fail({ errMsg: 'uploadFile:fail' }); return {} } uploads.push(o.formData.clientMediaId); o.success({ statusCode: 200, data: JSON.stringify({ code: 0 }) }); return {} },
  request: (o: any) => {
    if (!online) { o.fail({ errMsg: 'request:fail' }); return }
    if (o.url.endsWith('/auth/me')) { o.success({ statusCode: 200, data: { code: 0, data: user(me) } }); return }
    if (o.url.endsWith('/billing/cloud-state')) { o.success({ statusCode: 200, data: { cloudAccess: { epoch: 3 } } }); return }
    if (o.url.includes('/media/status')) {
      const ids = String(o.data.clientMediaIds).split(',')
      asked.push(ids)
      const mine = received[me] ?? {}
      const data = ids.filter(id => id in mine).map(id => ({ clientMediaId: id, delivered: mine[id], waitingSeconds: 5, expiresAt: null }))
      const reply = () => o.success({ statusCode: 200, data: { code: 0, data } })
      if (holdStatus) holdStatus.push(reply); else reply()
      return
    }
    o.success({ statusCode: 200, data: {} })
  },
}
const pages: any[] = []
;(globalThis as any).Page = (page: any) => { pages.push(page) }
;(globalThis as any).getApp = () => ({ globalData: { metrics: {} } })
const { enqueueCapture, captureOwner, listItems, hiddenCounts, unrecordedCaptures, viewUnrecorded, removeItems, assignCapture, pollStatus, processQueue, tallyFor, otherPendingCount } = await import('../miniprogram/utils/queue.ts')
const { setSession, invalidateCloudEpoch } = await import('../miniprogram/utils/api.ts')
const { projectId } = await import('../miniprogram/utils/phase.ts')
const { t } = await import('../miniprogram/utils/i18n.ts')
await import('../miniprogram/pages/queue/queue.ts')
await import('../miniprogram/pages/gallery/gallery.ts')
const [queuePage, galleryPage] = pages

const project = { deviceId: 'synthetic-desktop', key: '7', projectUid: 'synthetic-uid', name: '合成项目甲', deviceName: null }
const pid = projectId({ deviceId: project.deviceId, projectKey: project.key, projectUid: project.projectUid })
const settle = async () => { for (let i = 0; i < 12; i++) await new Promise(r => setTimeout(r, 2)) }
const scope = (id: number) => ORIGIN + ':' + id
function user(id: number) { return { id, username: 'user' + id, displayName: '合成律师' + id } }
const kept = (id: string, extra: Record<string, unknown> = {}) => ({ clientMediaId: id, fileName: id + '.jpg', mediaType: 'image', filePath: '/kept/' + id,
  saved: true, deviceId: project.deviceId, projectKey: project.key, projectUid: project.projectUid, projectName: project.name, capturedAt: '2026-12-01T10:00:00Z', createdAt: 1, state: 'arrived', ...extra })
async function reset(id: number | null, queue: any[]) {
  await settle()
  storage = { 'awd.queue': queue, ...(id ? { 'awd.session': 'session-' + id, 'awd.user': user(id) } : {}) }
  uploads = []; removed = []; modals = []; asked = []; received = {}; holdStatus = null; online = true; answer = false; me = id ?? 0
  invalidateCloudEpoch()
}
function signIn(id: number) { setSession('session-' + id + '-' + Math.random()); storage['awd.user'] = user(id); me = id }
const item = (id: string) => (storage['awd.queue'] as any[]).find(it => it.clientMediaId === id)
const shown = () => listItems().map(it => it.clientMediaId).sort()
const NONE = { otherAccount: 0, verifying: 0, signedOut: 0, unrecorded: 0 }
function open(definition: any) {
  const p = Object.create(definition); p.data = structuredClone(definition.data); p.selected = new Set(); p.setData = (d: any) => Object.assign(p.data, d)
  p.refresh(); return p
}
/** Everything a page would draw, as text: no name or id of someone else's capture may be in it. */
const drawn = (p: any) => JSON.stringify(p.data)

test('A → B → A: B sees only a number; A gets every capture back and the unsent one goes', async () => {
  const queue = [kept('done', { accountScope: scope(71) }), kept('waiting', { accountScope: scope(71), state: 'waiting', createdAt: 2 }),
    kept('failed', { accountScope: scope(71), state: 'failed', createdAt: 3 })]
  await reset(72, queue)
  assert.deepEqual(shown(), [])
  assert.deepEqual(hiddenCounts(), { ...NONE, otherAccount: 3 })
  assert.equal(otherPendingCount('elsewhere'), 0)
  assert.deepEqual(Object.values(tallyFor(pid)).filter(n => typeof n === 'number' && n > 0), [])
  const gallery = open(galleryPage)
  assert.deepEqual(gallery.data.hiddenTexts, [t('library.hiddenOther', { n: 3 })])
  assert.equal(gallery.data.unrecordedText, '')
  for (const p of [gallery, open(queuePage)]) for (const leak of ['合成项目甲', '/kept/', 'waiting.jpg', 'done.jpg'])
    assert.ok(!drawn(p).includes(leak), leak)
  removeItems(['done', 'waiting', 'failed'])
  assert.equal(assignCapture('failed', project), false)
  processQueue(); await settle()
  assert.deepEqual(uploads, [])
  assert.deepEqual(removed, [])
  assert.deepEqual(storage['awd.queue'], queue, 'nothing of A changed while B was signed in')

  signIn(71)
  assert.deepEqual(shown(), ['done', 'failed', 'waiting'])
  assert.deepEqual(hiddenCounts(), NONE)
  processQueue(); await settle()
  assert.deepEqual(uploads, ['waiting'])
  assert.equal(item('waiting').filePath, '/kept/waiting')
})

test('an open page drops selection and playback at once when another account signs in', async () => {
  await reset(71, [kept('a', { accountScope: scope(71) })])
  const gallery = open(galleryPage)
  gallery.selected.add('a'); gallery.setData({ selecting: true, viewingId: pid }); gallery.refresh()
  assert.ok(drawn(gallery).includes('合成项目甲'))
  signIn(72); gallery.refresh()
  assert.equal(gallery.selected.size, 0)
  assert.equal(gallery.data.selecting, false)
  assert.ok(!drawn(gallery).includes('合成项目甲'))
})

test('signed out: the captures of accounts are only counted; what was taken signed out stays visible', async () => {
  await reset(null, [kept('a', { accountScope: scope(71) }), kept('b', { captureSession: 'tag' })])
  const fresh = enqueueCapture('g.jpg', 'image', null)
  await settle()
  assert.deepEqual(shown(), [fresh.clientMediaId])
  assert.deepEqual(hiddenCounts(), { ...NONE, signedOut: 2 })
  assert.deepEqual(open(galleryPage).data.hiddenTexts, [t('library.hiddenSignedOut', { n: 2 })])
  // Filed by whoever signs in next: theirs from then on, not shown to the one after.
  signIn(71)
  assert.ok(assignCapture(fresh.clientMediaId, project)); await settle()
  assert.equal(item(fresh.clientMediaId).accountScope, scope(71))
  signIn(72)
  assert.deepEqual(shown(), [])
})

test('a recording started signed in and saved after signing out still belongs to who made it', async () => {
  await reset(71, [])
  const owner = captureOwner()
  setSession(null); delete storage['awd.user']
  const rec = enqueueCapture('r.m4a', 'audio', null, undefined, undefined, owner)
  await settle()
  assert.equal(item(rec.clientMediaId).accountScope, scope(71))
  assert.deepEqual(shown(), [])
})

test('offline, account known: own captures are there as before', async () => {
  await reset(71, [kept('a', { accountScope: scope(71) }), kept('b', { accountScope: scope(72) })])
  online = false
  processQueue(); await settle()
  assert.deepEqual(shown(), ['a'])
  assert.deepEqual(hiddenCounts(), { ...NONE, otherAccount: 1 })
})

test('one account only, upgraded, opened offline: the library says the old captures are here, never blank', async () => {
  const old = [kept('o1'), kept('o2', { state: 'waiting' }), kept('o3')]
  // Account already known on this phone.
  await reset(71, structuredClone(old)); online = false
  let gallery = open(galleryPage)
  assert.equal(gallery.data.unrecordedText, t('library.hiddenUnrecorded', { n: 3 }))
  assert.ok(!drawn(gallery).includes('合成项目甲'))
  // Session kept by an older version, account never looked up.
  await reset(71, structuredClone(old)); delete storage['awd.user']; online = false
  gallery = open(galleryPage)
  assert.deepEqual(gallery.data.hiddenTexts, [t('library.hiddenVerifying', { n: 3 })])
  assert.equal(open(queuePage).data.verifyingText, t('library.hiddenVerifying', { n: 3 }))
  assert.deepEqual(storage['awd.queue'], old)
})

test('old captures: shown after confirming, only those, only to that account; their owner stays unrecorded', async () => {
  await reset(71, [kept('o1'), kept('o2')]); online = false
  const gallery = open(galleryPage)
  gallery.onViewOld()
  assert.equal(modals[0].title, t('library.unrecordedConfirm.title', { n: 2 }))
  assert.equal(modals[0].content, t('library.unrecordedConfirm.text'))
  assert.ok(!JSON.stringify(modals[0]).includes('合成项目甲'))
  assert.deepEqual(shown(), [], 'cancelled')
  answer = true; gallery.onViewOld(); gallery.refresh()
  assert.deepEqual(shown(), ['o1', 'o2'])
  assert.equal(gallery.data.unrecordedText, '')
  assert.equal(item('o1').accountScope, undefined)
  storage['awd.queue'].push(kept('o3'))
  assert.deepEqual(shown(), ['o1', 'o2'], 'not a blanket permission')
  const stale = unrecordedCaptures()
  signIn(72)
  assert.deepEqual(shown(), [])
  viewUnrecorded(stale)
  assert.deepEqual(shown(), [], 'agreed under 71, does nothing for 72')
  signIn(71)
  assert.deepEqual(shown(), ['o1', 'o2'])
})

test('after viewing, the library goes to a project the old captures are in, not to a page without them', async () => {
  const other = { projectKey: '8', projectUid: 'synthetic-old', projectName: '合成旧项目' }
  await reset(71, [kept('own', { accountScope: scope(71) }), kept('o1', { ...other, createdAt: 2 })]); online = false
  storage['awd.selectedProject'] = undefined
  const gallery = open(galleryPage)
  gallery.setData({ viewingId: pid, audioOnly: true }); gallery.refresh()
  gallery.onViewOld()
  assert.equal(gallery.data.viewingId, pid, 'cancelled')
  assert.ok(!drawn(gallery).includes('合成旧项目'))
  answer = true; gallery.onViewOld()
  const cells = () => gallery.data.days.flatMap((d: any) => d.items).map((c: any) => c.clientMediaId)
  assert.deepEqual(cells(), ['o1'])
  assert.equal(gallery.data.viewingName, '合成旧项目')
  // Some are already on the page: stay.
  storage['awd.queue'].push(kept('o2', { ...other, createdAt: 3 }), kept('o3', { createdAt: 9 })); gallery.refresh()
  gallery.onViewOld()
  assert.equal(gallery.data.viewingName, '合成旧项目')
  assert.deepEqual(cells(), ['o2', 'o1'])
})

test('the server recognises old captures of the asking account only, 50 at a time, once per run', async () => {
  const many = Array.from({ length: 60 }, (_, i) => kept('s' + i, { state: i % 2 ? 'arrived' : 'uploaded' }))
  await reset(71, [...many, kept('unsent', { state: 'waiting' }), kept('theirs', { accountScope: scope(72), state: 'uploaded' })])
  received = { 71: { s0: true, s1: true, s59: false }, 72: { s2: true, theirs: true } }
  await pollStatus()
  assert.deepEqual(asked.map(a => a.length), [50, 10])
  assert.ok(!asked.flat().includes('theirs'), 'another account\'s capture is never asked about')
  assert.ok(!asked.flat().includes('unsent'))
  assert.deepEqual(shown(), ['s0', 's1', 's59'])
  assert.equal(item('s0').accountScope, scope(71))
  assert.equal(item('s0').state, 'arrived')
  assert.equal(item('s2').accountScope, undefined, 'received from 72: 71 learns nothing')
  assert.equal(hiddenCounts().unrecorded, 58)
  asked = []; await pollStatus()
  assert.deepEqual(asked.flat().filter(id => id !== 's59'), [], 'not asked again every five seconds')
})

test('an answer that arrives after the account changed is dropped', async () => {
  await reset(71, [kept('late1', { state: 'uploaded' }), kept('late2', { state: 'uploaded', accountScope: scope(71) })])
  received = { 71: { late1: true, late2: true } }; holdStatus = []
  const polling = pollStatus(); await settle()
  assert.equal(holdStatus.length, 1)
  signIn(72); holdStatus[0](); await polling
  assert.equal(item('late1').accountScope, undefined)
  assert.equal(item('late2').state, 'uploaded')
  assert.deepEqual(shown(), [])
})

test('a deleted account: its captures stay on the phone, counted, with the way to customer service', async () => {
  const queue = [kept('gone1', { accountScope: scope(70) }), kept('gone2', { accountScope: scope(70), state: 'failed' })]
  await reset(71, queue)
  await pollStatus(); processQueue(); await settle()
  assert.deepEqual(open(galleryPage).data.hiddenTexts, [t('library.hiddenOther', { n: 2 })])
  assert.match(t('library.hiddenOther', { n: 2 }), /@/, 'says where to ask')
  assert.deepEqual(storage['awd.queue'], queue)
  assert.deepEqual(removed, [])
  assert.deepEqual(asked, [])
})
