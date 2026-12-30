// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#2949: per-capture account on Harmony. Real EvidenceStore + UploadQueue + UploadAccount over an
// in-memory file system; only the kits, the network and the transfer-state table are stand-ins.
import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {dirname, resolve} from 'node:path'
import {fileURLToPath} from 'node:url'
import ts from 'typescript'

const ETS = resolve(dirname(fileURLToPath(import.meta.url)), '../entry/src/main/ets')

function memoryFs() {
  const files = new Map(), dirs = new Set()
  const fs = {
    OpenMode: {WRITE_ONLY: 1, READ_WRITE: 2, CREATE: 64, TRUNC: 512},
    accessSync: p => files.has(p) || dirs.has(p),
    mkdirSync: p => { dirs.add(p) },
    listFileSync: d => [...files.keys()].filter(p => dirname(p) === d).map(p => p.slice(d.length + 1)),
    readTextSync: p => files.get(p),
    openSync: p => ({fd: p}),
    writeSync: (fd, text) => { files.set(fd, text) },
    closeSync: () => {},
    renameSync: (a, b) => { files.set(b, files.get(a)); files.delete(a) },
    copyFileSync: (a, b) => { files.set(b, files.get(a)) },
    unlinkSync: p => { files.delete(p) },
    copyFile: async (a, b) => { files.set(b, files.get(a)) },
    moveFile: async (a, b) => { files.set(b, files.get(a)); files.delete(a) },
    unlink: async p => { files.delete(p) },
  }
  return {fs, files}
}

function harness(options = {}) {
  const {fs, files} = memoryFs()
  let uuid = 0
  const mocks = {
    '@kit.CoreFileKit': {fileIo: fs, hash: {hash: async p => 'sha-' + files.get(p)}},
    '@kit.ArkTS': {JSON, util: {generateRandomUUID: () => 'id-' + String(++uuid).padStart(3, '0')}},
    '@kit.PerformanceAnalysisKit': {hilog: {info() {}, warn() {}}},
    '../design/L10n': {tr: (k, v) => v?.account === undefined ? k : k + '|' + v.account},
    '../model/TransferState': {
      TransferState: {waiting: 'waiting', uploading: 'uploading', uploaded: 'uploaded', arrived: 'arrived', failed: 'failed'},
      TransferEvent: {retryAuto: 'retryAuto'},
      TransferPhase: {uploading: 'uploading', staged: 'staged', landed: 'landed'},
      TransferStateOps: {phaseOf: s => s === 'uploaded' ? 'staged' : 'uploading', whereItIs: s => 'where.' + s, caption: s => s, fromRaw: s => s, next: () => 'waiting', recovered: () => 'waiting',
        applyingStatus: (state, delivered, _w, expiresAt) => ({state: delivered ? 'arrived' : state, expiresAt: delivered ? null : expiresAt})},
    },
    './TransferState': null,
    './DeviceFacts': {},
    './CloudEpoch': {cloudGeneration: () => 0},
    '../model/Backoff': {Backoff: class { onFailure() {} reset() {} }},
    '../model/UploadNaming': {uploadFileName: () => 'x.jpg'},
    '../model/Envelope': {
      ApiError: class extends Error { constructor(code, message) { super(message); this.code = code } },
      Unauthorized: class extends Error {},
    },
    './Uploader': {}, './Backend': {},
  }
  mocks['./TransferState'] = mocks['../model/TransferState']
  const cache = new Map()
  const load = file => {
    if (cache.has(file)) return cache.get(file)
    const exports = {}
    cache.set(file, exports)
    const code = ts.transpileModule(readFileSync(file, 'utf8'),
      {compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022}}).outputText
    const req = name => {
      if (name in mocks) return mocks[name]
      if (name.startsWith('.')) return load(resolve(dirname(file), name) + '.ets')
      return {}
    }
    new Function('require', 'exports', code)(req, exports)
    return exports
  }
  if (options.keepScratchMarks) {
    // The stored manifest drops isDefault/projectType today (decodeRelayProject, a separate pre-existing gap);
    // keep them here so the queue's 临时项目 path can be exercised at all.
    const api = load(ETS + '/services/ApiTypes.ets')
    const decode = api.decodeRelayProject
    mocks['./ApiTypes'] = {...api, decodeRelayProject: o => {
      const p = decode(o)
      if (p !== null) { p.isDefault = o.isDefault; p.projectType = o.projectType }
      return p
    }}
  }
  const {EvidenceStore} = load(ETS + '/services/EvidenceStore.ets')
  const {UploadQueue} = load(ETS + '/services/UploadQueue.ets')
  const account = load(ETS + '/model/UploadAccount.ets')
  const store = new EvidenceStore('/root', {model: 'm', osVersion: 'o', appVersion: 'a'})
  const state = {stamp: {accountScope: null, captureSession: null}, account: null}
  store.stamp = async () => state.stamp
  const sent = []
  const uploader = {sweepStale: async () => {}, upload: async item => { sent.push(item.id) }}
  const queue = new UploadQueue(store, uploader, {persistentCloudWritable: async () => true}, async () => state.account)
  let clock = 0
  const capture = async (project, stamp) => {
    state.stamp = stamp
    files.set('/tmp/' + (++clock), 'bytes' + clock)
    return (await store.save('photo', '/tmp/' + clock, Date.UTC(2026, 11, 1, 0, clock), null, project)).id
  }
  const row = id => JSON.parse(files.get('/root/manifest/' + id + '.json'))
  return {store, queue, state, sent, capture, row, files, account, UploadQueue, load, mocks}
}

const A = {scope: 'https://addin.aiworkdeck.com:user:41', session: 'fp-a'}
const A2 = {scope: A.scope, session: 'fp-a-again'}
const B = {scope: 'https://addin.aiworkdeck.com:user:42', session: 'fp-b'}
const P1 = {deviceId: 'mac', key: '7', name: '包晴天'}
const P2 = {deviceId: 'mac', key: '8', name: '第二项目'}
const stampOf = a => ({accountScope: a.scope, captureSession: null})
const legacy = {accountScope: null, captureSession: null}

