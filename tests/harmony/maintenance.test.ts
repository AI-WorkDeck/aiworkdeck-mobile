// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
/** The maintenance notice and the limit on uploads answered 502 (dev-board#3198), on the app's own services with fake system APIs. */
import { test, mock, beforeEach, afterEach } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import ts from 'typescript'

const HARMONY = resolve(dirname(fileURLToPath(import.meta.url)), '../../harmony')
const ETS = HARMONY + '/entry/src/main/ets/'
const compiled = new Map<string, string>()

type Answer = { status: number; body?: unknown; header?: Record<string, string> } | 'offline'
type Call = { url: string; method: string; header: Record<string, string>; body?: string; mediaId?: string }
let disk = new Map<string, string>()
let bindings: Record<string, string> = {}
let session: string | null = 'fake'
let calls: Call[] = []
let answer: (url: string) => Answer = () => ({ status: 200, body: { code: 0 } })
/** false: the system reports the upload's status but not its body. */
let uploadBody = true

const kit: Record<string, any> = {
  '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {}, error() {} } },
  '@kit.ArkTS': { JSON, util: { generateRandomUUID: () => 'request' } },
  '@kit.AbilityKit': {},
  '@kit.CoreFileKit': { hash: {}, fileIo: {
    OpenMode: { READ_WRITE: 1, CREATE: 2, TRUNC: 4 },
    accessSync: (p: string) => disk.has(p), mkdirSync() {}, closeSync() {},
    listFileSync: (dir: string) => [...disk.keys()].filter(p => p.startsWith(dir + '/')).map(p => p.slice(dir.length + 1)),
    openSync: (p: string) => ({ fd: p }), writeSync: (fd: string, text: string) => { disk.set(fd, text) },
    readTextSync: (p: string) => disk.get(p), unlinkSync: (p: string) => { disk.delete(p) },
    renameSync: (a: string, b: string) => { disk.set(b, disk.get(a)!); disk.delete(a) },
  } },
  '@kit.NetworkKit': { http: {
    RequestMethod: { GET: 'GET', POST: 'POST', PUT: 'PUT', DELETE: 'DELETE' }, HttpDataType: { STRING: 0 },
    createHttp: () => ({ destroy() {}, request: async (url: string, o: any) => {
      calls.push({ url, method: o.method, header: o.header ?? {}, body: o.extraData })
      const a = answer(url)
      if (a === 'offline') throw new Error('no network')
      return { responseCode: a.status, result: JSON.stringify(a.body ?? {}), header: a.header ?? {} }
    } }),
  } },
  '@kit.BasicServicesKit': { request: { agent: {
    Action: { UPLOAD: 1 }, Mode: { BACKGROUND: 0 },
    search: async () => [], remove: async () => {}, show: async () => ({ reason: 'upload failed', faults: 0 }),
    create: async (_: unknown, config: any) => {
      const on: Record<string, Function> = {}
      return { tid: 't', on: (name: string, fn: Function) => { on[name] = fn }, start: async () => {
        calls.push({ url: config.url, method: config.method, header: config.headers, mediaId: config.data.find((d: any) => d.name === 'clientMediaId').value })
        const a = answer(config.url)
        if (a === 'offline') { on.failed(); return }
        on.response({ statusCode: a.status })
        on.completed({ sizes: [1], processed: 1, extras: uploadBody ? { body: JSON.stringify(a.body ?? {}) } : undefined })
      } }
    },
  } } },
}

/** What the phone noted about organizing, by capture. */
const organizations: Record<string, any> = {}

