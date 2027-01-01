import { test, mock, beforeEach } from 'node:test'
import assert from 'node:assert/strict'

// 「正在维护」（dev-board#3198）：503 + maintenance 对象才算；不登出、不计失败、只留一个探测，恢复后自己续传。
type Answer = { statusCode: number; data: any; header?: Record<string, string> } | 'offline'
let storage: Record<string, any> = {}
let calls: Array<{ url: string; method?: string; header?: any }> = []
let relaunched: string[] = []
let answer: (url: string) => Answer = () => ({ statusCode: 200, data: { code: 0 } })
let file = ''
const reply = (o: any, a: Answer) => a === 'offline' ? o.fail({ errMsg: 'fail' }) : o.success(a)
;(globalThis as any).wx = {
  getStorageSync: (key: string) => structuredClone(storage[key]),
  setStorageSync: (key: string, value: any) => { storage[key] = structuredClone(value) },
  removeStorageSync: (key: string) => { delete storage[key] },
  getFileSystemManager: () => ({
    saveFile: (o: any) => o.success({ savedFilePath: '/saved/' + o.tempFilePath }), removeSavedFile() {},
    readFile: (o: any) => o.success({ data: file }), getFileInfo: (o: any) => o.success({ size: file.length }),
  }),
  showModal() {}, showToast() {}, reLaunch: (o: any) => relaunched.push(o.url), navigateTo() {},
  request: (o: any) => { calls.push(o); reply(o, answer(o.url)) },
  uploadFile: (o: any) => {
    calls.push(o)
    const a = answer(o.url)
    reply(o, a === 'offline' ? a : { ...a, data: JSON.stringify(a.data) })
    return {}
  },
  downloadFile: (o: any) => {
    calls.push(o)
    const a = answer(o.url) as Exclude<Answer, 'offline'>
    let aborted = false
    file = JSON.stringify(a.data)
    setTimeout(() => aborted ? o.fail({}) : o.success({ statusCode: a.statusCode, tempFilePath: '/tmp/x' }), 0)
    return { abort() { aborted = true }, onProgressUpdate() {}, onHeadersReceived(fn: any) { fn({ header: a.header ?? {} }) } }
  },
}
const { ApiError, MaintenanceError, BASE_URL, readEnvelope, myProjects, persistentCloudWritable, downloadProjectContent, cloudBillingState, wxPhoneStart, WEB_BASE_URL, personalRequest, billingRecharge, cloudConsent, knownOr, captureOrganizationCaption } = await import('../miniprogram/utils/api.ts')
const { maintenanceOf, maintenanceLine, maintenanceText, observeAnswer, probeMaintenance, subscribeMaintenance } = await import('../miniprogram/utils/maintenance.ts')
const { listItems, processQueue, recoverOnLaunch, pollStatus, retryPlan, retryWith, holdOf, holdMessage } = await import('../miniprogram/utils/queue.ts')
const { autoResend } = await import('../miniprogram/utils/organizing.ts')
const { setLocalePreference, t } = await import('../miniprogram/utils/i18n.ts')

const down = (until: any = null, retry = '60'): Answer => ({ statusCode: 503, header: { 'retry-after': retry }, data: { code: 503, maintenance: { until }, message: 'x' } })
const probes = () => calls.filter(c => c.url.endsWith('/api/health/ready'))
const uploads = () => calls.filter(c => c.url.endsWith('/api/mobile/media'))
const flush = async () => { for (let i = 0; i < 60; i++) await Promise.resolve() }
const row = (id: string, extra = {}) => ({ clientMediaId: id, fileName: 'x.jpg', mediaType: 'image', filePath: '/f.jpg', saved: true,
  deviceId: 'mac', projectKey: '7', projectName: 'P', capturedAt: '2027-01-01T00:00:00Z', state: 'waiting', createdAt: 1,
  accountScope: BASE_URL + ':71', ...extra })
const healthy = (url: string): Answer => url.endsWith('/auth/me') ? { statusCode: 200, data: { code: 0, data: { id: 71 } } }
  : url.endsWith('/cloud-state') ? { statusCode: 404, data: {} } : { statusCode: 200, data: { code: 0 } }

beforeEach(() => {
  observeAnswer(BASE_URL, 200, {}); observeAnswer(WEB_BASE_URL, 200, {})
  storage = { 'awd.session': 'fake', 'awd.user': { id: 71, username: 'u', displayName: 'U' } }
  calls = []; relaunched = []; answer = healthy
  setLocalePreference('zh-Hans')
})