test('Harmony: own captures go, another account\'s stay on the phone with the reason, and go after switching back', async () => {
  const h = harness()
  const mine = await h.capture(P1, stampOf(A))
  const theirs = await h.capture(P1, stampOf(B))
  h.state.account = A
  await h.queue.kick()
  assert.deepEqual(h.sent, [mine])
  assert.equal(h.row(theirs).state, 'waiting')
  assert.ok(h.files.has('/root/media/' + theirs + '.jpg'))
  const item = (await h.store.loadAllAccounts()).find(i => i.id === theirs)
  assert.equal(h.account.uploadHoldOf(item, stampOf(A)), 'otherAccount')
  assert.equal(h.account.holdMessageKey('otherAccount'), 'queue.otherAccount')
  h.state.account = B
  await h.queue.kick()
  assert.deepEqual(h.sent, [mine, theirs])
})

test('Harmony: a capture with no recorded account waits for confirmation; cancel leaves it, confirm records the account and sends it', async () => {
  const h = harness()
  const old = await h.capture(P1, legacy)
  await h.store.updateState(old, 'failed', 0, null, true)
  h.state.account = A
  await h.queue.kick()
  assert.deepEqual(h.sent, [])
  const item = (await h.store.loadAllAccounts())[0]
  assert.equal(h.account.uploadHoldOf(item, stampOf(A)), 'confirmAccount')
  const plan = await h.queue.retryPlan([old])
  assert.deepEqual(plan.needsConfirmation, [old])
  await h.queue.retry(plan, false)
  assert.equal(h.row(old).accountScope, undefined)
  assert.equal(h.row(old).cloudResumeRequired, true)
  assert.deepEqual(h.sent, [])
  await h.queue.retry(plan, true)
  assert.equal(h.row(old).accountScope, A.scope)
  assert.deepEqual(h.sent, [old])
  assert.equal(h.row(old).state, 'uploaded')
})

test('Harmony: new captures are not held back by an old paused one, and a single retry unpauses only that one', async () => {
  const h = harness()
  const old1 = await h.capture(P1, legacy)
  const old2 = await h.capture(P1, stampOf(A))
  await h.store.updateState(old1, 'failed', 0, null, true)
  await h.store.updateState(old2, 'failed', 0, null, true)
  const fresh = await h.capture(P1, stampOf(A))
  h.state.account = A
  await h.queue.kick()
  assert.deepEqual(h.sent, [fresh])
  const plan = await h.queue.retryPlan([old2])
  assert.deepEqual(plan.ready, [old2])
  assert.deepEqual(plan.needsConfirmation, [])
  await h.queue.retry(plan, false)
  assert.deepEqual(h.sent, [fresh, old2])
  assert.equal(h.row(old1).cloudResumeRequired, true)
  assert.equal(h.row(old1).state, 'failed')
})

test('Harmony: retry all is one plan — counts per project, skips unfiled and another account\'s with reasons', async () => {
  const h = harness()
  const a1 = await h.capture(P1, legacy)
  const a2 = await h.capture(P1, stampOf(A))
  const a3 = await h.capture(P2, legacy)
  const unfiled = await h.capture(null, legacy)
  const other = await h.capture(P2, stampOf(B))
  for (const id of [a1, a2, a3, unfiled, other]) await h.store.updateState(id, 'failed', 0, null, true)
  h.state.account = A
  const plan = await h.queue.retryPlan(null)
  assert.deepEqual(plan.ready, [a2])
  assert.deepEqual(plan.needsConfirmation, [a1, a3])
  assert.deepEqual(plan.projects, [{name: '包晴天', count: 2}, {name: '第二项目', count: 1}])
  assert.equal(plan.skippedUnassigned, 1)
  assert.equal(plan.skippedOtherAccount, 1)
  await h.queue.retry(plan, true)
  assert.deepEqual(h.sent, [a1, a2, a3])
  assert.equal(h.row(unfiled).state, 'failed')
  assert.equal(h.row(other).state, 'failed')
  assert.equal(h.row(other).accountScope, B.scope)
})

test('Harmony: captures of a session not verified yet are claimed by that same session, not by a new sign-in', async () => {
  const h = harness()
  const sameSession = await h.capture(P1, {accountScope: null, captureSession: A.session})
  const earlier = await h.capture(P1, {accountScope: null, captureSession: 'fp-older'})
  h.state.account = A2
  await h.queue.kick()
  assert.deepEqual(h.sent, [])
  h.state.account = A
  await h.queue.kick()
  assert.deepEqual(h.sent, [sameSession])
  assert.equal(h.row(sameSession).accountScope, A.scope)
  assert.equal(h.row(sameSession).captureSession, undefined)
  assert.equal(h.row(earlier).accountScope, undefined)
})

test('Harmony: no verified account sends nothing and refuses a retry; a changed account refuses a shown plan', async () => {
  const h = harness()
  const id = await h.capture(P1, stampOf(A))
  await h.store.updateState(id, 'failed', 0, null, true)
  h.state.account = null
  await h.queue.kick()
  assert.deepEqual(h.sent, [])
  await assert.rejects(h.queue.retryPlan(null), /queue\.accountUnverified/)
  h.state.account = A
  const plan = await h.queue.retryPlan(null)
  h.state.account = B
  await assert.rejects(h.queue.retry(plan, false), /queue\.retryAccountChanged/)
  assert.equal(h.row(id).cloudResumeRequired, true)
  assert.deepEqual(h.sent, [])
})

test('Harmony: the account survives every rewrite of the record', async () => {
  const h = harness()
  const id = await h.capture(null, {accountScope: null, captureSession: 'fp-x'})
  await h.store.setProject(id, P1)
  await h.store.markSavedToAlbum(id)
  await h.store.updateState(id, 'failed', 0, 'net', null)
  assert.equal(h.row(id).captureSession, 'fp-x')
  await h.store.claimAccount([id], A.scope)
  await h.store.updateState(id, 'waiting', 0, null, null)
  await h.store.markSavedToAlbum(id)
  const r = h.row(id)
  assert.equal(r.accountScope, A.scope)
  assert.equal(r.captureSession, undefined)
  assert.equal(r.project.name, '包晴天')
  const item = (await h.store.loadAllAccounts())[0]
  assert.equal(item.accountScope, A.scope)
  await h.store.claimAccount([id], B.scope)
  assert.equal(h.row(id).accountScope, A.scope)
})