/** Loads the services anew: what a reopened app starts with. Only `disk`, `bindings` and `session` outlive it. */
function openApp(organize = false): any {
  const loaded = new Map<string, any>()
  const load = (path: string): any => {
    const hit = loaded.get(path)
    if (hit !== undefined) return hit.exports
    if (!compiled.has(path)) compiled.set(path, ts.transpileModule(readFileSync(path, 'utf8'),
      { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 } }).outputText)
    const module = { exports: {} as any }
    loaded.set(path, module)
    new Function('require', 'module', 'exports', compiled.get(path)!)((name: string) => {
      if (name === './Prefs') return { Prefs: { organizationScope: (_: string, sid: string) => 'print:' + sid } }
      if (name === 'contract') return load(HARMONY + '/contract/Index.ets')
      return kit[name] ?? load(resolve(dirname(path), name) + '.ets')
    }, module, module.exports)
    return module.exports
  }
  const at = (name: string) => load(ETS + name + '.ets')
  const m = at('services/Maintenance'), epoch = at('services/CloudEpoch'), region = at('model/AccountRegion')
  const base: string = region.baseUrlOf('cn')
  const signedIn = { current: async () => session, clear: async () => { session = null }, save: async () => {} }
  const backend = new (at('services/Backend').Backend)(() => 'cn', signedIn)
  const prefs = { deviceId: async () => 'phone', verifiedAccount: async () => base + ':user:71', organizeCaptures: () => organize, saveOrganization: async (_: string, id: string, result: any) => { organizations[id] = result },
    cloudEpochBinding: async (key: string) => bindings[key] ?? '', setCloudEpochBinding: async (key: string, value: string) => { bindings[key] = value } }
  const store = new (at('services/EvidenceStore').EvidenceStore)('/evidence', { deviceModel: '', osVersion: '', appVersion: '' })
  epoch.configureCloudEpoch(prefs, store)
  const uploader = new (at('services/Uploader').Uploader)({ cacheDir: '/cache' }, () => 'cn', signedIn, prefs, async (sid: string) => (await backend.cloudConsent(sid)).state)
  // The same reads as ServiceLocator.uploadAccount and maintenanceLine.
  const account = async () => session === null ? null : { scope: base + ':user:71', session: 'print:' + session }
  const queue = new (at('services/UploadQueue').UploadQueue)(store, uploader, backend, account, () => m.maintenanceText(base))
  return { m, base, backend, store, queue, ...at('model/Envelope'), ...at('services/ApiTypes'), hold: at('model/UploadAccount'), organizing: at('model/Organizing'), L10n: at('design/L10n').L10n, tr: at('design/L10n').tr }
}

const down = (until: unknown = null, retry = '60'): Answer => ({ status: 503, header: { 'Retry-After': retry }, body: { code: 503, maintenance: { until }, message: 'x' } })
const healthy = (url: string): Answer => url.endsWith('/auth/me') ? { status: 200, body: { code: 0, data: { id: 71 } } }
  : url.endsWith('/ai-consent') ? { status: 200, body: { code: 0, data: { state: 'ok', answer: 'AGREED' } } }
  : url.endsWith('/cloud-state') ? { status: 404 } : { status: 200, body: { code: 0 } }
const onUpload = (a: Answer) => (url: string): Answer => url.endsWith('/api/mobile/media') ? a : healthy(url)
const uploads = () => calls.filter(c => c.url.endsWith('/api/mobile/media'))
const probes = () => calls.filter(c => c.url.endsWith('/api/health/ready'))
const flush = async () => { for (let i = 0; i < 300; i++) await Promise.resolve() }
const at = (local: string) => new Date(local).toISOString()
const HOUR = 60 * 60 * 1000

function capture(id: string, app: any): void {
  disk.set(`/evidence/manifest/${id}.json`, JSON.stringify({ kind: 'photo', state: 'waiting', progress: 0, accountScope: app.base + ':user:71',
    project: { deviceId: 'mac', key: '7', name: 'P' }, manifest: { clientMediaId: id, sha256: '', capturedAt: '2027-01-01T00:00:00Z', fromCamera: true } }))
}
const rowOf = (id: string) => JSON.parse(disk.get(`/evidence/manifest/${id}.json`)!)
/** One turn of the app's heartbeat, once the wait after a failure is over. */
async function beatLater(app: any): Promise<void> { mock.timers.tick(HOUR); app.queue.autoKick(); await flush() }

beforeEach(() => {
  disk = new Map([['/evidence', ''], ['/evidence/media', ''], ['/evidence/manifest', '']]); bindings = {}; session = 'fake'
  calls = []; answer = healthy; uploadBody = true
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: new Date('2027-01-03T00:10:00').getTime() })
})
afterEach(() => mock.timers.reset())

test('only a 503 with a maintenance object counts', () => {
  const { m } = openApp()
  const body = { code: 503, maintenance: { until: null } }
  assert.deepEqual(m.maintenanceOf(503, body), { until: null })
  assert.deepEqual(m.maintenanceOf(503, JSON.stringify(body)), { until: null })
  for (const status of [200, 401, 500, 502, 504]) assert.equal(m.maintenanceOf(status, body), null, String(status))
  for (const other of [null, '', 'x', '[]', {}, { maintenance: null }, { maintenance: true }, { maintenance: [] }, { message: 'maintenance' }]) assert.equal(m.maintenanceOf(503, other), null)
})

