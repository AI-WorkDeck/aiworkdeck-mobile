// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#3091 follow-up: "please sign in again" for a request the previous account sent must not sign out whoever
// is signed in now. Real Backend, Uploader and UploadQueue code; the kits and the server are stand-ins.
import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {dirname, resolve} from 'node:path'
import {fileURLToPath} from 'node:url'
import ts from 'typescript'

const ETS = resolve(dirname(fileURLToPath(import.meta.url)), '../entry/src/main/ets')
const settle = async () => { for (let i = 0; i < 20; i++) await new Promise(r => setImmediate(r)) }

function load(file, mocks) {
  const code = ts.transpileModule(readFileSync(ETS + file, 'utf8'),
    {compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022}}).outputText
  const exports = {}
  new Function('require', 'exports', code)(name => mocks[name] ?? {}, exports)
  return exports
}

function phone() {
  const session = {id: 'A', current: async () => session.id, clear: async () => { session.id = null }, save: async v => { session.id = v }}
  class ApiError extends Error { constructor(code, message) { super(message); this.code = code } }
  class Unauthorized extends Error {}
  class UploadAccountChanged extends Error {}
  const wire = [], tasks = []
  let removed = 0
  const beforeCreate = {run: () => {}}
  const mocks = {
    contract: {ContractCapabilities: {}},
    '@kit.NetworkKit': {http: {RequestMethod: {GET: 'GET', POST: 'POST', PUT: 'PUT', DELETE: 'DELETE'}, HttpDataType: {STRING: 'STRING'},
      createHttp: () => ({destroy() {}, request: (url, options) => new Promise(answer => {
        wire.push({url, sent: options.header['X-Session-Id'], answer: body => answer({responseCode: 200, result: JSON.stringify(body)})})
      })})}},
    '@kit.BasicServicesKit': {request: {agent: {Action: {UPLOAD: 0}, Mode: {BACKGROUND: 0}, remove: async () => { removed++ },
      create: async (_ctx, config) => {
        const on = {}
        const task = {tid: 't' + tasks.length, sent: config.headers['X-Session-Id'], on: (name, f) => { on[name] = f }, start: async () => {},
          answer: body => { on.response({statusCode: 200}); on.completed({sizes: [1], processed: 1, extras: {body: JSON.stringify(body)}}) }}
        tasks.push(task)
        return task
      }}}},
    '@kit.CoreFileKit': {fileIo: {accessSync: () => true, unlinkSync() { assert.fail('a file was removed') }}},
    '@kit.ArkTS': {JSON, util: {generateRandomUUID: () => 'uuid'}},
    '@kit.PerformanceAnalysisKit': {hilog: {info() {}, warn() {}, error() {}}},
    '../design/L10n': {tr: key => key},
    '../model/AccountRegion': {baseUrlOf: r => 'https://' + r + '.invalid', currentAppLanguage: () => 'en', billingAvailableIn: () => true, currencyOf: () => 'CNY'},
    '../model/Capture': {MediaKind: {photo: 'photo', video: 'video', audio: 'audio'}, MediaKindOps: {ext: () => 'jpg', mediaType: () => 'image'}},
    '../model/Envelope': {ApiError, Unauthorized, checkEnvelope: o => { if (o.code === 4010) throw new Unauthorized(); if (typeof o.code === 'number' && o.code !== 0) throw new ApiError(o.code, 'x') }},
    '../model/UploadAccount': {UploadAccountChanged, ownsCapture: () => true},
    './CloudEpoch': {requiresCloudEpoch: () => false, cloudEpoch: async () => { beforeCreate.run(); return null }, cloudAccountChanged: async () => {}},
    './Prefs': {Prefs: {organizationScope: (_o, s) => 'fp-' + s}},
    './ApiTypes': {asRecord: v => v && typeof v === 'object' && !Array.isArray(v) ? v : null, decodeMediaUsage: v => v, decodeCatalog: v => v,
      decodeLoginResult: d => d, decodeUploadResult: (_b, id) => ({code: 0, id: 1, clientMediaId: id, delivered: false})},
  }
  const {Backend} = load('/services/Backend.ets', mocks)
  const {Uploader} = load('/services/Uploader.ets', mocks)
  const prefs = {deviceId: async () => 'dev', verifiedAccount: async () => 'scope', organizeCaptures: () => false}
  const uploader = new Uploader({cacheDir: '/cache'}, () => 'cn', session, prefs, async () => 'ok')
  const item = {localPath: '/root/media/a.jpg', kind: 'photo', manifest: {clientMediaId: 'a', capturedAt: 'now'}}
  const upload = () => uploader.upload(item, {key: '7'}, 'a.jpg', () => {}).then(() => null, e => e)
  return {session, wire, tasks, upload, beforeCreate, backend: new Backend(() => 'cn', session), Unauthorized, UploadAccountChanged}
}
const EXPIRED = {code: 4010, message: 'unauthorized'}

test('Harmony: a late refusal of the previous account\'s request leaves the new sign-in alone', async () => {
  const calls = {
    usage: b => b.mediaUsage(), catalog: b => b.myProjects(), scratch: b => b.defaultProject(),
    consent: b => b.cloudConsent('A'), files: b => b.fileRequest('/api/mobile/files', null, 'A'),
    assistant: b => b.personalRequest('assistant', 'GET', null, 'A'),
  }
  for (const [name, call] of Object.entries(calls)) {
    const p = phone()
    const answer = call(p.backend).then(() => null, e => e)
    await settle()
    assert.equal(p.wire[0]?.sent, 'A', name)
    p.session.id = 'B'
    p.wire[0].answer(EXPIRED)
    assert.ok(await answer instanceof p.Unauthorized, name)
    assert.equal(p.session.id, 'B', name)
  }
})

test('Harmony: the account\'s own refusal still ends its session', async () => {
  const p = phone()
  const answer = p.backend.mediaUsage().then(() => null, e => e)
  await settle()
  p.wire[0].answer(EXPIRED)
  assert.ok(await answer instanceof p.Unauthorized)
  assert.equal(p.session.id, null)
})

test('Harmony: a late refusal of the previous account\'s upload leaves the new sign-in alone and is not a failure', async () => {
  const p = phone()
  const answer = p.upload()
  await settle()
  assert.equal(p.tasks[0]?.sent, 'A')
  p.session.id = 'B'
  p.tasks[0].answer(EXPIRED)
  assert.ok(await answer instanceof p.UploadAccountChanged)
  assert.equal(p.session.id, 'B')
})

test('Harmony: the account\'s own upload refusal still ends its session', async () => {
  const p = phone()
  const answer = p.upload()
  await settle()
  p.tasks[0].answer(EXPIRED)
  assert.ok(await answer instanceof p.Unauthorized)
  assert.equal(p.session.id, null)
})

test('Harmony: an account that changes while an upload is prepared is not a sign-out either', async () => {
  const p = phone()
  p.beforeCreate.run = () => { p.session.id = 'B' }
  assert.ok(await p.upload() instanceof p.UploadAccountChanged)
  assert.equal(p.tasks.length, 0)
  assert.equal(p.session.id, 'B')
})