// Round two (dev-board#2949 review F1, F3, F4 and the sign-in race).
const SCRATCH = {deviceId: 'cloud', key: '41', name: '临时项目', isDefault: true, projectType: 'SCRATCH'}
const read = path => readFileSync(ETS + path, 'utf8')

test('Harmony: a recording keeps the account it was started under; an old draft with none is unknown', async () => {
  const h = harness()
  h.state.stamp = stampOf(B)
  h.files.set('/tmp/rec', 'audio')
  const started = (await h.store.save('audio', '/tmp/rec', Date.UTC(2026, 11, 1), null, P1, stampOf(A))).id
  assert.equal(h.row(started).accountScope, A.scope)
  h.files.set('/tmp/old', 'audio')
  const old = (await h.store.save('audio', '/tmp/old', Date.UTC(2026, 11, 1), null, P1, legacy)).id
  assert.equal(h.row(old).accountScope, undefined)
  const item = (await h.store.loadAllAccounts()).find(i => i.id === old)
  assert.equal(h.account.uploadHoldOf(item, stampOf(B)), 'confirmAccount')
  const recorder = read('/services/RecorderService.ets')
  assert.match(recorder, /this\.stamp = await ServiceLocator\.store\.stampNow\(\)/)
  assert.match(recorder, /accountScope/)
  assert.match(recorder, /store\.save\([^)]*,\s*stamp\)/)
})

function scratchQueue(h, probe) {
  const sent = []
  const uploader = {sweepStale: async () => {}, upload: async item => { sent.push(item.id) }}
  const queue = new h.UploadQueue(h.store, uploader, {persistentCloudWritable: probe}, async () => h.state.account)
  return {queue, sent}
}

test('Harmony: without cloud storage, 临时项目 cleanup moves only the verified account\'s own captures', async () => {
  const h = harness({keepScratchMarks: true})
  const mine = await h.capture(SCRATCH, stampOf(A))
  const theirs = await h.capture(SCRATCH, stampOf(B))
  h.state.account = A
  const {queue} = scratchQueue(h, async () => false)
  await queue.kick()
  assert.equal(h.row(mine).project, undefined)
  assert.equal(h.row(theirs).project.name, '临时项目')
})

test('Harmony: no own 临时项目 capture, no probe; an account change during the probe drops its answer', async () => {
  const h = harness({keepScratchMarks: true})
  const theirs = await h.capture(SCRATCH, stampOf(B))
  h.state.account = A
  let probes = 0
  await scratchQueue(h, async () => { probes++; return false }).queue.kick()
  assert.equal(probes, 0)
  assert.equal(h.row(theirs).project.name, '临时项目')
  const mine = await h.capture(SCRATCH, stampOf(A))
  await scratchQueue(h, async () => { probes++; h.state.account = B; return false }).queue.kick()
  assert.equal(probes, 1)
  assert.equal(h.row(mine).project.name, '临时项目')
  assert.equal(h.row(theirs).project.name, '临时项目')
})

test('Harmony: waiting for the account to be verified is its own hold with a reason', async () => {
  const h = harness()
  const own = await h.capture(P1, stampOf(A))
  const session = await h.capture(P1, {accountScope: null, captureSession: 'fp-now'})
  const items = await h.store.loadAllAccounts()
  const unverified = {accountScope: null, captureSession: 'fp-now'}
  assert.equal(h.account.uploadHoldOf(items.find(i => i.id === own), unverified), 'verifyingAccount')
  assert.equal(h.account.uploadHoldOf(items.find(i => i.id === session), unverified), 'verifyingAccount')
  assert.equal(h.account.holdMessageKey('verifyingAccount'), 'queue.accountVerifying')
  assert.match(read('/pages/Queue.ets'), /UploadHold\.verifyingAccount/)
})

test('Harmony: a capture goes only with its own account\'s session; a sign-in after the pick leaves it waiting', async () => {
  const h = harness()
  const {ownsCapture, UploadAccountChanged} = h.account
  const mine = {accountScope: A.scope, captureSession: null}
  assert.equal(ownsCapture(mine, {accountScope: A.scope, captureSession: 'fp-a'}), true)
  assert.equal(ownsCapture(mine, {accountScope: null, captureSession: 'fp-b'}), false)
  assert.equal(ownsCapture(mine, {accountScope: B.scope, captureSession: 'fp-b'}), false)
  const pending = {accountScope: null, captureSession: 'fp-a'}
  assert.equal(ownsCapture(pending, {accountScope: null, captureSession: 'fp-a'}), true)
  assert.equal(ownsCapture(pending, {accountScope: null, captureSession: 'fp-b'}), false)
  assert.equal(ownsCapture(legacy, {accountScope: null, captureSession: null}), false)
  const uploader = read('/services/Uploader.ets')
  assert.ok(uploader.indexOf('ownsCapture(item') > 0 && uploader.indexOf('ownsCapture(item') < uploader.indexOf('await cloudEpoch('))

  const id = await h.capture(P1, stampOf(A))
  h.state.account = A
  const queue = new h.UploadQueue(h.store, {sweepStale: async () => {}, upload: async () => { throw new UploadAccountChanged() }},
    {persistentCloudWritable: async () => true}, async () => h.state.account)
  await queue.kick()
  assert.equal(h.row(id).state, 'waiting')
  assert.equal(h.row(id).lastError, undefined)
})