test('sentence: today, another day, passed, missing, unreadable; it changes by itself once the time has passed', () => {
  const { m, L10n, base } = openApp()
  L10n.locale = 'zh-Hans'
  assert.equal(m.maintenanceLine(at('2027-01-03T01:40:00')), '正在维护，预计 01:40 恢复')
  assert.equal(m.maintenanceLine(at('2027-01-04T01:40:00')), '正在维护，预计 1月4日 01:40 恢复')
  for (const until of [at('2027-01-03T00:09:00'), null, '', 'soon', '2027-01-03']) assert.equal(m.maintenanceLine(until), '正在维护，稍后恢复')
  L10n.locale = 'en'
  assert.equal(m.maintenanceLine(at('2027-01-03T01:40:00')), 'Under maintenance. Expected back at 01:40.')
  assert.equal(m.maintenanceLine(at('2027-01-04T01:40:00')), 'Under maintenance. Expected back Jan 4, 01:40.')
  assert.equal(m.maintenanceLine(null), 'Under maintenance. Please try again later.')
  const told: string[] = []
  m.subscribeMaintenance((_: string, text: string) => told.push(text))
  answer = () => 'offline'
  m.observeAnswer(base, 503, { maintenance: { until: at('2027-01-03T01:40:00') } })
  mock.timers.tick(90 * 60 * 1000)
  assert.deepEqual(told, ['Under maintenance. Expected back at 01:40.', 'Under maintenance. Please try again later.'])
})

test('maintenance keeps the sign-in; an ordinary 503, 401 and 4010 stay as they were', async () => {
  const app = openApp()
  answer = () => down()
  await assert.rejects(app.backend.myProjects(), (e: any) => e instanceof app.m.MaintenanceError && e.message === app.tr('maintenance.later'))
  assert.equal(session, 'fake')
  answer = () => ({ status: 503, body: { code: 503, message: 'busy' } })
  await assert.rejects(app.backend.myProjects(), (e: any) => e instanceof app.ApiError && !(e instanceof app.m.MaintenanceError) && e.code === 503)
  assert.equal(app.m.maintenanceText(app.base), '')
  answer = () => ({ status: 401 })
  await assert.rejects(app.backend.myProjects(), (e: any) => e.code === 401 && !(e instanceof app.m.MaintenanceError))
  answer = () => ({ status: 200, body: { code: 4010 } })
  await assert.rejects(app.backend.myProjects(), app.Unauthorized)
  assert.equal(session, null)
})

test('one probe only, without credentials; 502, 504 and no network do not end maintenance, any other answer does', async () => {
  const app = openApp()
  answer = () => down()
  await Promise.allSettled([app.backend.myProjects(), app.backend.mediaUsage(), app.backend.backupConsent()])
  mock.timers.tick(47 * 1000); assert.equal(probes().length, 0, 'not before 60 seconds less 20%')
  mock.timers.tick(25 * 1000); assert.equal(probes().length, 1)
  app.m.probeMaintenance(app.base); app.m.probeMaintenance(app.base)
  assert.equal(probes().length, 1, 'never a second one while one is on its way')
  await flush()
  assert.deepEqual(probes()[0].header, {})
  for (const a of [{ status: 502 }, { status: 504 }, 'offline', down()] as Answer[]) {
    answer = () => a
    const before = probes().length
    mock.timers.tick(72 * 1000); await flush()
    assert.equal(probes().length, before + 1)
    assert.equal(app.m.maintenanceText(app.base), app.tr('maintenance.later'), JSON.stringify(a))
  }
  answer = () => ({ status: 500 })
  app.m.probeMaintenance(app.base); await flush()
  assert.equal(app.m.maintenanceText(app.base), '')
  const ended = probes().length
  app.m.probeMaintenance(app.base); mock.timers.tick(HOUR); await flush()
  assert.equal(probes().length, ended, 'nothing is asked once it is over')
})

