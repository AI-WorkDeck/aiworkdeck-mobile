import { test } from 'node:test'
import assert from 'node:assert/strict'
import { enqueueCapture, listItems, processQueue, recoverOnLaunch, retryPlan, retryWith } from '../miniprogram/utils/queue.ts'

// dev-board#484: the cloud is asked before each file is sent. A project that uses local AI only gets no file at all,
// and the capture stays on the phone until the user retries it.
let storage: Record<string, any> = {}
let uploads: any[] = []
let permits: any[] = []
let removed: string[] = []
/** What the server says for a project key: a whole HTTP response. */
let answer: (projectKey: string) => { statusCode: number; data: unknown }
;(globalThis as any).wx = {
  getStorageSync: (key: string) => structuredClone(storage[key]),
  setStorageSync: (key: string, value: any) => { storage[key] = structuredClone(value) },
  removeStorageSync: (key: string) => { delete storage[key] },
  getFileSystemManager: () => ({
    saveFile: (o: any) => o.success({ savedFilePath: '/saved/' + o.tempFilePath }),
    removeSavedFile: (o: any) => removed.push(o.filePath), unlink: (o: any) => removed.push(o.filePath),
  }),
  showModal() {}, showToast() {}, reLaunch() {}, navigateTo() {},
  uploadFile: (o: any) => { uploads.push(o); o.success({ statusCode: 200, data: JSON.stringify({ code: 0 }) }); return {} },
  request: (o: any) => {
    if (o.url.endsWith('/media/permits')) { permits.push(o); o.success(answer(o.data.projectKey)); return }
    if (o.url.endsWith('/auth/me')) { o.success({ statusCode: 200, data: { code: 0, data: { id: 71 } } }); return }
    if (o.url.endsWith('/billing/cloud-state')) { o.success({ statusCode: 404, data: {} }); return }
    o.success({ statusCode: 200, data: {} })
  },
}
const allowed = { statusCode: 200, data: { code: 0, permit: 'synthetic-permit' } }
const refusal = (kind: string) => ({ statusCode: 200, data: { code: 1, kind, message: 'synthetic reason ' + kind } })
const project = (key: string) => ({ deviceId: 'synthetic-desktop', key, name: '合成项目 ' + key, deviceName: null }) as any
const settle = async () => { for (let i = 0; i < 10; i++) await new Promise(r => setTimeout(r, 10)) }
function reset() {
  storage = { 'awd.session': 'synthetic-session', 'awd.user': { id: 71 } }; uploads = []; permits = []; removed = []
  answer = () => allowed
}

test('the permit asked for this project goes out with the file', async () => {
  reset()
  enqueueCapture('a.m4a', 'audio', project('7'))
  await settle()
  assert.deepEqual(permits.map(p => p.data), [{ deviceId: 'synthetic-desktop', projectKey: '7', mediaType: 'audio' }])
  assert.equal(uploads.length, 1)
  assert.equal(uploads[0].header['X-Upload-Permit'], 'synthetic-permit')
  assert.equal(listItems()[0].state, 'uploaded')
})

for (const kind of ['UPLOAD_RESTRICTED', 'UPLOAD_POLICY_UNKNOWN']) {
  test(`${kind}: nothing is sent, the capture stays, and only the user's retry asks again`, async () => {
    reset()
    answer = key => key === 'closed' ? refusal(kind) : allowed
    enqueueCapture('closed.m4a', 'audio', project('closed'))
    enqueueCapture('open.jpg', 'image', project('open'))
    await settle()
    assert.deepEqual(uploads.map(u => u.formData.projectKey), ['open'], 'the capture behind it still goes')
    const closed = () => listItems().find(it => it.projectKey === 'closed')!
    assert.equal(closed().state, 'failed')
    assert.equal(closed().errorMessage, 'synthetic reason ' + kind)
    assert.deepEqual(removed.filter(p => p.includes('closed')), [], 'the recording is kept')

    const asked = permits.length
    // The first automatic retry comes after 5 seconds.
    await new Promise(r => setTimeout(r, 5600))
    processQueue(); recoverOnLaunch(); await settle()
    assert.equal(permits.length, asked, 'no automatic retry, also after a restart')

    answer = () => allowed
    retryWith((await retryPlan([closed().clientMediaId]))!, true)
    await settle()
    assert.equal(permits.length, asked + 1)
    assert.equal(closed().state, 'uploaded')
  })
}

test('a server without permits (HTTP 404) gets the file as before', async () => {
  reset()
  answer = () => ({ statusCode: 404, data: {} })
  enqueueCapture('a.jpg', 'image', project('7'))
  await settle()
  assert.equal(uploads.length, 1)
  assert.equal(uploads[0].header['X-Upload-Permit'], undefined)
})

for (const [name, reply] of [
  ['a server error', { statusCode: 500, data: {} }],
  ['an answer without a permit', { statusCode: 200, data: { code: 0 } }],
] as const) {
  test(`${name} is not a yes: nothing is sent, and it is retried automatically`, async () => {
    reset()
    answer = () => reply
    enqueueCapture('a.jpg', 'image', project('7'))
    await settle()
    assert.equal(uploads.length, 0)
    assert.equal(listItems()[0].state, 'failed')
    answer = () => allowed
    await new Promise(r => setTimeout(r, 5600))
    assert.equal(uploads.length, 1)
  })
}