// Round three (dev-board#2949 review R2-2): the queue page itself, its build() cut away (ArkUI layout is not run
// here). Its account notes must follow the session while the page stays open.
function queuePage(h, page) {
  let source = readFileSync(ETS + '/pages/Queue.ets', 'utf8')
  const start = source.indexOf('  build() {')
  const end = source.lastIndexOf('  /**', source.indexOf('  private retryAll('))
  source = (source.slice(0, start) + source.slice(end)).replace('@Component\n', '')
    .replace('export struct Queue', 'export class Queue').replace(/@(State|StorageProp|StorageLink|Watch)(\([^)]*\))?\s*/g, '')
  const code = ts.transpileModule(source, {compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022}}).outputText
  const subscribers = []
  const model = {shared: {account: page.account ?? null, accountGeneration: 0, selectedProject: P1, otherPending: () => 0, currentItems: () => page.items, hiddenCaptures: {otherAccount: 0, verifying: 0, unrecorded: [], accountScope: null},
    retryPlan: async () => page.gate === undefined ? page.plan : await page.gate(),
    subscribe: cb => { subscribers.push(cb); return subscribers.length - 1 }, unsubscribe() {}}}
  const locator = {
    session: {current: async () => page.sid ?? 'sid'}, baseUrl: () => 'https://addin.aiworkdeck.com', region: 'cn',
    sessionStamp: async () => { page.stampAsks++; return page.stamp },
    prefs: {organizationResult: () => undefined},
    queue: {progress: new Map(), checkDelivered: async () => new Map(), retry: async (_plan, confirmed) => { page.retries++; page.confirmed = confirmed }},
  }
  const mocks = {
    '@kit.CoreFileKit': {fileUri: {}}, '@kit.PerformanceAnalysisKit': {hilog: {info() {}, warn() {}}},
    '../services/Prefs': {Prefs: {organizationScope: (b, s) => b + '|' + s}},
    '../services/ApiTypes': {organizationCaptionKey: () => '', organizationNotice: () => null},
    '../AppModel': {AppModel: model}, '../design/Components': {}, '../design/L10n': {tr: (k, v) => v?.account === undefined ? k : k + '|' + v.account},
    '../design/Tokens': {Tk: {L: {fgMuted: 'm'}, S: {failed: 'f', waiting: 'w', moving: 'm', arrived: 'a'}, color: () => '#000'}},
    '../model/Capture': {MediaKind: {audio: 'audio'}}, '../model/Format': {formatHm: () => '00:00'},
    '../model/QueueExpiry': {EXPIRY_WARN_DAYS: 3, expiryDaysLeft: () => null},
    '../model/TransferState': {TransferState: {waiting: 'waiting', uploading: 'uploading', uploaded: 'uploaded', failed: 'failed'},
      TransferPhase: {uploading: 'uploading', staged: 'staged', landed: 'landed'},
      TransferStateOps: {phaseOf: s => s === 'uploaded' ? 'staged' : 'uploading', dotToken: () => '', detail: s => s, whereItIs: s => 'where.' + s}},
    '../services/ServiceLocator': {ServiceLocator: locator}, '../services/CloudEpoch': {verifiedUser: async () => page.user === undefined ? null : await page.user()},
    '../model/AccountRegion': {baseUrlOf: () => '', currentAppLanguage: () => 'en'},
    '../model/UploadAccount': h.account, '../model/CaptureVisibility': h.load(ETS + '/model/CaptureVisibility.ets'), './HiddenCaptureLines': {},
  }
  const exports = {}
  new Function('require', 'exports', 'NavPathStack', 'setInterval', 'clearInterval', code)(name => {
    assert.ok(name in mocks, 'unexpected module ' + name); return mocks[name]
  }, exports, class {}, () => 1, () => {})
  const p = new exports.Queue()
  const toasts = [], dialogs = []
  p.getUIContext = () => ({getPromptAction: () => ({showToast: t => toasts.push(t.message)}), showAlertDialog: d => dialogs.push(d)})
  return {p, model: model.shared, toasts, dialogs, notify: () => { for (const cb of subscribers) cb() }}
}
const settle = async () => { for (let i = 0; i < 10; i++) await new Promise(r => setImmediate(r)) }
const errors = p => Object.fromEntries(p.sections.flatMap(s => s.rows).map(r => [r.key.split('|')[0], r.error]))

test('Harmony: Queue open while the account is verified shows each capture\'s real reason, without a refresh loop', async () => {
  const h = harness()
  const own = await h.capture(P1, stampOf(A))
  const foreign = await h.capture(P1, stampOf(B))
  await h.store.updateState(own, 'failed', 0, 'boom')
  const page = {items: await h.store.loadAllAccounts(), stamp: {accountScope: null, captureSession: 'fp-a'}, stampAsks: 0,
    plan: {account: A.scope, ready: [own], needsConfirmation: [], projects: [], skippedUnassigned: 0, skippedOtherAccount: 0}, retries: 0}
  const {p, notify} = queuePage(h, page)
  p.aboutToAppear(); await settle()
  assert.deepEqual(errors(p), {[own]: 'queue.accountVerifying', [foreign]: 'queue.accountVerifying'})

  // The heartbeat verifies the account; the model tells the page something changed.
  page.stamp = stampOf(A)
  const asked = page.stampAsks
  notify(); await settle()
  assert.deepEqual(errors(p), {[own]: 'boom', [foreign]: 'queue.otherAccount'})
  assert.equal(page.stampAsks - asked, 1, 'one change, one stamp read: the rebuild does not ask again')

  // Signed out and back in unverified: the receipt poll alone brings the note back.
  page.stamp = {accountScope: null, captureSession: 'fp-a2'}
  p.poll(); await settle()
  assert.equal(errors(p)[foreign], 'queue.accountVerifying')

  // An ordinary retry (no confirmation needed) reads the stamp again afterwards.
  page.stamp = stampOf(A)
  p.retryAll(); await settle()
  assert.equal(page.retries, 1)
  assert.deepEqual(errors(p), {[own]: 'boom', [foreign]: 'queue.otherAccount'})
  p.aboutToDisappear()
})