for (const withBody of [true, false]) test(`an upload met by maintenance (${withBody ? 'with' : 'without'} its body) waits, uncounted, and is sent after recovery`, async () => {
  const app = openApp()
  // What AppModel does with the news.
  app.m.subscribeMaintenance((_: string, text: string) => { if (text === '') app.queue.autoKick() })
  capture('a', app); capture('b', app)
  uploadBody = withBody
  answer = url => url.endsWith('/api/mobile/media') || url.endsWith('/api/health/ready') ? down() : healthy(url)
  app.queue.autoKick(); await flush()
  assert.deepEqual(['a', 'b'].map(id => [rowOf(id).state, rowOf(id).lastError, rowOf(id).gatewayFailures]), [['waiting', undefined, undefined], ['waiting', undefined, undefined]])
  assert.equal(app.queue.attempts.size, 0)
  assert.equal(uploads().length, 1, 'the rest of the queue waits')
  app.queue.autoKick(); await flush(); assert.equal(uploads().length, 1)
  answer = healthy; app.m.probeMaintenance(app.base); await flush()
  assert.deepEqual(['a', 'b'].map(id => rowOf(id).state), ['uploaded', 'uploaded'])
})

test('502: the server may have taken the request — not maintenance; asked, paid and deleted once', async () => {
  const app = openApp()
  answer = url => url.endsWith('/auth/me') || url.endsWith('/billing/cloud-state') ? healthy(url) : { status: 502, body: { code: 502 } }
  const writes = () => calls.filter(c => c.method !== 'GET')
  for (const [name, call] of [
    ['ask', () => app.backend.personalRequest('assistant/chat', 'POST', { requestId: 'r', message: 'x' }, 'fake')],
    ['pay', () => app.backend.cloudBillingState('fake', 'v1')],
    ['delete', () => app.backend.deleteAccount()],
  ] as Array<[string, () => Promise<unknown>]>) {
    const before = writes().length
    await assert.rejects(call(), (e: any) => e.code === 502 && !(e instanceof app.m.MaintenanceError), name)
    assert.equal(writes().length, before + 1, name)
  }
  assert.equal(app.m.maintenanceText(app.base), ''); assert.equal(session, 'fake')
  const sent = writes().length
  answer = healthy; app.m.probeMaintenance(app.base); await beatLater(app)
  assert.equal(writes().length, sent)
})

test('an upload answered 502 is sent again three times, then stops and says so; the count outlives the app', async () => {
  let app = openApp()
  capture('once', app)
  answer = onUpload({ status: 502, body: { code: 502 } })
  app.queue.autoKick(); await flush()
  assert.deepEqual([rowOf('once').state, rowOf('once').gatewayFailures, uploads().length], ['failed', 1, 1])
  assert.equal(app.m.maintenanceText(app.base), '')
  await beatLater(app)
  assert.equal(uploads().length, 2)
  for (let sent = 3; sent <= 4; sent++) { app = openApp(); await beatLater(app); assert.equal(uploads().length, sent) }
  assert.equal(rowOf('once').lastError, app.tr('queue.notUploaded'))
  await beatLater(app); app = openApp(); await beatLater(app); await beatLater(app)
  assert.equal(uploads().length, 4, 'no more by itself, not even after reopening')
  assert.equal(rowOf('once').state, 'failed')
  // The user sends it again: the same capture under the same id, with the count started over.
  app.queue.retry(await app.queue.retryPlan(null), false); await flush()
  assert.deepEqual([uploads().length, rowOf('once').gatewayFailures], [5, 1])
  answer = healthy; await beatLater(app)
  assert.equal(rowOf('once').state, 'uploaded')
  assert.deepEqual(new Set(uploads().map(c => c.mediaId)), new Set(['once']))
})

