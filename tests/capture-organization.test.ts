// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { test, afterEach } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { captureOrganizationEnabled, setCaptureOrganizationEnabled, setSession, uploadMedia, captureOrganizationCaption, captureOrganizationNotice } from '../miniprogram/utils/api.ts'
// @ts-ignore ArkTS decoder is loaded by the project test loader.
import { decodeUploadResult, organizationNotice, organizationCaptionKey } from '../harmony/entry/src/main/ets/services/ApiTypes.ets'

const previous = (globalThis as any).wx
let consentCalls: string[] = []
let consentReply = (_method: string): any => ({ statusCode: 404, data: { code: 1 } }) // a server without the question
afterEach(() => { (globalThis as any).wx = previous; consentCalls = []; consentReply = () => ({ statusCode: 404, data: { code: 1 } }) })
function fixture(body: unknown = { code: 0, id: 1, clientMediaId: 'synthetic', delivered: false }) {
  const storage = new Map<string, unknown>([['awd.session', 'synthetic-session-a'], ['awd.user', { id: 71 }]])
  const requests: any[] = []
  ;(globalThis as any).wx = {
    getStorageSync: (key: string) => storage.get(key),
    setStorageSync: (key: string, value: unknown) => storage.set(key, value),
    removeStorageSync: (key: string) => storage.delete(key),
    getFileSystemManager: () => ({ unlink: () => {} }),
    request: (options: any) => { if(options.url.endsWith('/media/permits')) { options.success({ statusCode: 200, data: { code: 0, permit: 'synthetic-permit' } }); return } if(options.url.endsWith('/ai-consent')) { consentCalls.push(options.method); options.success(consentReply(options.method)); return } if(options.url.endsWith('/auth/me')) {options.success({statusCode:200,data:{code:0,data:{id:71}}});return} assert.ok(options.url.endsWith('/billing/cloud-state')); options.success({statusCode:404,data:{}}) },
    uploadFile: (options: any) => {
      requests.push(options)
      queueMicrotask(() => options.success({ statusCode: 200, data: JSON.stringify(body) }))
      return { onProgressUpdate: () => {} }
    },
  }
  return { storage, requests }
}
const capture = { filePath: '/synthetic/original.m4a', deviceId: 'desktop-a', projectKey: 'project-a', clientMediaId: 'synthetic', fileName: 'original.m4a', mediaType: 'audio' as const, capturedAt: '2026-10-30T10:00:00+08:00' }

test('default-off sends no consent, enabling sends consent for audio without altering original identity', async () => {
  const { requests } = fixture()
  assert.equal(captureOrganizationEnabled(), false)
  assert.equal(await uploadMedia(capture), undefined)
  assert.equal(requests[0].formData.organize, 'false')
  setCaptureOrganizationEnabled(true)
  assert.equal(captureOrganizationEnabled(), true)
  const result = await uploadMedia(capture)
  assert.deepEqual(result, { state: 'unknown' }) // Old server cannot masquerade as success.
  assert.equal(requests[1].formData.organize, 'true')
  assert.equal(requests[1].filePath, capture.filePath)
  assert.equal(requests[1].formData.fileName, capture.fileName)
  assert.equal(requests[1].formData.clientMediaId, capture.clientMediaId)
  assert.ok(requests[1].timeout >= 90000)
})

test('changing session or account cannot inherit capture AI consent', () => {
  const { storage } = fixture()
  setCaptureOrganizationEnabled(true)
  storage.set('awd.user', { id: 72 })
  assert.equal(captureOrganizationEnabled(), false)
  storage.set('awd.user', { id: 71 })
  assert.equal(captureOrganizationEnabled(), true)
  setSession('synthetic-session-b')
  assert.equal(captureOrganizationEnabled(), false)
  setCaptureOrganizationEnabled(true)
  setSession(null)
  assert.equal(captureOrganizationEnabled(), false)
})