// dev-board#2949: the user confirms where a client's file goes by the account's name. A page with one capture that
// has no recorded account, so a retry has to ask.
async function askingPage(over = {}) {
  const h = harness()
  const id = await h.capture(P1, {accountScope: null, captureSession: null})
  const page = {items: await h.store.loadAllAccounts(), stamp: stampOf(A), stampAsks: 0, retries: 0,
    plan: {account: A.scope, ready: [], needsConfirmation: [id], projects: [{name: 'Matter', count: 1}], skippedUnassigned: 0, skippedOtherAccount: 0}, ...over}
  const q = queuePage(h, page)
  q.p.aboutToAppear(); await settle()
  return {...q, page, id}
}
const named = (displayName, username = '') => ({id: 7, displayName, username})

test('Harmony: a retry asks with the account name, fetched first when it is not known yet', async () => {
  const q = await askingPage({user: async () => named('  ', ' 13800007301 ')})
  q.p.retryAll(); await settle()
  assert.equal(q.dialogs[0].title, 'queue.confirmAll.title|13800007301')
  assert.equal(q.page.retries, 0)
  q.dialogs[0].secondaryButton.action(); await settle()
  assert.deepEqual([q.page.retries, q.page.confirmed], [1, true])
})

test('Harmony: without an account name there is nothing to confirm and the user is told', async () => {
  for (const user of [async () => { throw new Error('offline') }, async () => named(' ', ' ')]) {
    const q = await askingPage({user})
    q.p.retryAll(); await settle()
    assert.deepEqual([q.dialogs.length, q.page.retries], [0, 0])
    assert.deepEqual(q.toasts, ['queue.accountUnverified'])
  }
})

test('Harmony: another account voids a question that is open or on its way', async () => {
  const open = await askingPage({account: named('林嘉禾')})
  open.p.retryAll(); await settle()
  open.model.accountGeneration++
  open.dialogs[0].secondaryButton.action(); await settle()
  assert.equal(open.page.retries, 0)
  assert.deepEqual(open.toasts, ['queue.retryAccountChanged'])

  let answer
  const early = await askingPage({user: () => new Promise(r => { answer = r })})
  early.p.retryAll(); await settle()
  early.model.accountGeneration++
  answer(named('林嘉禾')); await settle()
  assert.deepEqual([early.dialogs.length, early.toasts.length, early.page.retries], [0, 0, 0])
})

test('Harmony: a held capture is not titled uploading', async () => {
  const q = await askingPage()
  assert.deepEqual(q.p.sections.flatMap(s => s.rows).map(r => [r.detail, r.error]), [['where.waiting', 'queue.confirmAccount']])
})

// Round four (dev-board#2949 review S1, S2, S4).
test('Harmony: a plan that arrives after the account changed or the page closed says and sends nothing', async () => {
  const ready = {account: A.scope, ready: ['x'], needsConfirmation: [], projects: [], skippedUnassigned: 0, skippedOtherAccount: 1}
  for (const leave of [q => { q.model.accountGeneration++ }, q => q.p.aboutToDisappear()]) {
    for (const answer of [r => r.done(ready), r => r.fail(new Error('boom'))]) {
      let reply
      const q = await askingPage({account: named('林嘉禾'), gate: () => new Promise((done, fail) => { reply = {done, fail} })})
      q.p.retryAll(); await settle()
      leave(q)
      answer(reply); await settle()
      assert.deepEqual([q.toasts, q.dialogs.length, q.page.retries], [[], 0, 0])
    }
  }
})

test('Harmony: tapping twice asks once; the next question comes only after this one is answered', async () => {
  const q = await askingPage({user: async () => named('林嘉禾')})
  q.p.retryAll(); q.p.retryAll(); await settle()
  assert.equal(q.dialogs.length, 1)
  q.p.retryAll(); await settle()
  assert.equal(q.dialogs.length, 1)
  for (const close of [d => d.primaryButton.action(), d => d.cancel()]) {
    const before = q.dialogs.length
    close(q.dialogs[before - 1])
    q.p.retryAll(); await settle()
    assert.equal(q.dialogs.length, before + 1)
  }
  assert.equal(q.page.retries, 0)
})

test('Harmony: a capture held for its account has its own section and is not counted as uploading', async () => {
  const h = harness()
  const own = await h.capture(P1, stampOf(A))
  const old = await h.capture(P1, legacy)
  const items = await h.store.loadAllAccounts()
  const {p} = queuePage(h, {items, stamp: stampOf(A), stampAsks: 0})
  p.aboutToAppear(); await settle()
  assert.deepEqual(p.sections.map(s => [s.title, s.rows.map(r => r.id)]), [['where.waiting', [old]], ['queue.section.uploading', [own]]])
  assert.equal(p.canRetryAll, true)

  const {tallyForItems} = h.load(ETS + '/model/TransferTally.ets')
  const t = tallyForItems(items, stampOf(A))
  assert.deepEqual([t.uploading, t.held, t.total], [1, 1, 2])
})

/** The real AppModel over stand-ins for everything it talks to. */
function appModel(h, over) {
  const no = async () => {}
  const locator = {session: {current: async () => 'sid'}, baseUrl: () => 'https://addin.aiworkdeck.com', backend: {logout: no},
    prefs: {clearOrganization: no, setSelectedProject: no, viewedOldCaptures: async () => []}, store: {loadAllAccounts: async () => [], claimAccount: async () => 0}, sessionStamp: async () => stampOf(A), uploadAccount: async () => A,
    rememberSignedIn: no, ...over}
  const mocks = {
    './services/Prefs': {Prefs: {organizationScope: () => 'scope'}}, './services/ServiceLocator': {ServiceLocator: locator},
    '@kit.PerformanceAnalysisKit': {hilog: {info() {}, warn() {}}}, './model/AppModelLogic': {otherPendingCount: () => 0},
    './services/AlbumSaver': {AlbumSaver: class {}}, './services/PersonalConversationStore': {PersonalConversationStore: {clear: no}},
    './services/CalendarReminders': {CalendarReminders: {clear: no}}, './model/TransferState': h.mocks['./TransferState'],
    './model/Envelope': h.mocks['../model/Envelope'], './services/ApiTypes': {}, './model/Loc': {}, './services/RecorderService': {RecorderService: {shared: h.recorder ??= {isActive: false}}}, './ScreenshotMode': {ScreenshotMode: {enabled: false}},
  }
  const code = ts.transpileModule(read('/AppModel.ets'), {compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022}}).outputText
  const exports = {}
  new Function('require', 'exports', code)(name => name in mocks ? mocks[name] : h.load(resolve(ETS, name) + '.ets'), exports)
  return exports.AppModel.shared
}