// Three bodies of a 502: only the one with the reason says "may already be done"; an upload treats them alike.
for (const [name, body, says] of [
  ['with reason maybe_processed', { code: 502, message: 'server text', reason: 'maybe_processed' }, true],
  ['without a reason', { code: 502, message: 'server text' }, false],
  ['that is not JSON', '<html>maybe_processed</html>', false],
] as Array<[string, any, boolean]>) test('a 502 ' + name, async () => {
  const app = openApp()
  capture('r', app)
  answer = url => url.endsWith('/auth/me') || url.endsWith('/billing/cloud-state') ? healthy(url) : { status: 502, body }
  const sentence = says ? '请求可能已经处理，请先刷新确认，再决定要不要重试。' : 'HTTP 502'
  const asks = () => calls.filter(c => c.url.endsWith('/assistant/chat'))
  for (const call of [
    () => app.backend.personalRequest('assistant/chat', 'POST', { requestId: 'r' }, 'fake'),
    () => app.backend.cloudBillingState('fake', 'v1'),
    () => app.backend.deleteAccount(),
  ] as Array<() => Promise<unknown>>) {
    const error: any = await call().then(() => null, (e: any) => e)
    assert.ok(error !== null && !(error instanceof app.m.MaintenanceError))
    assert.deepEqual([error.code, error.message], [502, sentence])
    assert.equal(app.m.knownOr(error, 'own'), says ? sentence : 'own', 'a page with a sentence of its own')
  }
  // Nothing was asked to be done by a request that only reads.
  await assert.rejects(app.backend.personalRequest('assistant/status', 'GET', null, 'fake'), (e: any) => e.message === 'HTTP 502')
  app.queue.autoKick(); await flush()
  assert.deepEqual([rowOf('r').state, rowOf('r').gatewayFailures, uploads().length, app.m.maintenanceText(app.base)], ['failed', 1, 1, ''])
  assert.ok(rowOf('r').lastError !== app.tr('error.maybeProcessed') && rowOf('r').lastError !== 'server text')
  assert.equal(asks().length, 1); assert.equal(session, 'fake')
  answer = healthy; app.m.probeMaintenance(app.base); await flush()
  assert.equal(asks().length, 1, 'never by itself')
})

// The server finished the question and the connection broke before its answer. The page itself (Personal.ets) cannot run
// here; these are the requests it makes: the question once, then what a refresh reads.
test('a question done before the connection broke is found by reading, not asked again', async () => {
  const app = openApp(), done: string[] = []
  answer = url => {
    if (url.endsWith('/assistant/chat')) {
      done.push(JSON.parse(calls[calls.length - 1].body!).requestId)
      return { status: 502, body: { code: 502, reason: 'maybe_processed', message: 'server text' } }
    }
    const id = url.split('/requests/')[1]
    if (id !== undefined) return done.includes(id) ? { status: 200, body: { code: 0, data: { status: 'completed', requestId: id, conversationId: 'c', answer: 'Answer' } } } : { status: 404 }
    return healthy(url)
  }
  const posts = () => calls.filter(c => c.method === 'POST')
  await assert.rejects(app.backend.personalRequest('assistant/chat', 'POST', { message: 'q', requestId: 'once' }, 'fake'), (e: any) => e.message === '请求可能已经处理，请先刷新确认，再决定要不要重试。')
  await flush(); assert.equal(posts().length, 1, 'nothing is sent again by itself')
  const found = await app.backend.personalRequest('assistant/requests/once', 'GET', null, 'fake')
  assert.deepEqual([found.status, found.answer], ['completed', 'Answer'])
  assert.deepEqual([posts().length, done], [1, ['once']])
})

test('no network, maintenance and a 502 before the upload itself take none of the three', async () => {
  const app = openApp(true)
  capture('c', app)
  answer = onUpload('offline')
  app.queue.autoKick(); await flush(); await beatLater(app)
  assert.deepEqual([uploads().length, rowOf('c').state, rowOf('c').gatewayFailures], [2, 'failed', undefined])
  answer = onUpload(down()); await beatLater(app)
  assert.deepEqual([uploads().length, rowOf('c').state, rowOf('c').gatewayFailures], [3, 'waiting', undefined])
  answer = url => url.endsWith('/ai-consent') ? { status: 502 } : healthy(url)
  app.m.probeMaintenance(app.base); await flush(); await beatLater(app)
  assert.deepEqual([uploads().length, rowOf('c').state, rowOf('c').gatewayFailures], [3, 'failed', undefined], 'the consent is read first; nothing was uploaded')
})

const ORGANIZING: Answer = { status: 200, body: { code: 1, reason: 'CAPTURE_ORGANIZING', message: 'server text' } }
/** The line the queue page shows under a capture kept on the phone; '' when it is not. */
async function heldLine(app: any, id: string): Promise<string> {
  const item = (await app.store.loadAllAccounts()).find((i: any) => i.id === id)
  const hold = app.hold.uploadHoldOf(item, { accountScope: app.base + ':user:71', captureSession: 'print:fake' })
  return hold === null ? '' : app.tr(app.hold.holdMessageKey(hold))
}