test('only a 503 with a maintenance object counts', () => {
  assert.deepEqual(maintenanceOf(503, { code: 503, maintenance: { until: null } }), { until: null })
  assert.deepEqual(maintenanceOf(503, { maintenance: { until: '2027-01-03T01:40:00+08:00' } }), { until: '2027-01-03T01:40:00+08:00' })
  assert.deepEqual(maintenanceOf(503, { maintenance: { until: 5 } }), { until: null })
  for (const [status, body] of [[503, { code: 503, message: '正在维护' }], [503, { maintenance: true }], [503, { maintenance: null }], [503, { maintenance: [] }],
    [503, null], [503, 'x'], [200, { maintenance: { until: null } }], [502, { maintenance: { until: null } }]] as Array<[number, unknown]>) {
    assert.equal(maintenanceOf(status, body), null, JSON.stringify([status, body]))
  }
})

test('sentence: today, another day, passed, missing, unreadable', () => {
  const at = (d: number, h: number, m: number) => new Date(2027, 0, d, h, m).getTime()
  const iso = (ms: number) => new Date(ms).toISOString().replace('.000', '')
  assert.equal(maintenanceLine(iso(at(3, 1, 40)), at(3, 0, 10)), '正在维护，预计 01:40 恢复')
  assert.equal(maintenanceLine(iso(at(3, 1, 40)), at(2, 23, 0)), '正在维护，预计 1月3日 01:40 恢复')
  for (const until of [null, '', 'soon', '2027-01-03T01:40:00', iso(at(3, 0, 9))]) assert.equal(maintenanceLine(until, at(3, 0, 10)), '正在维护，稍后恢复')
  setLocalePreference('en')
  assert.equal(maintenanceLine(iso(at(3, 1, 40)), at(3, 0, 10)), 'Under maintenance. Expected back at 01:40.')
  assert.equal(maintenanceLine(iso(at(3, 1, 40)), at(2, 23, 0)), 'Under maintenance. Expected back Jan 3, 01:40.')
  assert.equal(maintenanceLine(null, at(3, 0, 10)), 'Under maintenance. Please try again later.')
})