test('ready result preserves archived name while failed pre-read remains a successful original upload', async () => {
  const organization = { state: 'ready', originalName: 'original.m4a', fileName: 'Interview.m4a', archiveName: 'Interview-uuid.m4a', tags: ['Interview'] }
  fixture({ code: 0, organization })
  setCaptureOrganizationEnabled(true)
  assert.deepEqual(await uploadMedia(capture), organization)
  fixture({ code: 0, organization: { state: 'failed', originalName: 'original.m4a', fileName: 'original.m4a', tags: [] } })
  setCaptureOrganizationEnabled(true)
  const failed = await uploadMedia(capture)
  assert.equal(failed?.state, 'failed')
  assert.notEqual(captureOrganizationCaption(failed!), captureOrganizationCaption(organization))
})

test('Harmony decodes optional organization without breaking old upload replies', () => {
  assert.equal(decodeUploadResult({ code: 0 }, 'synthetic').organization, undefined)
  const organization = { state: 'ready', fileName: 'License.jpg', archiveName: 'License-uuid.jpg', tags: ['License'], fields: { subject: 'Synthetic company' } }
  const actual = decodeUploadResult({ code: 0, organization }, 'synthetic').organization
  assert.equal(actual.archiveName, organization.archiveName)
  assert.deepEqual(actual.tags, ['License'])
})

// dev-board#2377: a refusal under the zero-retention default model carries organization.notice; clients show it as is.
const NOTICE = 'Photo sorting is off because the Default Model keeps no data. Choose another model in Settings.'
test('mini program shows organization.notice for a failed result and keeps the generic text otherwise', async () => {
  fixture({ code: 0, organization: { state: 'failed', originalName: 'original.m4a', tags: [], notice: NOTICE } })
  setCaptureOrganizationEnabled(true)
  const refused = await uploadMedia(capture)
  assert.equal(refused?.notice, NOTICE)
  assert.equal(captureOrganizationCaption(refused!), NOTICE)
  const generic = captureOrganizationCaption({ state: 'failed', tags: [] })
  assert.notEqual(generic, NOTICE)
  assert.equal(captureOrganizationCaption({ state: 'failed', tags: [], notice: '  ' }), generic)
  assert.notEqual(captureOrganizationCaption({ state: 'ready', tags: [], notice: NOTICE }), NOTICE)
  assert.notEqual(captureOrganizationCaption({ state: 'unknown', tags: [], notice: NOTICE }), NOTICE)
  // The queue puts the notice on its own line, never into the one-line name slot.
  assert.equal(captureOrganizationNotice(refused!), NOTICE)
  assert.equal(captureOrganizationNotice({ state: 'unknown', tags: [], notice: NOTICE }), '')
  assert.equal(captureOrganizationNotice({ state: 'failed', tags: [] }), '')
})

test('Harmony decodes organization.notice and uses it only in place of notApplied', () => {
  const refused = decodeUploadResult({ code: 0, organization: { state: 'failed', tags: [], notice: NOTICE } }, 'synthetic').organization
  assert.equal(organizationNotice(refused), NOTICE)
  const old = decodeUploadResult({ code: 0, organization: { state: 'failed', tags: [] } }, 'synthetic').organization
  assert.equal(old.notice, undefined)
  assert.equal(organizationNotice(old), undefined)
  assert.equal(organizationCaptionKey(old), 'notApplied')
  assert.equal(organizationNotice({ state: 'ready', tags: [], notice: NOTICE }), undefined)
  assert.equal(organizationNotice({ state: 'unknown', tags: [], notice: NOTICE }), undefined)
})

const idOf = (url: string) => url.match(/id=(\d+)/)?.[1]
const consent = (state: string, answer: string) => ({ statusCode: 200, data: { code: 0, data: { state, answer } } })

test('without the consent the capture is uploaded as usual, only not sorted, and the queue says why', async () => {
  for (const state of ['ask', 'blocked']) {
    const { requests } = fixture()
    consentReply = () => consent(state, state === 'ask' ? '' : 'no')
    setCaptureOrganizationEnabled(true)
    const result = await uploadMedia(capture)
    assert.equal(requests.length, 1)
    assert.equal(requests[0].formData.organize, 'false')
    assert.equal(requests[0].filePath, capture.filePath)
    assert.equal(captureOrganizationCaption(result!), captureOrganizationNotice(result!))
    assert.notEqual(captureOrganizationNotice(result!), '')
  }
})

test('with the consent the capture is sorted; with sorting off nothing is asked', async () => {
  const { requests } = fixture()
  consentReply = () => consent('ok', 'yes')
  await uploadMedia(capture)
  assert.deepEqual(consentCalls, [])
  setCaptureOrganizationEnabled(true)
  await uploadMedia(capture)
  assert.equal(requests[1].formData.organize, 'true')
})