test('Harmony: signing out voids an open question at once, not after its requests', async () => {
  let answer
  const model = appModel(harness(), {backend: {logout: () => new Promise(r => { answer = r })}})
  const before = model.accountGeneration
  const leaving = model.signOut()
  assert.notEqual(model.accountGeneration, before)
  await settle()
  const during = model.accountGeneration
  answer(); await leaving
  assert.notEqual(model.accountGeneration, during, 'a question asked while signing out is void as well')
})

test('Harmony: the library and the viewer say a held capture is on the phone', async () => {
  const h = harness()
  const old = await h.capture(P1, legacy)
  const own = await h.capture(P1, stampOf(A))
  const model = appModel(h, {store: h.store, prefs: {viewedOldCaptures: async () => [old]}})
  await model.refresh()
  const word = id => model.statusOf?.(model.items.find(i => i.id === id))
  assert.equal(word(old), 'where.waiting')
  assert.notEqual(word(own), 'where.waiting')
  for (const page of ['/pages/Library.ets', '/pages/Viewer.ets']) assert.match(read(page), /AppModel\.shared\.statusOf\(/)
})

/**
 * One phone (dev-board#3091): the real AppModel, EvidenceStore, UploadQueue and Prefs; accounts sign in and out on it.
 * `receipts` is what the server has per account; it answers for the signed-in account only.
 */
function phone(options = {}) {
  const h = harness()
  const kept = new Map()
  h.mocks['@kit.ArkData'] = {preferences: {getPreferences: async () => ({get: async (k, d) => kept.get(k) ?? d, put: async (k, v) => { kept.set(k, v) }, flush: async () => {}})}}
  const {Prefs} = h.load(ETS + '/services/Prefs.ets')
  const prefs = new Prefs({})
  Object.assign(prefs, {clearOrganization: async () => {}, setSelectedProject: async () => {}, selectedProject: async () => P1})
  const now = {who: null, verified: false, online: true}
  const receipts = new Map(), asked = []
  const locator = {
    prefs, store: h.store, queue: h.queue,
    sessionStamp: async () => now.who === null ? {accountScope: null, captureSession: null} : {accountScope: now.verified ? now.who.scope : null, captureSession: now.who.session},
    uploadAccount: async () => {
      if (now.who === null) return null
      if (!now.verified && !now.online) throw new Error('offline')
      now.verified = true
      return now.who
    },
    rememberSignedIn: async () => { now.verified = true },
    backend: {logout: async () => { now.who = null; now.verified = false }},
  }
  h.queue.account = locator.uploadAccount
  h.queue.backend = {persistentCloudWritable: async () => true, mediaStatus: async ids => {
    const who = now.who
    asked.push(ids)
    if (options.beforeAnswer) await options.beforeAnswer()
    if (!now.online) throw new Error('offline')
    return ids.filter(id => receipts.get(who.scope)?.has(id)).map(id => ({clientMediaId: id, delivered: true, waitingSeconds: 0}))
  }}
  const model = appModel(h, locator)
  model.startHeartbeat = () => {}
  const signIn = async who => { now.who = who; await model.didLogin({id: 1, displayName: '', username: 'u'}) }
  const shoot = async project => {
    const id = await h.capture(project, await (async () => { const s = await locator.sessionStamp(); return {accountScope: s.accountScope, captureSession: s.accountScope === null ? s.captureSession : null} })())
    await model.refresh()
    return id
  }
  const media = () => [...h.files].filter(([p]) => p.startsWith('/root/media/')).sort()
  return {...h, model, locator, now, prefs, receipts, asked, signIn, shoot, media, ids: () => model.items.map(i => i.id).sort()}
}
const SECRET = {deviceId: 'mac', key: '9', name: '甲的秘密项目'}

test('Harmony library: A → B → A shows B only a number; A gets every capture back and the unsent one goes', async () => {
  const p = phone()
  await p.signIn(A)
  const a = [await p.shoot(SECRET), await p.shoot(SECRET)]
  const before = p.media()
  await p.model.signOut()
  assert.deepEqual(p.model.items, [], 'nothing is left in memory')
  await p.signIn(B)
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.otherAccount], [[], 2])
  assert.doesNotMatch(JSON.stringify([p.model.items, p.model.hiddenCaptures]), /秘密/)
  const b = await p.shoot(P1)
  assert.deepEqual(p.ids(), [b])
  const plan = await p.model.retryPlan()
  assert.deepEqual([plan.projects.some(x => x.name === SECRET.name), plan.skippedOtherAccount], [false, 0])
  await p.queue.kick()
  assert.deepEqual(p.sent, [b])
  await p.model.signOut(); await p.signIn({...A, session: 'fp-a-again'})
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.otherAccount], [a.slice().sort(), 1])
  await p.queue.kick()
  assert.deepEqual(p.sent.slice(1), a)
  for (const [path, bytes] of before) assert.equal(p.files.get(path), bytes)
})

test('Harmony library: a sign-out while the phone is being read drops that answer', async () => {
  const p = phone()
  await p.signIn(A); await p.shoot(SECRET)
  const read = p.store.loadAllAccounts.bind(p.store)
  let go
  p.store.loadAllAccounts = async () => { const all = await read(); await new Promise(r => { go = r }); return all }
  const late = p.model.refresh()
  await settle()
  p.store.loadAllAccounts = read
  const release = go
  await p.model.signOut(); await p.signIn(B)
  release(); await late
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.otherAccount], [[], 1])
})