test('an upload still being organized: not failed, not counted, says so, and goes again only by hand with the same id', async () => {
  let app = openApp()
  assert.equal(app.organizing.OrganizingResend.on, false, 'off by default')
  capture('a', app); capture('b', app)
  answer = onUpload(ORGANIZING); app.queue.autoKick(); await flush(); await flush()
  assert.deepEqual(new Set(uploads().map(c => c.mediaId)), new Set(['a', 'b']), 'one does not hold up the other')
  assert.equal(uploads().length, 2)
  assert.deepEqual([rowOf('a').state, rowOf('a').gatewayFailures, rowOf('a').lastError], ['waiting', undefined, undefined])
  assert.equal(await heldLine(app, 'a'), '还在整理，稍后再看。')
  await beatLater(app); app = openApp(); await beatLater(app); await beatLater(app)
  assert.equal(uploads().length, 2, 'nothing goes out by itself, not even after reopening')
  // By hand, and again while it is still being organized: the same id every time.
  app.queue.retry(await app.queue.retryPlan(['a']), false); await flush()
  assert.equal(uploads().length, 3); assert.equal(await heldLine(app, 'a'), '还在整理，稍后再看。')
  answer = healthy; app.queue.retry(await app.queue.retryPlan(null), false); await flush(); await flush()
  assert.deepEqual([rowOf('a').state, rowOf('b').state, uploads().length], ['uploaded', 'uploaded', 5])
  assert.deepEqual(new Set(uploads().map(c => c.mediaId)), new Set(['a', 'b']))
})

test('sent again and answered "not organized, original saved": it is uploaded, says the original is saved, and never goes out again', async () => {
  let app = openApp()
  capture('a', app); disk.set((await app.store.loadAllAccounts())[0].localPath, 'photo')
  answer = onUpload(ORGANIZING); app.queue.autoKick(); await flush()
  // What the server answers once an organizing that ran out of time is sent again.
  answer = onUpload({ status: 200, body: { code: 0, id: 1, organization: { state: 'failed', originalName: 'a.jpg', fileName: 'a.jpg', tags: [] } } })
  app.queue.retry(await app.queue.retryPlan(['a']), false); await flush(); await flush()
  assert.deepEqual([rowOf('a').state, rowOf('a').lastError, rowOf('a').organizingSince, await heldLine(app, 'a')], ['uploaded', undefined, undefined, ''])
  const { organizationCaptionKey, organizationNotice } = app
  assert.equal(organizationNotice(organizations['a']) ?? app.tr('organize.' + organizationCaptionKey(organizations['a'])), '原件已按原名保存，未自动整理')
  await beatLater(app); app = openApp(); await beatLater(app)
  assert.deepEqual(uploads().map(c => c.mediaId), ['a', 'a'])
})

test('with the switch on it goes again by itself, further and further apart, and stops after 10 minutes', async () => {
  const app = openApp()
  app.organizing.OrganizingResend.on = true
  capture('a', app)
  answer = onUpload(ORGANIZING); app.queue.autoKick(); await flush()
  const sentAt: number[] = [0]
  for (let s = 5; s <= 1800; s += 5) {
    const before = uploads().length
    mock.timers.tick(5000); app.queue.autoKick(); await flush()
    if (uploads().length > before) sentAt.push(s)
  }
  assert.deepEqual(sentAt, [0, 30, 60, 120, 240, 360, 480])
  assert.deepEqual([rowOf('a').state, rowOf('a').gatewayFailures, await heldLine(app, 'a')], ['waiting', undefined, '还在整理，稍后再看。'])
  // By hand it starts over; then it is found finished.
  app.queue.retry(await app.queue.retryPlan(null), false); await flush()
  answer = healthy; mock.timers.tick(30000); app.queue.autoKick(); await flush()
  assert.equal(rowOf('a').state, 'uploaded'); assert.deepEqual(new Set(uploads().map(c => c.mediaId)), new Set(['a']))
})

test('only the field counts: the same words without it stay an ordinary failure', async () => {
  const app = openApp()
  capture('a', app)
  answer = onUpload({ status: 200, body: { code: 1, message: '这份采集正在整理，请稍后使用同一采集重试' } }); app.queue.autoKick(); await flush()
  assert.deepEqual([rowOf('a').state, rowOf('a').organizingSince], ['failed', undefined])
})