test('an offset is converted to the phone time zone', () => {
  const now = Date.parse('2027-01-02T17:30:00Z'), d = new Date('2027-01-02T17:40:00Z')
  const hm = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`
  assert.ok(maintenanceLine('2027-01-03T01:40:00+08:00', now).includes(hm))
})

test('maintenance keeps the sign-in; an ordinary 503, 401 and 4010 stay as they were', async () => {
  answer = () => down()
  await assert.rejects(myProjects(), (e: any) => e instanceof MaintenanceError && e instanceof ApiError && e.message === '正在维护，稍后恢复')
  await assert.rejects(cloudBillingState(), MaintenanceError)
  assert.equal(storage['awd.session'], 'fake'); assert.deepEqual(relaunched, [])
  assert.throws(() => readEnvelope(503, { code: 503, message: 'x' }), (e: any) => !(e instanceof MaintenanceError) && e.httpStatus === 503 && /503/.test(e.message))
  assert.throws(() => readEnvelope(401, {}), (e: any) => !(e instanceof MaintenanceError) && e.httpStatus === 401)
  assert.throws(() => readEnvelope(200, { code: 4010 }), (e: any) => e.code === 4010)
  assert.equal(storage['awd.session'] ?? null, null); assert.deepEqual(relaunched, ['/pages/login/login'])
})

test('one probe only, without credentials; 502, 504 and no network do not end it, any other answer does', async () => {
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() })
  const random = mock.method(Math, 'random', () => 0.5)
  try {
    const seen: string[] = []
    const off = subscribeMaintenance(text => seen.push(text))
    answer = () => down()
    for (let i = 0; i < 5; i++) await assert.rejects(myProjects(), MaintenanceError)
    mock.timers.tick(59_999); assert.equal(probes().length, 0)
    mock.timers.tick(1); assert.equal(probes().length, 1)
    assert.equal(probes()[0].url, BASE_URL + '/api/health/ready')
    assert.equal(probes()[0].header, undefined)
    for (const a of ['offline', { statusCode: 502, data: '' }, { statusCode: 504, data: '' }] as Answer[]) {
      answer = () => a
      const before = probes().length
      mock.timers.tick(60_000); assert.equal(probes().length, before + 1)
      assert.ok(maintenanceText(), JSON.stringify(a))
    }
    answer = () => ({ statusCode: 503, data: { status: 'DOWN' } })
    mock.timers.tick(60_000)
    assert.equal(maintenanceText(), '')
    assert.deepEqual(seen, ['正在维护，稍后恢复', ''])
    const count = probes().length
    mock.timers.tick(600_000); assert.equal(probes().length, count, 'no probe after it ended')
    off()
  } finally { random.mock.restore(); mock.timers.reset() }
})

test('Retry-After is kept within 30 to 300 seconds, 60 by default, plus or minus 20%', () => {
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() })
  try {
    for (const [header, random, ms] of [['5', 0.5, 30_000], ['9999', 0.5, 300_000], [undefined, 0.5, 60_000], ['soon', 0.5, 60_000], ['60', 0, 48_000], ['60', 1, 72_000]] as Array<[string | undefined, number, number]>) {
      const r = mock.method(Math, 'random', () => random)
      calls = []; answer = () => 'offline'
      observeAnswer(BASE_URL, 503, { maintenance: { until: null } }, header === undefined ? {} : { 'Retry-After': header })
      mock.timers.tick(ms - 1); assert.equal(probes().length, 0, header)
      mock.timers.tick(1); assert.equal(probes().length, 1, header)
      observeAnswer(BASE_URL, 200, {}); r.mock.restore()
    }
  } finally { mock.timers.reset() }
})

test('foreground and retry probe at once, never two at a time, and nothing when not in maintenance', () => {
  probeMaintenance(); assert.equal(probes().length, 0)
  const real = (globalThis as any).wx.request
  let pending: any = null
  ;(globalThis as any).wx.request = (o: any) => { calls.push(o); pending = o }
  try {
    observeAnswer(BASE_URL, 503, { maintenance: { until: null } })
    probeMaintenance(); probeMaintenance(); assert.equal(probes().length, 1)
    pending.success({ statusCode: 200, data: {} }); assert.equal(maintenanceText(), '')
  } finally { (globalThis as any).wx.request = real }
})

test('each server address is remembered apart', async () => {
  answer = url => url.startsWith(WEB_BASE_URL) ? down() : healthy(url)
  await assert.rejects(wxPhoneStart('c', 'r'), MaintenanceError)
  assert.ok(maintenanceText(WEB_BASE_URL)); assert.equal(maintenanceText(), '')
})

test('the sentence changes by itself once the expected time has passed', () => {
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: new Date(2027, 0, 3, 1, 0).getTime() })
  try {
    const seen: string[] = []
    const off = subscribeMaintenance(text => seen.push(text))
    observeAnswer(BASE_URL, 503, { maintenance: { until: new Date(2027, 0, 3, 1, 0, 20).toISOString() } })
    mock.timers.tick(21_000)
    assert.deepEqual(seen, ['正在维护，预计 01:00 恢复', '正在维护，稍后恢复'])
    off(); observeAnswer(BASE_URL, 200, {})
  } finally { mock.timers.reset() }
})

test('an upload met by maintenance goes back to waiting without an attempt, and is sent after recovery', async () => {
  storage['awd.queue'] = [row('a', { attempts: 2 }), row('b')]
  answer = url => url.endsWith('/api/mobile/media') ? down() : healthy(url)
  processQueue(); await flush()
  assert.deepEqual(listItems().map(i => [i.clientMediaId, i.state, i.attempts ?? 0, i.errorMessage]).sort(), [['a', 'waiting', 2, undefined], ['b', 'waiting', 0, undefined]])
  assert.equal(uploads().length, 1, 'the rest of the queue waits')
  processQueue(); await flush(); assert.equal(uploads().length, 1)
  await pollStatus(); assert.equal(calls.filter(c => c.url.includes('/media/status')).length, 0)
  answer = healthy
  probeMaintenance(); await flush()
  assert.deepEqual(listItems().map(i => i.state), ['uploaded', 'uploaded'])
})

test('maintenance on the account check before an upload also keeps the capture waiting', async () => {
  storage['awd.queue'] = [row('c')]
  answer = url => url.endsWith('/auth/me') ? down() : healthy(url)
  processQueue(); await flush()
  assert.equal(listItems()[0].state, 'waiting'); assert.equal(listItems()[0].attempts ?? 0, 0); assert.equal(uploads().length, 0)
  answer = healthy; probeMaintenance(); await flush()
  assert.equal(listItems()[0].state, 'uploaded')
})

test('storage answer unknown during maintenance: a scratch capture keeps its project', async () => {
  storage['awd.queue'] = [row('s', { projectScratch: true, deviceId: 'cloud', projectKey: '41' })]
  answer = () => down()
  await assert.rejects(persistentCloudWritable(), MaintenanceError)
  observeAnswer(BASE_URL, 200, {})
  recoverOnLaunch(); await flush()
  const [item] = listItems()
  assert.equal(item.deviceId, 'cloud'); assert.equal(item.projectScratch, true); assert.equal(item.state, 'waiting')
  answer = () => ({ statusCode: 500, data: {} })
  assert.equal(await persistentCloudWritable(), false, 'other failures as before')
})

test('a file download reads the maintenance answer', async () => {
  answer = () => ({ ...(down() as any), header: { 'Content-Type': 'application/json; charset=utf-8' } })
  await assert.rejects(downloadProjectContent('/api/mobile/x', 3), MaintenanceError)
  answer = () => ({ statusCode: 503, data: { code: 503 }, header: { 'Content-Type': 'application/json' } })
  await assert.rejects(downloadProjectContent('/api/mobile/x', 3), (e: any) => e instanceof ApiError && !(e instanceof MaintenanceError))
})

test('502: the server may have taken the request — not maintenance, an ordinary error, asked, paid and deleted once', async () => {
  const refused = '请求可能已经处理，请先刷新确认，再决定要不要重试'
  answer = url => url.endsWith('/auth/me') || url.endsWith('/cloud-state') ? healthy(url) : { statusCode: 502, data: { code: 502, message: refused } }
  const writes = () => calls.filter(c => c.method !== 'GET' && !c.url.endsWith('/api/health/ready'))
  for (const [name, call] of [
    ['ask', () => personalRequest('assistant/chat', 'POST', { requestId: 'r', message: 'x' })],
    ['pay', () => billingRecharge({ channel: 'wxvirtual' as any, productId: 'p', amountCents: 100, idempotencyKey: 'k', wxCode: 'c' })],
    ['delete', () => cloudConsent('DELETE')],
  ] as Array<[string, () => Promise<unknown>]>) {
    const before = writes().length
    await assert.rejects(call(), (e: any) => e instanceof ApiError && !(e instanceof MaintenanceError), name)
    assert.equal(writes().length, before + 1, name)
  }
  assert.equal(maintenanceText(), ''); assert.equal(storage['awd.session'], 'fake')
  // 服务器好了：仍不自己再发
  const sent = writes().length
  answer = healthy; probeMaintenance(); await flush()
  assert.equal(writes().length, sent)
})

test('502 on an upload is an ordinary failed upload, sent again under the same clientMediaId', async () => {
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() })
  try {
    storage['awd.queue'] = [row('once')]
    answer = url => url.endsWith('/api/mobile/media') ? { statusCode: 502, data: { code: 502 } } : healthy(url)
    processQueue(); await flush()
    assert.equal(listItems()[0].state, 'failed'); assert.equal(listItems()[0].gatewayFailures, 1); assert.equal(maintenanceText(), '')
    assert.equal(uploads().length, 1)
    answer = healthy
    mock.timers.tick(60 * 60 * 1000); await flush()
    assert.equal(listItems()[0].state, 'uploaded')
    assert.deepEqual(uploads().map((c: any) => c.formData.clientMediaId), ['once', 'once'])
  } finally { mock.timers.reset() }
})

// 502 的三种正文：只有带 reason 的那种说「可能已经处理」；影像上传三种一样。
for (const [name, body, says] of [
  ['with reason maybe_processed', { code: 502, message: 'server text', reason: 'maybe_processed' }, true],
  ['without a reason', { code: 502, message: 'server text' }, false],
  ['that is not JSON', '<html>maybe_processed</html>', false],
] as Array<[string, unknown, boolean]>) test('a 502 ' + name, async () => {
  storage['awd.queue'] = [row('r')]
  answer = url => url.endsWith('/auth/me') || url.endsWith('/billing/cloud-state') ? healthy(url) : { statusCode: 502, data: body }
  const sentence = t(says ? 'error.maybeProcessed' : 'error.httpStatus', { code: 502 })
  if (says) assert.equal(sentence, '请求可能已经处理，请先刷新确认，再决定要不要重试。')
  const asks = () => calls.filter(c => c.url.endsWith('/assistant/chat'))
  for (const call of [
    () => personalRequest('assistant/chat', 'POST', { requestId: 'r' }),
    () => billingRecharge({ channel: 'wxvirtual' as any, productId: 'p', amountCents: 100, idempotencyKey: 'k', wxCode: 'c' }),
    () => cloudConsent('DELETE'),
  ] as Array<() => Promise<unknown>>) {
    const error: any = await call().then(() => null, e => e)
    assert.ok(error instanceof ApiError && !(error instanceof MaintenanceError))
    assert.equal(error.message, sentence)
    assert.equal(knownOr(error, 'backup.error'), says ? sentence : t('backup.error'), 'a page with a sentence of its own')
  }
  // 只读的请求没有「处理过」一说
  await assert.rejects(personalRequest('assistant/status'), (e: any) => e.message === t('error.httpStatus', { code: 502 }))
  processQueue(); await flush()
  const { state, gatewayFailures, lastError } = listItems()[0]
  assert.deepEqual([state, gatewayFailures, uploads().length], ['failed', 1, 1])
  assert.ok(lastError !== t('error.maybeProcessed') && lastError !== 'server text')
  assert.equal(maintenanceText(), ''); assert.equal(asks().length, 1); assert.equal(storage['awd.session'], 'fake')
  answer = healthy; probeMaintenance(); await flush()
  assert.equal(asks().length, 1, 'never by itself')
})

test('502 on an upload: sent again three times in all, also across a reopened app, then it stops and says so', async () => {
  const start = () => mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() })
  start()
  try {
    // A closed app loses its timers and keeps what is stored.
    const reopen = async () => { mock.timers.reset(); start(); recoverOnLaunch(); await flush() }
    const media = (a: Answer) => { answer = url => url.endsWith('/api/mobile/media') ? a : healthy(url) }
    const gateway: Answer = { statusCode: 502, data: { code: 502 } }
    storage['awd.queue'] = [row('g')]
    for (let n = 1; n <= 3; n++) {
      // Maintenance and no network take none of the three.
      media(down()); await reopen()
      assert.equal(listItems()[0].state, 'waiting'); assert.equal(listItems()[0].gatewayFailures ?? 0, n - 1)
      media(gateway); observeAnswer(BASE_URL, 200, {}); await flush()
      assert.equal(listItems()[0].gatewayFailures, n)
      media('offline'); await reopen()
      assert.equal(listItems()[0].gatewayFailures, n)
    }
    media(gateway); await reopen()
    assert.equal(listItems()[0].state, 'failed'); assert.equal(listItems()[0].errorMessage, '没有传上，可以手动重试。')
    const sent = uploads().length
    mock.timers.tick(60 * 60 * 1000); await flush(); await reopen(); mock.timers.tick(60 * 60 * 1000); await flush()
    assert.equal(uploads().length, sent, 'nothing goes out by itself any more')
    // By hand: the same capture, with three more of its own.
    retryWith((await retryPlan(['g']))!, false); await flush()
    assert.equal(uploads().length, sent + 1); assert.equal(listItems()[0].gatewayFailures, 1)
    media({ statusCode: 200, data: { code: 0 } }); mock.timers.tick(60 * 60 * 1000); await flush()
    assert.equal(listItems()[0].state, 'uploaded')
    assert.deepEqual([...new Set(uploads().map((c: any) => c.formData.clientMediaId))], ['g'])
  } finally { mock.timers.reset() }
})

const organizing: Answer = { statusCode: 200, data: { code: 1, reason: 'CAPTURE_ORGANIZING', message: 'server text' } }
const mediaAnswers = (a: Answer) => { answer = url => url.endsWith('/api/mobile/media') ? a : healthy(url) }
const ids = () => [...new Set(uploads().map((c: any) => c.formData.clientMediaId))]

test('an upload still being organized: not failed, not counted, says so, and goes again only by hand with the same id', async () => {
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() })
  try {
    assert.equal(autoResend.organizing, false, 'off by default')
    storage['awd.queue'] = [row('o', { gatewayFailures: 2, attempts: 1 }), row('next', { createdAt: 2 })]
    mediaAnswers(organizing); processQueue(); await flush()
    // The other capture is not held up by the first.
    assert.deepEqual(ids(), ['o', 'next'])
    const it = listItems().find(i => i.clientMediaId === 'o')!
    assert.deepEqual([it.state, it.gatewayFailures, it.attempts, it.errorMessage], ['waiting', 2, 1, undefined])
    assert.equal(holdMessage(holdOf(it, BASE_URL + ':71')), '还在整理，稍后再看。')
    const sent = uploads().length
    mock.timers.tick(60 * 60 * 1000); await flush(); recoverOnLaunch(); await flush()
    assert.equal(uploads().length, sent, 'nothing goes out by itself')
    // By hand, and again while it is still being organized: the same id every time.
    retryWith((await retryPlan(['o']))!, false); await flush()
    assert.equal(uploads().length, sent + 1); assert.equal(listItems().find(i => i.clientMediaId === 'o')!.state, 'waiting')
    mediaAnswers({ statusCode: 200, data: { code: 0 } }); retryWith((await retryPlan(['o']))!, false); await flush()
    const done = listItems().find(i => i.clientMediaId === 'o')!
    assert.equal(done.state, 'uploaded'); assert.equal(done.organizingSince, undefined); assert.deepEqual(ids(), ['o', 'next'])
  } finally { mock.timers.reset() }
})

// What the server answers once an organizing that ran out of time is sent again: the original is kept under its own name.
const SAVED = { code: 0, id: 1, organization: { state: 'failed', originalName: 'x.jpg', fileName: 'x.jpg', tags: [] } }

test('sent again and answered "not organized, original saved": it is uploaded, says the original is saved, and never goes out again', async () => {
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() })
  try {
    storage['awd.queue'] = [row('o')]
    mediaAnswers(organizing); processQueue(); await flush()
    mediaAnswers({ statusCode: 200, data: SAVED }); retryWith((await retryPlan(['o']))!, false); await flush()
    const it = listItems()[0]
    assert.deepEqual([listItems().length, it.clientMediaId, it.state, it.errorMessage, it.organizingSince], [1, 'o', 'uploaded', undefined, undefined])
    assert.equal(holdOf(it, BASE_URL + ':71'), null)
    assert.equal(captureOrganizationCaption(it.organization!), '原件已按原名保存，未自动整理')
    processQueue(); mock.timers.tick(60 * 60 * 1000); await flush(); recoverOnLaunch(); await flush()
    assert.deepEqual(uploads().map((c: any) => c.formData.clientMediaId), ['o', 'o'])
  } finally { mock.timers.reset() }
})

test('with the switch on it goes again by itself, further and further apart, and stops after 10 minutes', async () => {
  const start = Date.now()
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: start })
  autoResend.organizing = true
  try {
    storage['awd.queue'] = [row('o')]
    mediaAnswers(organizing); processQueue(); await flush()
    const at: number[] = [0]
    for (let s = 1; s <= 3600; s++) {
      const before = uploads().length
      mock.timers.tick(1000); if (s % 7 === 0) processQueue(); await flush()
      if (uploads().length > before) at.push(s)
    }
    assert.deepEqual(at, [0, 30, 60, 120, 240, 360, 480])
    const it = listItems()[0]
    assert.deepEqual([it.state, it.gatewayFailures, holdMessage(holdOf(it, BASE_URL + ':71'))], ['waiting', undefined, '还在整理，稍后再看。'])
    assert.deepEqual(ids(), ['o'])
    // By hand it starts over; then it is found finished.
    retryWith((await retryPlan(['o']))!, false); await flush()
    mediaAnswers({ statusCode: 200, data: { code: 0 } }); mock.timers.tick(30_000); await flush()
    assert.equal(listItems()[0].state, 'uploaded'); assert.deepEqual(ids(), ['o'])
  } finally { autoResend.organizing = false; mock.timers.reset() }
})

test('only the field counts: the same words without it, or the field on another status, stay an ordinary failure', async () => {
  for (const a of [{ statusCode: 200, data: { code: 1, message: '这份采集正在整理，请稍后使用同一采集重试' } }, { ...(organizing as any), statusCode: 500 }] as Answer[]) {
    mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.now() })
    try {
      storage['awd.queue'] = [row('w')]; mediaAnswers(a); processQueue(); await flush()
      assert.equal(listItems()[0].organizingSince, undefined)
      assert.ok(listItems()[0].state === 'failed' || listItems()[0].attempts > 0)
    } finally { mock.timers.reset() }
  }
})