test('Harmony library: offline with the account not verified yet, captures of this session show and the rest are counted', async () => {
  const p = phone()
  await p.signIn(A); await p.shoot(SECRET)
  await p.model.signOut()
  Object.assign(p.now, {who: B, verified: false, online: false}) // restored session, no network
  const mine = await p.shoot(P1)
  assert.equal(await p.model.verifyAccount(), false)
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.verifying, p.model.hiddenCaptures.otherAccount], [[mine], 1, 0])
  p.now.online = true
  assert.equal(await p.model.verifyAccount(), true)
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.verifying, p.model.hiddenCaptures.otherAccount], [[mine], 0, 1])
  await settle()
  assert.equal(p.row(mine).accountScope, B.scope, 'written down before the session ends')
})

test('Harmony library: one account only, upgraded, opened offline: the old captures are announced, never blank', async () => {
  const p = phone()
  const old = [await p.capture(SECRET, legacy), await p.capture(SECRET, legacy)]
  Object.assign(p.now, {who: A, verified: false, online: false})
  await p.model.verifyAccount()
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.verifying], [[], 2])
  p.now.verified = true
  await p.model.refresh()
  assert.deepEqual(p.model.hiddenCaptures.unrecorded.slice().sort(), old.slice().sort())
})

test('Harmony library: old captures show after confirming, only those, only to that account, and get no owner', async () => {
  const p = phone()
  const first = await p.capture(SECRET, legacy)
  await p.signIn(A)
  const batch = p.model.hiddenCaptures
  const second = await p.capture(SECRET, legacy)
  await p.model.viewUnrecorded(batch)
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.unrecorded], [[first], [second]])
  assert.equal(p.row(first).accountScope, undefined)
  await p.model.signOut(); await p.signIn(B)
  await p.model.viewUnrecorded(batch)
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.unrecorded.length], [[], 2])
  await p.model.signOut(); await p.signIn(A)
  assert.deepEqual(p.ids(), [first])
})

test('Harmony library: after viewing, the page goes to a project the old captures are in; the queue offers no viewing', async () => {
  const p = phone()
  const {projectShowing, itemsIn, UNKNOWN_PROJECT} = p.load(ETS + '/model/LibraryGrouping.ets')
  const named = await p.capture(SECRET, legacy), unfiled = await p.capture(null, legacy), here = await p.capture(P1, legacy)
  await p.signIn(A)
  const showing = (...ids) => projectShowing(ids, p.model.items, 'mac:7', P1)
  assert.equal(showing(named, unfiled, here), null, 'nothing to go to before the user agreed')
  await p.model.viewUnrecorded(p.model.hiddenCaptures)
  assert.equal(showing(named), 'mac:9')
  assert.deepEqual(itemsIn(p.model.items, 'mac:9', P1).map(i => i.id), [named])
  assert.equal(showing(named, unfiled), UNKNOWN_PROJECT, 'the newest')
  assert.equal(showing(named, unfiled, here), 'mac:7', 'stays where some are already on the page')
  assert.match(read('/pages/Library.ets'), /onView: \(batch: HiddenCaptures\): void => this\.viewOld\(batch\)/)
  assert.doesNotMatch(read('/pages/Queue.ets'), /onView/)
})

test('Harmony library: the server recognises old captures of the asking account only, once per run', async () => {
  const p = phone()
  const mine = await p.capture(P1, legacy), theirs = await p.capture(P1, legacy)
  for (const id of [mine, theirs]) await p.store.updateState(id, 'uploaded', 1, null)
  p.receipts.set(A.scope, new Set([mine])); p.receipts.set(B.scope, new Set([theirs]))
  await p.signIn(A)
  await p.queue.checkDelivered(); await p.queue.checkDelivered(); await p.model.refresh()
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.unrecorded, p.asked.length], [[mine], [theirs], 1])
  assert.equal(p.row(theirs).accountScope, undefined, 'a missing receipt says nothing')
})

test('Harmony library: a receipt that arrives after the account changed is dropped', async () => {
  let p
  p = phone({beforeAnswer: async () => { p.now.who = B }})
  const old = await p.capture(P1, legacy)
  await p.store.updateState(old, 'uploaded', 1, null)
  p.receipts.set(A.scope, new Set([old]))
  await p.signIn(A)
  assert.equal((await p.queue.checkDelivered()).size, 0)
  assert.deepEqual([p.row(old).accountScope, p.row(old).state], [undefined, 'uploaded'])
})

test('Harmony library: a deleted account leaves its captures on the phone, counted', async () => {
  const p = phone()
  await p.signIn(A); await p.shoot(SECRET)
  const before = p.media()
  await p.model.signOut()
  await p.signIn({scope: 'https://addin.aiworkdeck.com:user:99', session: 'fp-new'}) // the same person, a new account
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.otherAccount], [[], 1])
  assert.deepEqual(p.media(), before)
})

// dev-board#3091: a copy before the account is deleted.
async function copies(count) {
  const h = harness()
  const asked = {album: [], files: []}
  const answer = {album: uris => uris.map((_, i) => 'file://album/' + asked.album.length + '-' + i), files: names => names.map(n => 'file://docs/' + n)}
  h.mocks['@kit.MediaLibraryKit'] = {photoAccessHelper: {PhotoType: {IMAGE: 1, VIDEO: 2}, getPhotoAccessHelper: () => ({
    showAssetsCreationDialog: async uris => { asked.album.push(uris); return answer.album(uris) }})}}
  const kit = h.mocks['@kit.CoreFileKit']
  kit.fileUri = {getUriFromPath: p => 'file://app' + p}
  kit.picker = {DocumentSaveOptions: class {}, DocumentViewPicker: class { async save(o) { asked.files.push(o.newFileNames); return answer.files(o.newFileNames) } }}
  h.mocks['./ServiceLocator'] = {ServiceLocator: {store: h.store, ctx: {}}}
  const album = h.load(ETS + '/services/AlbumSaver.ets')
  h.state.stamp = {accountScope: A.scope, captureSession: A.session}
  const ids = []
  for (let i = 0; i < count; i++) ids.push(await h.capture(P1, h.state.stamp))
  h.files.set('/tmp/audio', 'sound')
  const audio = (await h.store.save('audio', '/tmp/audio', Date.UTC(2026, 11, 2), null, P1)).id
  const items = () => h.store.loadAllAccounts()
  const left = async () => album.uncopied(await items()).map(i => i.id).sort()
  return {...h, asked, answer, ids, audio, items, left, save: async (same = () => true) => new album.AlbumSaver().saveCopies(await items(), same)}
}