test('an unreachable consent check fails the upload like any other network error: the queue tries again', async () => {
  const { requests } = fixture()
  consentReply = () => ({ statusCode: 503, data: {} })
  setCaptureOrganizationEnabled(true)
  await assert.rejects(uploadMedia(capture))
  assert.equal(requests.length, 0)
})

test('a queued capture is not sent for the next account with the consent of the previous one', async () => {
  const { requests, storage } = fixture()
  setCaptureOrganizationEnabled(true)
  consentReply = () => { storage.set('awd.session', 'synthetic-session-b'); return consent('ok', 'yes') }
  await assert.rejects(uploadMedia(capture))
  assert.equal(requests.length, 0)
})

test('a finished capture asks once per run: not with sorting off, not over the next recording, again after a new sign-in', async () => {
  const { askCloudConsentAfterCapture, claimCloudConsent } = await import('../miniprogram/utils/cloud-consent.ts')
  const { storage } = fixture()
  const opened: string[] = []
  let recording = false
  const finished = () => askCloudConsentAfterCapture(() => !recording)
  ;(globalThis as any).wx.navigateTo = (o: any) => { opened.push(o.url); const finish = claimCloudConsent(idOf(o.url)); queueMicrotask(() => finish(false)) }
  consentReply = () => consent('ask', '')
  await finished()
  assert.equal(opened.length, 0, 'sorting is off')
  setCaptureOrganizationEnabled(true)
  consentReply = () => { recording = true; return consent('ask', '') }
  await finished()
  assert.equal(opened.length, 0, 'the next recording started while the server was asked')
  recording = false
  consentReply = () => consent('ask', '')
  await Promise.all([finished(), finished()])
  assert.equal(opened.length, 1, 'two photos in a row, one question')
  assert.match(opened[0], /mode=ask/)
  await finished()
  assert.equal(opened.length, 1, 'closed without an answer: not again in this run')
  const show = (globalThis as any).wx.navigateTo
  storage.set('awd.session', 'synthetic-session-e')
  setCaptureOrganizationEnabled(true)
  ;(globalThis as any).wx.navigateTo = (o: any) => o.fail()
  await finished()
  ;(globalThis as any).wx.navigateTo = show
  await finished()
  assert.equal(opened.length, 2, 'the page could not open the first time: asked after the next capture')
  storage.set('awd.session', 'synthetic-session-d')
  setCaptureOrganizationEnabled(true)
  await finished()
  assert.equal(opened.length, 3)
})

test('the question comes with a finished capture, not with opening the app', () => {
  const page = readFileSync(new URL('../miniprogram/pages/index/index.ts', import.meta.url), 'utf8')
  const show = page.slice(page.indexOf('  onShow() {'), page.indexOf('  onHide() {'))
  assert.doesNotMatch(show, /captureFinished|askCloudConsent/)
  assert.match(page, /const finished = this\.data\.recording && lastEnqueuedAt\(\) >= recordingSince/, 'a recording that produced nothing is no capture')
  assert.equal(page.match(/ {4}recordingSince = Date\.now\(\)/g)!.length, 2, 'video and audio')
  assert.match(page, /^let recordingSince = 0$/m, 'kept when the page is built again during a recording')
  assert.ok(page.match(/this\.captureFinished\(\)/g)!.length >= 4, 'photo, recording, system camera photo and video')
  assert.equal(page.match(/askCloudConsentAfterCapture\(/g)!.length, 1)
})

test('a late save on a page that was left answers only its own question', async () => {
  const { openCloudConsent, claimCloudConsent } = await import('../miniprogram/utils/cloud-consent.ts')
  fixture()
  const urls: string[] = []
  ;(globalThis as any).wx.navigateTo = (o: any) => { urls.push(o.url) }
  const first = openCloudConsent('ask'), second = openCloudConsent('blocked') // both before a page has loaded
  const [finishFirst, finishSecond] = urls.map(url => claimCloudConsent(idOf(url)))
  finishFirst(false); finishSecond(true)
  assert.deepEqual(await Promise.all([first, second]), [false, true])
})