test('a copy before deleting: refused or failed ones stay missing, only those are asked again', async () => {
  const h = await copies(3)
  const originals = (await h.items()).map(i => [i.localPath, h.files.get(i.localPath)])
  h.answer.album = uris => uris.map((_, i) => i === 1 ? '-203' : 'file://album/' + i)
  h.answer.files = () => []
  await h.save()
  assert.equal((await h.left()).length, 2)
  assert.ok((await h.left()).includes(h.audio), 'a cancelled recording is not saved')
  assert.equal(h.files.has('-203'), false)

  h.answer.album = uris => uris.map((_, i) => 'file://album/again-' + i)
  h.answer.files = names => names.map(n => 'file://docs/' + n)
  await h.save()
  assert.equal(h.asked.album[1].length, 1, 'only what is missing')
  assert.deepEqual(await h.left(), [])
  assert.equal(h.files.get('file://docs/x.jpg'), 'sound')
  for (const [path, bytes] of originals) assert.equal(h.files.get(path), bytes, 'originals are only read')
})

test('a copy before deleting: a refused batch does not stop the next, at most 100 at a time', async () => {
  const h = await copies(101)
  h.answer.album = uris => uris.length === 100 ? [] : ['file://album/last']
  await h.save()
  assert.deepEqual(h.asked.album.map(b => b.length), [100, 1])
  assert.equal((await h.left()).length, 100)
})

test('a copy before deleting stops when the account changes', async () => {
  const h = await copies(3)
  let checks = 0
  await h.save(() => ++checks <= 2)
  assert.equal((await h.left()).length, 3)
  assert.equal(h.asked.files.length, 0)
})

test('Harmony: a refusal left over from the previous account does not sign the new one out (heartbeat, desktop check)', async () => {
  const p = phone()
  await p.signIn(A); await p.model.signOut(); await p.signIn(B)
  const {Unauthorized} = p.mocks['../model/Envelope']
  p.locator.backend.hasSession = async () => p.now.who !== null
  p.locator.backend.myProjects = async () => { throw new Unauthorized() }
  p.queue.unauthorized = true
  await p.model.beat()
  assert.equal(p.now.who, B)
  assert.equal(p.model.route, 'home')
  // B's own: the session is gone by the time the refusal is seen.
  p.locator.backend.myProjects = async () => { p.now.who = null; throw new Unauthorized() }
  await p.model.beat()
  assert.equal(p.model.route, 'login')
})

test('Harmony: an upload the account change interrupted waits, is no failure and signs nobody out', async () => {
  const p = phone()
  await p.signIn(A)
  const id = await p.shoot(P1)
  p.queue.uploader.upload = async () => { throw new p.account.UploadAccountChanged() }
  await p.queue.kick()
  assert.equal(p.row(id).state, 'waiting')
  assert.equal(p.queue.consumeUnauthorized(), false)
})

test('Harmony: deleting a selection made before the account changed deletes nothing of the other account', async () => {
  const p = phone()
  await p.signIn(A)
  const a = await p.shoot(SECRET)
  await p.model.signOut(); await p.signIn(B)
  const b = await p.shoot(P1)
  const cleared = []
  p.prefs.removeOrganizationResults = async ids => { cleared.push(...ids) }
  await p.model.remove([a, b])
  assert.ok(p.files.has('/root/manifest/' + a + '.json'))
  assert.equal(p.media().length, 1, 'the other account\'s photo is still there')
  assert.deepEqual(cleared, [b])
  assert.deepEqual([p.ids(), p.model.hiddenCaptures.otherAccount], [[], 1])
  assert.match(read('/pages/Library.ets'), /AppModel\.shared\.remove\(ids\)/)
  assert.doesNotMatch(read('/pages/Library.ets'), /store\.remove\(/)
})

test('Harmony: a recording or a video being saved holds back sign-out and account deletion, everywhere they are offered', async () => {
  const p = phone()
  await p.signIn(A)
  assert.equal(p.model.isCapturing(), false)
  p.recorder.isActive = true
  assert.equal(p.model.isCapturing(), true)
  p.recorder.isActive = false; p.model.savingVideos = 1
  assert.equal(p.model.isCapturing(), true)
  p.model.savingVideos = 0
  const shown = []
  const {stopRecordingFirst} = page('/pages/Feedback.ets', {'../AppModel': {AppModel: {shared: p.model}}, '../design/L10n': {tr: k => k}, '../model/Envelope': {}})
  const ui = {showAlertDialog: o => shown.push(o.message)}
  assert.equal(stopRecordingFirst(ui), false)
  p.recorder.isActive = true
  assert.equal(stopRecordingFirst(ui), true)
  assert.deepEqual(shown, ['settings.stopRecordingFirst'])
  for (const file of ['/pages/Settings.ets', '/pages/ProjectPicker.ets']) {
    const text = read(file)
    for (const call of text.matchAll(/AppModel\.shared\.(signOut|deleteAccount)\(\)/g))
      assert.match(text.slice(0, call.index).trimEnd().split('\n').pop(), /if \(stopRecordingFirst\(this\.getUIContext\(\)\)\) return/, file)
  }
})

test('Harmony: the recorder counts as active from the first tap until the file is saved', () => {
  const {RecorderService} = page('/services/RecorderService.ets', {'./RecordingState': {RecordingState: class { isRecording = false }}})
  const recorder = new RecorderService()
  assert.equal(recorder.isActive, false)
  recorder.busy = true
  assert.equal(recorder.isActive, true)
  recorder.busy = false; recorder.state.isRecording = true
  assert.equal(recorder.isActive, true)
})

function page(file, mocks) {
  const code = ts.transpileModule(read(file), {compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022}}).outputText
  const exports = {}
  new Function('require', 'exports', code)(name => mocks[name] ?? {}, exports)
  return exports
}
