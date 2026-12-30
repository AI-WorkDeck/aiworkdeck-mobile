// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { PersonalConversation } from '../miniprogram/utils/personal.ts'
import { accountLogin, wxPhoneLogin, logout, reportAssistant, assistantReport } from '../miniprogram/utils/api.ts'
import { readPendingReportDraft, savePendingReportDraft } from '../miniprogram/utils/personal-storage.ts'
import { setLocale, t } from '../miniprogram/utils/i18n.ts'

let definition: any
;(globalThis as any).Page = (value: any) => { definition = value }
await import('../miniprogram/pages/personal/personal.ts')

const CONV_ID = '65ef7d42-15a8-4c26-a781-12b146662a5b'
const REQ_1 = '11111111-1111-4111-8111-111111111101'
const REQ_2 = '11111111-1111-4111-8111-111111111102'
const REQ_3 = '11111111-1111-4111-8111-111111111103'

function createFixture() {
  const storage: Record<string, unknown> = {
    'awd.session': 'synthetic-session',
    'awd.user': { id: 71, username: 'user71', displayName: 'User 71' },
  }
  const calls: any[] = []
  const navLog: string[] = []
  let handler: (opts: any) => void = (opts) => opts.fail()
  ;(globalThis as any).wx = {
    getStorageSync: (key: string) => storage[key],
    setStorageSync: (key: string, value: unknown) => { storage[key] = structuredClone(value) },
    removeStorageSync: (key: string) => { delete storage[key] },
    reLaunch: (opts: { url: string }) => { navLog.push('reLaunch ' + opts.url) },
    navigateTo: (opts: { url: string }) => { navLog.push('navigateTo ' + opts.url) },
    getFileSystemManager: () => ({ unlink() {} }),
    getSystemInfoSync: () => ({ language: 'zh_CN', windowWidth: 375, windowHeight: 812 }),
    getAppBaseInfo: () => ({ language: 'zh_CN' }),
    request(opts: any) {
      calls.push(opts)
      handler(opts)
    },
  }
  ;(globalThis as any).getApp = () => ({ globalData: { metrics: { navTotalHeight: 64, statusBarHeight: 20, navContentHeight: 44, bottomInset: 0 } } })
  const makePage = () => {
    const page: any = {
      ...definition,
      data: structuredClone(definition.data),
      conversation: new PersonalConversation(),
      active: true,
      session: (storage['awd.session'] as string | undefined) ?? null,
      reportConversationScope: '',
      reportRefreshingKey: '',
      returningFromReportLogin: false,
      pendingReportRestore: null,
      answerReports: {},
      setData(value: any) { Object.assign(this.data, value) },
    }
    return page
  }
  const page = makePage()
  page.conversation.conversationId = CONV_ID
  page.conversation.messages = [
    { role: 'user', content: 'Synthetic question', requestId: REQ_1 },
    { role: 'assistant', content: 'PRIVATE CHAT MUST NOT BE SENT', requestId: REQ_1 },
  ]
  page.data.conversationId = CONV_ID
  page.data.messages = structuredClone(page.conversation.messages)
  page.data.status = { enabled: true, subscriptionActive: true, backupEnabled: true, summaryCount: 1 }
  return {
    page,
    makePage,
    storage,
    calls,
    navLog,
    setHandler(fn: (opts: any) => void) { handler = fn },
    setSession(next: string | null) {
      if (next) storage['awd.session'] = next
      else delete storage['awd.session']
    },
    setUser(id: number | null) {
      if (id == null) delete storage['awd.user']
      else storage['awd.user'] = { id, username: 'user' + id, displayName: 'User ' + id }
    },
  }
}

function parseMultipartPayload(body: string, contentType: string): any {
  const match = /^multipart\/form-data; boundary=([^\s;]+)$/.exec(contentType)
  assert.ok(match, 'expected multipart/form-data Content-Type with boundary')
  const boundary = match[1]
  assert.ok(body.startsWith(`--${boundary}\r\n`))
  assert.ok(body.includes('Content-Disposition: form-data; name="payload"\r\n\r\n'))
  assert.ok(body.endsWith(`\r\n--${boundary}--\r\n`))
  const jsonText = body.split('\r\n\r\n')[1].split(`\r\n--${boundary}--`)[0]
  return JSON.parse(jsonText)
}

test('personal.wxml renders per-answer AI label and requestId-based report button without native text selection', () => {
  const wxml = readFileSync(new URL('../miniprogram/pages/personal/personal.wxml', import.meta.url), 'utf8')
  const assistantBlockMatch = /<block wx:if="\{\{item\.role === 'assistant'\}\}">([\s\S]*?)<\/block>/.exec(wxml)
  assert.ok(assistantBlockMatch, 'expected dedicated assistant message block inside messages loop')
  const assistantBlock = assistantBlockMatch[1]

  // Must fail if the AI-generated label is removed.
  assert.match(assistantBlock, /class="ai-label"[^>]*>\{\{labels\.aiGenerated\}\}<\/text>/)
  // Must fail if the per-answer report button is removed or uses positional data-index instead of data-request-id.
  assert.match(assistantBlock, /data-request-id="\{\{item\.requestId \|\| ''\}\}"[^>]*bindtap="onOpenReport"[^>]*>[\s\S]*?\{\{labels\.reportTitle\}\}[\s\S]*?<\/button>/)
  assert.doesNotMatch(assistantBlock, /data-index=/)
  // Assistant reply text must not be natively selectable (prevents copying without the AI notice, matching iOS/Android/Harmony).
  const assistantTextTag = /<text[^>]*>\{\{item\.content\}\}<\/text>/.exec(assistantBlock)
  assert.ok(assistantTextTag, 'expected assistant text element')
  assert.doesNotMatch(assistantTextTag[0], /\b(selectable|user-select)\b/)

  // User messages stay selectable.
  assert.match(wxml, /<text wx:else[^>]*selectable[^>]*>\{\{item\.content\}\}<\/text>/)

  // Report sheet contains privacy notice, fixed textarea, submit, login fallback on BOTH form error and progress error, sent confirmation and progress refresh.
  assert.match(wxml, /wx:if="\{\{reportOpen\}\}"/)
  assert.match(wxml, /\{\{labels\.reportConversation\}\}/)
  assert.match(wxml, /\{\{labels\.reportPrivacy\}\}/)
  assert.match(wxml, /<textarea[^>]*class="report-input"[^>]*\bfixed\b[^>]*bindinput="onReportInput"/)
  assert.match(wxml, /bindtap="onSubmitReport"/)
  assert.match(wxml, /\{\{labels\.reportSent\}\}/)
  assert.match(wxml, /bindtap="onRefreshReportProgress"/)

  const formErrorBlock = /<view wx:if="\{\{reportError\}\}"[^>]*>([\s\S]*?)<\/view>/.exec(wxml)
  assert.ok(formErrorBlock, 'expected form error block')
  assert.match(formErrorBlock[1], /wx:if="\{\{reportNeedsLogin\}\}"[^>]*bindtap="onReportLogin"[^>]*>[\s\S]*?\{\{labels\.login\}\}/)
  assert.match(formErrorBlock[1], /bindtap="onSubmitReport"[^>]*>[\s\S]*?\{\{labels\.retry\}\}/)

  const progressErrorBlock = /<view wx:if="\{\{reportProgressError\}\}"[^>]*>([\s\S]*?)<\/view>/.exec(wxml)
  assert.ok(progressErrorBlock, 'expected progress error block')
  assert.match(progressErrorBlock[1], /wx:if="\{\{reportProgressNeedsLogin\}\}"[^>]*bindtap="onReportLogin"[^>]*>[\s\S]*?\{\{labels\.login\}\}/)
  assert.match(progressErrorBlock[1], /bindtap="onRefreshReportProgress"[^>]*>[\s\S]*?\{\{labels\.retry\}\}/)

  // style: "v2" overrides and >= 44px touch target height on report buttons.
  const wxss = readFileSync(new URL('../miniprogram/pages/personal/personal.wxss', import.meta.url), 'utf8')
  assert.match(wxss, /button\.report-btn\s*\{[^}]*min-height:\s*44px/)
  assert.match(wxss, /button\.report-submit\s*\{[^}]*width:\s*100%/)
  assert.match(wxss, /button\.report-secondary\s*\{[^}]*width:\s*100%/)
  assert.match(wxss, /button\.report-sheet__close\s*\{[^}]*min-height:\s*44px/)
})

test('onShow populates shared contract labels for AI notice and report in zh-Hans and en', () => {
  const { page, setHandler } = createFixture()
  setHandler(opts => {
    const data = opts.url.endsWith('/assistant/status')
      ? { enabled: false, backupEnabled: true, subscriptionActive: true, summaryCount: 0 }
      : { enabled: false, subscriptionActive: true, events: [] }
    opts.success({ statusCode: 200, data: { code: 0, data } })
  })
  setLocale('zh-Hans')
  page.onShow()
  assert.equal(page.data.labels.aiGenerated, 'AI生成内容')
  assert.equal(page.data.labels.aiGenerated, t('personal.aiGenerated'))
  assert.equal(page.data.labels.reportTitle, t('personal.report.title'))
  assert.equal(page.data.labels.reportConversation, t('personal.report.conversation'))
  assert.equal(page.data.labels.reportPrivacy, t('personal.report.privacy'))
  assert.equal(page.data.labels.reportSent, t('personal.report.sent'))
  assert.equal(page.data.labels.login, t('login.title'))

  setLocale('en')
  page.onShow()
  assert.equal(page.data.labels.aiGenerated, 'AI-generated content')
  assert.equal(page.data.labels.reportTitle, 'Report content')
  page.onUnload()
  setLocale('zh-Hans')
})

test('report submission sends multipart payload matching iOS/Android/Harmony without chat text or files', async () => {
  const { page, calls, setHandler } = createFixture()
  setHandler(opts => {
    if (opts.url.endsWith('/api/feedback')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { id: 123, status: 'NEW' } } })
      return
    }
    if (opts.url.endsWith('/api/feedback/mine')) {
      opts.success({
        statusCode: 200,
        data: {
          code: 0,
          data: {
            items: [
              { id: 123, status: 'RESOLVED', aiContentReport: true, reporterResponse: 'Reviewed and handled', responsePublishedAt: '2026-12-29T08:00:00Z' },
              { id: 123, status: 'OPEN', aiContentReport: false, reporterResponse: 'Wrong type' },
              { id: 999, status: 'RESOLVED', aiContentReport: true, reporterResponse: 'Other report' },
            ],
          },
        },
      })
    }
  })

  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  assert.equal(page.data.reportOpen, true)
  assert.equal(page.data.reportConversationId, CONV_ID)
  page.onReportInput({ detail: { value: '  Synthetic issue  \n' } })
  assert.equal(page.data.reportCanSubmit, true)

  await page.onSubmitReport()

  assert.equal(calls.length, 2)
  assert.equal(calls[0].method, 'POST')
  assert.equal(calls[0].url, 'https://addin.aiworkdeck.com/api/feedback')
  assert.equal(calls[0].header['X-Session-Id'], 'synthetic-session')
  const payload = parseMultipartPayload(calls[0].data, calls[0].header['Content-Type'])
  assert.deepEqual(payload, {
    kind: 'BUG',
    text: 'Synthetic issue',
    page: 'mobile/personal/assistant',
    clientContext: { type: 'ai-content-report', platform: 'miniprogram', conversationId: CONV_ID },
  })
  assert.equal(String(calls[0].data).includes('PRIVATE CHAT'), false)
  assert.equal(String(calls[0].data).includes('filename='), false)
  assert.equal(String(calls[0].data).includes('name="files"'), false)

  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 123)
  assert.equal(page.data.reportError, '')
  assert.equal(page.data.reportProgress?.resolved, true)
  assert.equal(page.data.reportProgress?.response, 'Reviewed and handled')
  assert.ok(page.data.reportProgress?.publishedAtText)

  // Calling submit again after success must not send a second POST.
  await page.onSubmitReport()
  assert.equal(calls.length, 2)
})

test('blank input, invalid conversation ID and signed-out state never send feedback', async () => {
  const { page, calls, setSession } = createFixture()
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  page.onReportInput({ detail: { value: '   ' } })
  assert.equal(page.data.reportCanSubmit, false)
  await page.onSubmitReport()
  assert.equal(calls.length, 0)

  await assert.rejects(() => reportAssistant('not-a-uuid', 'Issue'))
  await assert.rejects(() => reportAssistant(CONV_ID, '   '))
  await assert.rejects(() => reportAssistant(CONV_ID, 'a'.repeat(2001)))
  assert.equal(calls.length, 0)

  setSession(null)
  await assert.rejects(() => reportAssistant(CONV_ID, 'Issue'), (e: any) => e.code === 4010)
  await assert.rejects(() => assistantReport(1), (e: any) => e.code === 4010)
  assert.equal(calls.length, 0)
})

test('HTTP, network, business error and missing/zero receipt never claim success and preserve input for retry', async () => {
  const badResponses: Array<() => (opts: any) => void> = [
    () => (opts) => opts.fail(),
    () => (opts) => opts.success({ statusCode: 500, data: { code: 0, data: { id: 42 } } }),
    () => (opts) => opts.success({ statusCode: 200, data: { code: 1, message: 'synthetic rejection' } }),
    () => (opts) => opts.success({ statusCode: 200, data: { code: 1, message: '' } }),
    () => (opts) => opts.success({ statusCode: 200, data: { data: { id: 42 } } }),
    () => (opts) => opts.success({ statusCode: 200, data: { code: 0, data: {} } }),
    () => (opts) => opts.success({ statusCode: 200, data: { code: 0, data: { id: 0 } } }),
  ]

  for (const makeBad of badResponses) {
    const { page, calls, setHandler } = createFixture()
    setHandler(makeBad())
    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
    page.onReportInput({ detail: { value: 'Reported concern' } })
    await page.onSubmitReport()

    assert.equal(page.data.reportSubmitted, false)
    assert.equal(page.data.reportId, 0)
    assert.equal(page.data.reporting, false)
    assert.ok(page.data.reportError.length > 0)
    assert.equal(page.data.reportDescription, 'Reported concern')

    // Retry succeeds without losing the user's text.
    setHandler(opts => {
      if (opts.url.endsWith('/api/feedback')) {
        opts.success({ statusCode: 200, data: { code: 0, data: { id: 124 } } })
      } else {
        opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 124, status: 'NEW', aiContentReport: true }] } } })
      }
    })
    await page.onSubmitReport()
    assert.equal(page.data.reportSubmitted, true)
    assert.equal(page.data.reportId, 124)
    assert.equal(page.data.reportError, '')
    assert.equal(page.data.reportProgress?.resolved, false)
    assert.equal(calls.filter(c => c.url.endsWith('/api/feedback')).length, 2)
  }
})

test('refresh failure after accepted report retries progress only without submitting twice and keeps prior progress', async () => {
  const { page, calls, setHandler } = createFixture()
  let mineAttempt = 0
  setHandler(opts => {
    if (opts.url.endsWith('/api/feedback')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { id: 201 } } })
      return
    }
    mineAttempt++
    if (mineAttempt === 1) {
      opts.success({ statusCode: 503, data: {} })
    } else if (mineAttempt === 2) {
      opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 201, status: 'RESOLVED', aiContentReport: true, reporterResponse: 'Handled' }] } } })
    } else {
      opts.fail()
    }
  })

  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  page.onReportInput({ detail: { value: 'Synthetic issue' } })
  await page.onSubmitReport()

  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 201)
  assert.ok(page.data.reportProgressError.length > 0)
  assert.equal(page.data.reportProgress, null)

  await page.onRefreshReportProgress()
  assert.equal(page.data.reportProgressError, '')
  assert.equal(page.data.reportProgress?.response, 'Handled')
  assert.equal(calls.filter(c => c.url.endsWith('/api/feedback')).length, 1)

  // Subsequent failed refresh keeps the already visible response while showing the refresh error.
  await page.onRefreshReportProgress()
  assert.equal(page.data.reportProgress?.response, 'Handled')
  assert.ok(page.data.reportProgressError.length > 0)
})

test('account change during in-flight report discards late response and new chat / sign-out reset report state', async () => {
  const { page, calls, setHandler, setSession } = createFixture()
  let hold: any
  setHandler(opts => { hold = opts })

  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  page.onReportInput({ detail: { value: 'Synthetic issue' } })
  const pending = page.onSubmitReport()
  assert.equal(page.data.reporting, true)
  await page.onSubmitReport()
  assert.equal(calls.length, 1)

  setSession('other-account')
  hold.success({ statusCode: 200, data: { code: 0, data: { id: 300 } } })
  await pending
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportId, 0)

  // Reset on new chat.
  setSession('synthetic-session')
  page.session = 'synthetic-session'
  page.data.reportSubmitted = true
  page.data.reportId = 300
  page.reportConversationScope = CONV_ID
  page.answerReports = { [`${CONV_ID}:${REQ_1}`]: { description: 'Draft', reportId: 300, submitted: true, progress: null, error: '', needsLogin: false, progressError: '', progressNeedsLogin: false } }
  page.onNewChat()
  assert.equal(page.data.reportOpen, false)
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportId, 0)
  assert.equal(page.data.conversationId, '')
  assert.equal(page.reportConversationScope, '')
  assert.deepEqual(page.answerReports, {})

  // Sign-out clears in-memory report records when onShow sees no session (mutation guard #1).
  page.data.reportOpen = true
  page.data.reportDescription = 'Should clear on sign-out'
  page.reportConversationScope = CONV_ID
  page.answerReports = { [`${CONV_ID}:${REQ_1}`]: { description: 'Should clear', reportId: 0, submitted: false, progress: null, error: '', needsLogin: false, progressError: '', progressNeedsLogin: false } }
  setSession(null)
  page.onShow()
  assert.equal(page.data.guest, true)
  assert.equal(page.data.reportOpen, false)
  assert.equal(page.data.reportDescription, '')
  assert.equal(page.reportConversationScope, '')
  assert.deepEqual(page.answerReports, {})
})

test('closing and reopening report sheet preserves unsent draft for the same account and conversation; clears on success or switch', async () => {
  const { page, setHandler, setSession } = createFixture()
  setHandler(opts => opts.fail())

  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  page.onReportInput({ detail: { value: 'Unsent draft text' } })
  page.onCloseReport()
  assert.equal(page.data.reportOpen, false)
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  assert.equal(page.data.reportDescription, 'Unsent draft text')
  assert.equal(page.data.reportCanSubmit, true)

  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, false)
  assert.ok(page.data.reportError.length > 0)
  page.onCloseReport()
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  assert.equal(page.data.reportDescription, 'Unsent draft text')
  assert.equal(page.data.reportCanSubmit, true)

  setHandler(opts => {
    if (opts.url.endsWith('/api/feedback')) opts.success({ statusCode: 200, data: { code: 0, data: { id: 401 } } })
    else opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 401, status: 'NEW', aiContentReport: true }] } } })
  })
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportDescription, '')

  const OTHER_CONV = '22222222-2222-4222-8222-222222222222'
  page.conversation.conversationId = OTHER_CONV
  page.data.conversationId = OTHER_CONV
  page.onCloseReport()
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportId, 0)
  assert.equal(page.data.reportDescription, '')

  page.onReportInput({ detail: { value: 'Account A draft' } })
  page.onCloseReport()
  setSession('account-b')
  setHandler(opts => opts.success({ statusCode: 200, data: { code: 0, data: { enabled: false, backupEnabled: false, subscriptionActive: false, summaryCount: 0, events: [] } } }))
  page.onShow()
  assert.equal(page.data.reportDescription, '')
  assert.deepEqual(page.answerReports, {})
  page.onUnload()
})

test('each assistant answer in the same conversation tracks its own report state independently by requestId', async () => {
  const { page, calls, setHandler } = createFixture()
  page.conversation.messages = [
    { role: 'user', content: 'Q1', requestId: REQ_1 },
    { role: 'assistant', content: 'A1', requestId: REQ_1 },
    { role: 'user', content: 'Q2', requestId: REQ_2 },
    { role: 'assistant', content: 'A2', requestId: REQ_2 },
  ]
  page.data.messages = structuredClone(page.conversation.messages)

  let nextId = 500
  setHandler(opts => {
    if (opts.url.endsWith('/api/feedback')) {
      const id = ++nextId
      opts.success({ statusCode: 200, data: { code: 0, data: { id } } })
      return
    }
    opts.success({
      statusCode: 200,
      data: {
        code: 0,
        data: {
          items: [
            { id: 501, status: 'NEW', aiContentReport: true },
            { id: 502, status: 'RESOLVED', aiContentReport: true, reporterResponse: 'Second handled' },
          ],
        },
      },
    })
  })

  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  page.onReportInput({ detail: { value: 'Issue with answer 1' } })
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 501)
  page.onCloseReport()

  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_2 } } })
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportId, 0)
  assert.equal(page.data.reportDescription, '')
  assert.equal(page.data.reportCanSubmit, false)

  page.onReportInput({ detail: { value: 'Issue with answer 2' } })
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 502)
  assert.equal(page.data.reportProgress?.response, 'Second handled')
  assert.equal(calls.filter(c => c.url.endsWith('/api/feedback')).length, 2)

  page.onCloseReport()
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 501)
})

test('history reload prepending older messages keeps report status and drafts bound to requestId, and legacy unnumbered messages never share state', async () => {
  const { page, calls, setHandler } = createFixture()
  // Simulate opening while offline (no history restored yet), then asking Q3 -> receives A3 with REQ_3.
  page.conversation = new PersonalConversation()
  page.conversation.conversationId = CONV_ID
  page.data.conversationId = CONV_ID
  page.data.messages = []
  page.data.draft = 'Question 3'
  setHandler(opts => {
    if (opts.url.endsWith('/auth/me')) { opts.success({ statusCode: 200, data: { code: 0, data: { id: 71 } } }); return }
    if (opts.url.endsWith('/billing/cloud-state')) { opts.success({ statusCode: 404, data: {} }); return }
    if (opts.url.endsWith('/assistant/chat')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { status: 'completed', requestId: opts.data.requestId, conversationId: CONV_ID, answer: 'Answer 3', sources: [] } } })
      return
    }
    if (opts.url.endsWith('/api/feedback')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { id: 803 } } })
      return
    }
    if (opts.url.endsWith('/api/feedback/mine')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 803, status: 'NEW', aiContentReport: true }] } } })
      return
    }
    if (opts.url.endsWith('/desktop-copies')) {
      opts.success({ statusCode: 200, data: { code: 0, data: [] } })
      return
    }
  })

  await page.onSend()
  const req3 = page.data.messages[1].requestId
  assert.ok(req3, 'newly received assistant message must carry requestId')

  // Report A3 (submitted) while it sits at index 1.
  page.onOpenReport({ currentTarget: { dataset: { requestId: req3 } } })
  page.onReportInput({ detail: { value: 'Report for A3' } })
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 803)
  page.onCloseReport()

  // Also test unsent draft on another message (REQ_2) before full history shifts indices.
  page.answerReports[`${CONV_ID}:${REQ_2}`] = { description: 'Draft for A2', reportId: 0, submitted: false, progress: null, error: '', needsLogin: false, progressError: '', progressNeedsLogin: false }

  // Now full history loads from backend (matching MobileAssistantService.java:535-536 where requestId is on user message, paired with assistant message).
  setHandler(opts => {
    if (opts.url.includes('/assistant/conversations/')) {
      opts.success({
        statusCode: 200,
        data: {
          code: 0,
          data: {
            conversationId: CONV_ID,
            messages: [
              { role: 'user', content: 'Q1', createdAt: '2026-12-29T01:00:00Z', requestId: REQ_1 },
              { role: 'assistant', content: 'A1', createdAt: '2026-12-29T01:00:00Z' },
              { role: 'user', content: 'Q2', createdAt: '2026-12-29T02:00:00Z', requestId: REQ_2 },
              { role: 'assistant', content: 'A2', createdAt: '2026-12-29T02:00:00Z' },
              { role: 'user', content: 'Question 3', createdAt: '2026-12-29T03:00:00Z', requestId: req3 },
              { role: 'assistant', content: 'Answer 3', createdAt: '2026-12-29T03:00:00Z' },
            ],
          },
        },
      })
      return
    }
    if (opts.url.endsWith('/desktop-copies')) { opts.success({ statusCode: 200, data: { code: 0, data: [] } }); return }
    if (opts.url.endsWith('/api/feedback/mine')) { opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 803, status: 'NEW', aiContentReport: true }] } } }); return }
  })
  await page.restoreRemote()

  assert.equal(page.data.messages.length, 6)
  assert.equal(page.data.messages[1].requestId, REQ_1)
  assert.equal(page.data.messages[3].requestId, REQ_2)
  assert.equal(page.data.messages[5].requestId, req3)

  // A1 (now index 1) MUST open blank, NOT inherit A3's submitted status!
  page.onOpenReport({ currentTarget: { dataset: { requestId: page.data.messages[1].requestId } } })
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportId, 0)
  assert.equal(page.data.reportDescription, '')
  page.onCloseReport()

  // A2 (now index 3) keeps its own draft!
  page.onOpenReport({ currentTarget: { dataset: { requestId: page.data.messages[3].requestId } } })
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportDescription, 'Draft for A2')
  page.onCloseReport()

  // A3 (now index 5) STILL has its submitted report #803!
  page.onOpenReport({ currentTarget: { dataset: { requestId: page.data.messages[5].requestId } } })
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 803)
  page.onCloseReport()

  // History reload for a DIFFERENT conversation MUST clear prior conversation's report records (mutation guard #2).
  const OTHER_CONV = '33333333-3333-4333-8333-333333333333'
  page.conversation.conversationId = OTHER_CONV
  setHandler(opts => {
    if (opts.url.includes('/assistant/conversations/')) {
      opts.success({
        statusCode: 200,
        data: {
          code: 0,
          data: {
            conversationId: OTHER_CONV,
            messages: [
              { role: 'user', content: 'Other Q', requestId: REQ_1 },
              { role: 'assistant', content: 'Other A' },
            ],
          },
        },
      })
      return
    }
    opts.success({ statusCode: 200, data: { code: 0, data: [] } })
  })
  await page.restoreRemote()
  assert.deepEqual(page.answerReports, {})
  assert.equal(page.reportConversationScope, '')

  // Legacy unnumbered messages (no requestId) must NEVER guess by position or leak state between messages.
  page.conversation.conversationId = CONV_ID
  page.data.conversationId = CONV_ID
  page.data.messages = [
    { role: 'user', content: 'Legacy Q1' },
    { role: 'assistant', content: 'Legacy A1' },
    { role: 'user', content: 'Legacy Q2' },
    { role: 'assistant', content: 'Legacy A2' },
  ]
  setHandler(opts => {
    if (opts.url.endsWith('/api/feedback')) opts.success({ statusCode: 200, data: { code: 0, data: { id: 810 } } })
    else opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 810, status: 'NEW', aiContentReport: true }] } } })
  })
  page.onOpenReport({ currentTarget: { dataset: { requestId: '' } } })
  page.onReportInput({ detail: { value: 'Legacy report' } })
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 810)
  page.onCloseReport()

  // Opening another legacy unnumbered message opens a clean blank form and never shows 810.
  page.onOpenReport({ currentTarget: { dataset: { requestId: '' } } })
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportId, 0)
  assert.equal(page.data.reportDescription, '')
  assert.equal(calls.filter(c => c.url.endsWith('/api/feedback')).length, 2)
})

test('expired login saves draft locally for same-account re-login, survives back without login, and deletes on account switch / expiry / clear / logout / success', async () => {
  const { page, makePage, storage, calls, navLog, setHandler } = createFixture()
  setLocale('zh-Hans')

  // Direct API 401 checks (mutation guards #4 and #5).
  setHandler(opts => opts.success({ statusCode: 401, data: { code: 1, message: '请先登录', data: {} } }))
  await assert.rejects(() => reportAssistant(CONV_ID, 'Keep text'), (e: any) => e.code === 4010 && e.httpStatus === 401 && e.message === t('error.signInRequired'))
  await assert.rejects(() => assistantReport(701), (e: any) => e.code === 4010 && e.httpStatus === 401 && e.message === t('error.signInRequired'))

  // Submit report -> 401 -> shows friendly sign-in prompt and keeps typed text.
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  page.onReportInput({ detail: { value: 'Expired session report text' } })
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportError, t('error.signInRequired'))
  assert.equal(page.data.reportError.includes('401'), false)
  assert.equal(page.data.reportNeedsLogin, true)
  assert.equal(page.data.reportDescription, 'Expired session report text')

  // Tap Login button -> saves pending draft locally (without session token) and navigates to login.
  page.onReportLogin()
  assert.equal(navLog[navLog.length - 1], 'navigateTo /pages/login/login')
  const storedRaw = JSON.stringify(storage['awd.personalReportDraft'] ?? null)
  assert.ok(storedRaw.includes('Expired session report text'))
  assert.equal(storedRaw.includes('synthetic-session'), false, 'never persist session token')

  // Path B: User presses Back WITHOUT logging in -> onShow MUST NOT fire assistant/status (which would 4010 -> reLaunch login) and keeps draft visible!
  const callsBeforeBack = calls.length
  const navBeforeBack = navLog.length
  page.onShow()
  assert.equal(calls.length, callsBeforeBack, 'returning without login must not kick off a background load that triggers 4010 reLaunch')
  assert.equal(navLog.length, navBeforeBack, 'returning without login must not bounce back to login')
  assert.equal(page.data.reportOpen, true)
  assert.equal(page.data.reportDescription, 'Expired session report text')

  // Path A: User logs back in with the SAME account (id 71) -> fresh personal page reLaunched -> restores conversation AND opens report sheet with preserved draft!
  page.onReportLogin()
  setHandler(opts => {
    if (opts.url.endsWith('/api/auth/account-login')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { sessionId: 'fresh-session-71', isNewUser: false, user: { id: 71, username: 'user71', displayName: 'User 71' } } } })
      return
    }
    if (opts.url.endsWith('/assistant/status')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { enabled: true, backupEnabled: true, subscriptionActive: true, summaryCount: 1 } } })
      return
    }
    if (opts.url.endsWith('/calendar/events')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { enabled: false, subscriptionActive: true, events: [] } } })
      return
    }
    if (opts.url.includes('/assistant/conversations/' + CONV_ID)) {
      opts.success({
        statusCode: 200,
        data: {
          code: 0,
          data: {
            conversationId: CONV_ID,
            messages: [
              { role: 'user', content: 'Synthetic question', requestId: REQ_1 },
              { role: 'assistant', content: 'Answer 1' },
            ],
          },
        },
      })
      return
    }
    if (opts.url.endsWith('/desktop-copies')) { opts.success({ statusCode: 200, data: { code: 0, data: [] } }); return }
    if (opts.url.endsWith('/api/feedback')) { opts.success({ statusCode: 200, data: { code: 0, data: { id: 901 } } }); return }
    if (opts.url.endsWith('/api/feedback/mine')) { opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 901, status: 'NEW', aiContentReport: true }] } } }); return }
  })
  await accountLogin('13800000071', 'pass')
  const reopened = makePage()
  reopened.onLoad()
  reopened.onShow()
  await new Promise(r => setTimeout(r, 20))
  assert.equal(reopened.data.conversationId, CONV_ID)
  assert.equal(reopened.data.messages.length, 2)
  assert.equal(reopened.data.reportOpen, true)
  assert.equal(reopened.data.reportDescription, 'Expired session report text')
  assert.equal(reopened.data.reportCanSubmit, true)

  // Sending succeeds -> deletes stored local draft!
  await reopened.onSubmitReport()
  assert.equal(reopened.data.reportSubmitted, true)
  assert.equal(reopened.data.reportId, 901)
  assert.equal(storage['awd.personalReportDraft'], undefined)

  // Boundary 1: User logs in as a DIFFERENT account (id 72) -> deletes Account 71's saved draft immediately and never shows it!
  reopened.onOpenReport({ currentTarget: { dataset: { requestId: REQ_2 } } })
  reopened.data.reportConversationId = CONV_ID
  reopened.data.reportTargetKey = `${CONV_ID}:${REQ_2}`
  reopened.onReportInput({ detail: { value: 'Secret draft of account 71' } })
  reopened.onReportLogin()
  assert.ok(storage['awd.personalReportDraft'])
  setHandler(opts => {
    if (opts.url.endsWith('/api/auth/account-login')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { sessionId: 'fresh-session-72', isNewUser: false, user: { id: 72, username: 'user72', displayName: 'User 72' } } } })
      return
    }
    opts.success({ statusCode: 200, data: { code: 0, data: { enabled: true, backupEnabled: true, subscriptionActive: true, summaryCount: 0, events: [] } } })
  })
  await accountLogin('13800000072', 'pass')
  assert.equal(storage['awd.personalReportDraft'], undefined)
  const pageB = makePage()
  pageB.onLoad()
  pageB.onShow()
  await new Promise(r => setTimeout(r, 20))
  assert.equal(pageB.data.reportOpen, false)
  assert.equal(pageB.data.reportDescription, '')

  // Boundary 2: Draft older than 24 hours is deleted and ignored!
  storage['awd.personalReportDraft'] = {
    scope: 'https://addin.aiworkdeck.com:72',
    conversationId: CONV_ID,
    requestId: REQ_1,
    description: 'Expired 24h draft',
    savedAt: Date.now() - 25 * 60 * 60 * 1000,
  }
  const pageExpired = makePage()
  pageExpired.onLoad()
  assert.equal(storage['awd.personalReportDraft'], undefined)
  assert.equal(pageExpired.data.conversationId, '')

  // Boundary 3: User actively clears text -> deletes saved local draft!
  storage['awd.personalReportDraft'] = {
    scope: 'https://addin.aiworkdeck.com:72',
    conversationId: CONV_ID,
    requestId: REQ_1,
    description: 'Will be cleared',
    savedAt: Date.now(),
  }
  pageB.data.reportTargetKey = `${CONV_ID}:${REQ_1}`
  pageB.onReportInput({ detail: { value: '' } })
  assert.equal(storage['awd.personalReportDraft'], undefined)

  // Boundary 4: Explicit logout deletes saved local draft!
  storage['awd.personalReportDraft'] = {
    scope: 'https://addin.aiworkdeck.com:72',
    conversationId: CONV_ID,
    requestId: REQ_1,
    description: 'Cleared on logout',
    savedAt: Date.now(),
  }
  logout()
  assert.equal(storage['awd.personalReportDraft'], undefined)
})

test('late response from previous account cannot clear current account reporting or refreshing lock', async () => {
  const { page, setHandler, setSession } = createFixture()
  const held: any[] = []
  setHandler(opts => { held.push(opts) })

  // Account A starts submitting.
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  page.onReportInput({ detail: { value: 'Account A issue' } })
  const pendingA = page.onSubmitReport()
  assert.equal(page.data.reporting, true)

  // Account B takes over the same page instance and starts its own submit.
  setSession('account-b')
  page.session = 'account-b'
  page.data.reporting = false
  page.data.reportSubmitted = false
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  page.onReportInput({ detail: { value: 'Account B issue' } })
  const pendingB = page.onSubmitReport()
  assert.equal(page.data.reporting, true)
  assert.equal(held.length, 2)

  held[0].success({ statusCode: 200, data: { code: 0, data: { id: 601 } } })
  await pendingA
  assert.equal(page.data.reporting, true)
  assert.equal(page.data.reportSubmitted, false)

  setHandler(opts => opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 602, status: 'NEW', aiContentReport: true }] } } }))
  held[1].success({ statusCode: 200, data: { code: 0, data: { id: 602 } } })
  await pendingB
  assert.equal(page.data.reporting, false)
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 602)

  // Same for onRefreshReportProgress finally account guard (mutation guard #3).
  const refreshHeld: any[] = []
  setHandler(opts => { refreshHeld.push(opts) })
  setSession('account-a')
  page.session = 'account-a'
  page.data.reportId = 601
  page.data.reportConversationId = CONV_ID
  page.data.reportTargetKey = `${CONV_ID}:${REQ_1}`
  page.data.reportRefreshing = false
  page.reportRefreshingKey = ''
  const refreshA = page.onRefreshReportProgress()
  assert.equal(page.data.reportRefreshing, true)

  setSession('account-b')
  page.session = 'account-b'
  page.data.reportId = 602
  page.data.reportRefreshing = false
  page.reportRefreshingKey = ''
  const refreshB = page.onRefreshReportProgress()
  assert.equal(page.data.reportRefreshing, true)
  assert.equal(refreshHeld.length, 2)

  // Account A's refresh resolves late -> MUST NOT clear Account B's reportRefreshing lock!
  refreshHeld[0].success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 601, status: 'NEW', aiContentReport: true }] } } })
  await refreshA
  assert.equal(page.data.reportRefreshing, true)

  refreshHeld[1].success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 602, status: 'RESOLVED', aiContentReport: true }] } } })
  await refreshB
  assert.equal(page.data.reportRefreshing, false)
  assert.equal(page.data.reportProgress?.resolved, true)
})

test('opening answer 2 while answer 1 progress refresh is in flight still auto-refreshes answer 2', async () => {
  const { page, setHandler } = createFixture()
  page.conversation.messages = [
    { role: 'user', content: 'Q1', requestId: REQ_1 },
    { role: 'assistant', content: 'A1', requestId: REQ_1 },
    { role: 'user', content: 'Q2', requestId: REQ_2 },
    { role: 'assistant', content: 'A2', requestId: REQ_2 },
  ]
  page.data.messages = structuredClone(page.conversation.messages)
  page.reportConversationScope = CONV_ID
  page.answerReports = {
    [`${CONV_ID}:${REQ_1}`]: { description: '', reportId: 701, submitted: true, progress: null, error: '', needsLogin: false, progressError: '', progressNeedsLogin: false },
    [`${CONV_ID}:${REQ_2}`]: { description: '', reportId: 702, submitted: true, progress: null, error: '', needsLogin: false, progressError: '', progressNeedsLogin: false },
  }

  const held: any[] = []
  setHandler(opts => { held.push(opts) })

  // Open answer 1 -> starts refresh 1 (held in flight).
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
  assert.equal(page.data.reportRefreshing, true)
  assert.equal(held.length, 1)

  // Close answer 1 while refresh 1 is still in flight, and immediately open answer 2.
  page.onCloseReport()
  page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_2 } } })
  assert.equal(held.length, 2, 'answer 2 must start its own refresh immediately without being blocked by answer 1')
  assert.equal(page.data.reportRefreshing, true)

  // Answer 1's stale refresh arrives late -> discarded and must not clear answer 2's refreshing flag or refreshing key.
  held[0].success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 701, status: 'NEW', aiContentReport: true }] } } })
  await new Promise(r => setTimeout(r, 10))
  assert.equal(page.data.reportRefreshing, true)
  assert.equal(page.reportRefreshingKey, `${CONV_ID}:${REQ_2}`)
  assert.equal(page.data.reportProgress, null)
  // Retrying refresh on answer 2 while still in flight must stay deduped (proves answer 1's finally did not clear reportRefreshingKey).
  void page.onRefreshReportProgress()
  assert.equal(held.length, 2)

  // Answer 2's refresh completes.
  held[1].success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 702, status: 'RESOLVED', aiContentReport: true, reporterResponse: 'Answer 2 handled' }] } } })
  await new Promise(r => setTimeout(r, 10))
  assert.equal(page.data.reportRefreshing, false)
  assert.equal(page.reportRefreshingKey, '')
  assert.equal(page.data.reportProgress?.response, 'Answer 2 handled')
})

test('saving draft on input survives auto 4010 redirect on background/foreground (B, C, D) and auto-opens only once after cancel (E)', async () => {
  const historyPayload = () => ({
    conversationId: CONV_ID,
    messages: [
      { role: 'user', content: 'Q1', requestId: REQ_1 },
      { role: 'assistant', content: 'A1' },
      { role: 'user', content: 'Q2', requestId: REQ_2 },
      { role: 'assistant', content: 'A2' },
    ],
  })
  const makeServer = (state: { expired: boolean; userId: number }) => (opts: any) => {
    const ok = (data: any) => opts.success({ statusCode: 200, data: { code: 0, data } })
    if (opts.url.endsWith('/api/auth/account-login')) {
      return ok({ sessionId: `sess-${state.userId}-${Math.random()}`, isNewUser: false, user: { id: state.userId, username: `u${state.userId}`, displayName: `U${state.userId}` } })
    }
    if (state.expired && opts.url.includes('/api/feedback')) return opts.success({ statusCode: 401, data: {} })
    if (state.expired) return opts.success({ statusCode: 200, data: { code: 4010, message: 'expired' } })
    if (opts.url.endsWith('/assistant/status')) return ok({ enabled: true, consentEnabled: true, backupEnabled: true, subscriptionActive: true, summaryCount: 1 })
    if (opts.url.endsWith('/calendar/events')) return ok({ enabled: false, subscriptionActive: true, events: [] })
    if (opts.url.endsWith('/desktop-copies')) return ok([])
    if (opts.url.includes('/assistant/conversations/')) return ok(historyPayload())
    if (opts.url.endsWith('/api/feedback')) return ok({ id: 920 })
    if (opts.url.endsWith('/api/feedback/mine')) return ok({ items: [{ id: 920, status: 'NEW', aiContentReport: true }] })
    return ok({})
  }
  const wait = () => new Promise(r => setTimeout(r, 30))

  // Scenario B: 401 on submit -> user switches to background and returns (onShow -> load -> 4010 auto reLaunch login) -> same-account relogin restores draft.
  {
    const { page, makePage, storage, navLog, setHandler } = createFixture()
    const state = { expired: false, userId: 71 }
    setHandler(makeServer(state))
    page.restored = false
    page.conversation = new PersonalConversation()
    page.conversation.conversationId = CONV_ID
    await page.load()
    await wait()

    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_2 } } })
    page.onReportInput({ detail: { value: 'Scenario B draft' } })
    assert.equal((storage['awd.personalReportDraft'] as any)?.description, 'Scenario B draft')
    state.expired = true
    await page.onSubmitReport()
    assert.equal(page.data.reportNeedsLogin, true)

    // Foreground triggers load() -> 4010 clears session and reLaunches login without tapping Login button.
    page.onShow()
    await wait()
    assert.ok(navLog.includes('reLaunch /pages/login/login'))
    assert.equal(storage['awd.session'], undefined)
    assert.equal((storage['awd.personalReportDraft'] as any)?.description, 'Scenario B draft')

    state.expired = false
    await accountLogin('13800000071', 'pass')
    const reopened = makePage()
    reopened.onLoad()
    reopened.onShow()
    await wait()
    assert.equal(reopened.data.reportOpen, true)
    assert.equal(reopened.data.reportTargetKey, `${CONV_ID}:${REQ_2}`)
    assert.equal(reopened.data.reportDescription, 'Scenario B draft')
  }

  // Scenario C: User types draft (never taps submit or login) -> background/foreground triggers 4010 -> same-account relogin restores draft.
  {
    const { page, makePage, storage, navLog, setHandler } = createFixture()
    const state = { expired: false, userId: 71 }
    setHandler(makeServer(state))
    page.restored = false
    page.conversation = new PersonalConversation()
    page.conversation.conversationId = CONV_ID
    await page.load()
    await wait()

    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_2 } } })
    page.onReportInput({ detail: { value: 'Scenario C unsent draft' } })
    state.expired = true
    page.onShow()
    await wait()
    assert.ok(navLog.includes('reLaunch /pages/login/login'))
    assert.equal((storage['awd.personalReportDraft'] as any)?.description, 'Scenario C unsent draft')

    state.expired = false
    await accountLogin('13800000071', 'pass')
    const reopened = makePage()
    reopened.onLoad()
    reopened.onShow()
    await wait()
    assert.equal(reopened.data.reportOpen, true)
    assert.equal(reopened.data.reportDescription, 'Scenario C unsent draft')
  }

  // Scenario D: Tap Login -> Back without login -> edit text -> background/foreground triggers 4010 -> relogin restores EDITED text.
  {
    const { page, makePage, setHandler } = createFixture()
    const state = { expired: false, userId: 71 }
    setHandler(makeServer(state))
    page.restored = false
    page.conversation = new PersonalConversation()
    page.conversation.conversationId = CONV_ID
    await page.load()
    await wait()

    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_2 } } })
    page.onReportInput({ detail: { value: 'draft before back' } })
    state.expired = true
    await page.onSubmitReport()
    page.onReportLogin()
    page.onShow() // Back without login: returningFromReportLogin skips load()
    await wait()
    assert.equal(page.data.reportOpen, true)

    page.onReportInput({ detail: { value: 'draft edited after back' } })
    page.onShow() // Next foreground triggers load() -> 4010 auto redirect
    await wait()

    state.expired = false
    await accountLogin('13800000071', 'pass')
    const reopened = makePage()
    reopened.onLoad()
    reopened.onShow()
    await wait()
    assert.equal(reopened.data.reportOpen, true)
    assert.equal(reopened.data.reportDescription, 'draft edited after back')

    // Scenario E: User taps Cancel on the auto-opened sheet -> next page open must NOT auto-open again,
    // while manually opening Answer 2 still preserves the draft.
    reopened.onCloseReport()
    assert.equal(reopened.data.reportOpen, false)
    const reopenedAgain = makePage()
    reopenedAgain.onLoad()
    reopenedAgain.onShow()
    await wait()
    assert.equal(reopenedAgain.data.reportOpen, false, 'cancelled restored draft must not auto-open on subsequent page opens')
    reopenedAgain.onOpenReport({ currentTarget: { dataset: { requestId: REQ_2 } } })
    assert.equal(reopenedAgain.data.reportOpen, true)
    assert.equal(reopenedAgain.data.reportDescription, 'draft edited after back')
  }
})

test('signed-out page open deletes expired (>24h) report draft while preserving fresh (<24h) draft', () => {
  const { makePage, storage } = createFixture()
  // Expired draft (>24h) while signed out -> deleted on signed-out page open (Scenario G).
  savePendingReportDraft({ conversationId: CONV_ID, requestId: REQ_1, description: 'stale 25h draft' }, Date.now() - 25 * 60 * 60 * 1000)
  delete storage['awd.session']
  const guestExpired = makePage()
  guestExpired.onLoad()
  guestExpired.onShow()
  assert.equal(storage['awd.personalReportDraft'], undefined)

  // Fresh draft (<24h) while signed out (e.g. immediately after 4010 cleared session) -> preserved for same-account relogin.
  storage['awd.session'] = 'temp-sess'
  savePendingReportDraft({ conversationId: CONV_ID, requestId: REQ_1, description: 'fresh draft' }, Date.now() - 5 * 60 * 1000)
  delete storage['awd.session']
  const guestFresh = makePage()
  guestFresh.onLoad()
  guestFresh.onShow()
  assert.equal((storage['awd.personalReportDraft'] as any)?.description, 'fresh draft')
})

test('round 3 mutation guards: wxPhoneLogin prune, direct foreign read, missing history answer, onNewChat clear, omitted answer pairing, and accept own requestId', async () => {
  // 1. wxPhoneLogin as different user deletes foreign draft; same user preserves it.
  {
    const { storage, setHandler } = createFixture()
    savePendingReportDraft({ conversationId: CONV_ID, requestId: REQ_1, description: 'user 71 phone draft' })
    setHandler(opts => {
      if (opts.url.endsWith('/api/auth/wx-phone-login')) {
        opts.success({ statusCode: 200, data: { code: 0, data: { sessionId: 'wx-sess-71', isNewUser: false, user: { id: 71, username: 'u71', displayName: 'U71' } } } })
        return
      }
      opts.success({ statusCode: 200, data: { code: 0, data: {} } })
    })
    await wxPhoneLogin('phone-code-1', 'login-code-1')
    assert.equal((storage['awd.personalReportDraft'] as any)?.description, 'user 71 phone draft')

    setHandler(opts => {
      if (opts.url.endsWith('/api/auth/wx-phone-login')) {
        opts.success({ statusCode: 200, data: { code: 0, data: { sessionId: 'wx-sess-72', isNewUser: false, user: { id: 72, username: 'u72', displayName: 'U72' } } } })
        return
      }
      opts.success({ statusCode: 200, data: { code: 0, data: {} } })
    })
    await wxPhoneLogin('phone-code-2', 'login-code-2')
    assert.equal(storage['awd.personalReportDraft'], undefined)
  }

  // 2. readPendingReportDraft directly rejects and deletes foreign-account draft.
  {
    const { storage, setUser } = createFixture()
    savePendingReportDraft({ conversationId: CONV_ID, requestId: REQ_1, description: 'belongs to 71' })
    setUser(72)
    assert.equal(readPendingReportDraft(), undefined)
    assert.equal(storage['awd.personalReportDraft'], undefined)
  }

  // 3. restoreRemote clears stored draft when its requestId is missing from history.
  {
    const { page, storage, setHandler } = createFixture()
    savePendingReportDraft({ conversationId: CONV_ID, requestId: '99999999-9999-4999-8999-999999999999', description: 'orphan draft' })
    page.restoreLocal()
    setHandler(opts => {
      if (opts.url.includes('/assistant/conversations/')) {
        opts.success({
          statusCode: 200,
          data: {
            code: 0,
            data: {
              conversationId: CONV_ID,
              messages: [
                { role: 'user', content: 'Q1', requestId: REQ_1 },
                { role: 'assistant', content: 'A1' },
              ],
            },
          },
        })
        return
      }
      opts.success({ statusCode: 200, data: { code: 0, data: [] } })
    })
    await page.restoreRemote()
    assert.equal(page.data.reportOpen, false)
    assert.equal(page.data.reportDescription, '')
    assert.equal(storage['awd.personalReportDraft'], undefined)
  }

  // 4. onNewChat deletes persisted report draft.
  {
    const { page, storage } = createFixture()
    savePendingReportDraft({ conversationId: CONV_ID, requestId: REQ_1, description: 'cleared by new chat' })
    page.onNewChat()
    assert.equal(storage['awd.personalReportDraft'], undefined)
  }

  // 5. displayMessages does not bleed requestId across omitted assistant answers, consecutive assistant messages, or onto unnumbered turns.
  {
    const { page, setHandler } = createFixture()
    page.conversation = new PersonalConversation()
    page.conversation.conversationId = CONV_ID
    setHandler(opts => {
      if (opts.url.includes('/assistant/conversations/')) {
        opts.success({
          statusCode: 200,
          data: {
            code: 0,
            data: {
              conversationId: CONV_ID,
              messages: [
                { role: 'user', content: 'Q1', requestId: REQ_1 },
                { role: 'assistant', content: 'A1' },
                { role: 'assistant', content: 'A1-extra' },
                { role: 'user', content: 'Q2-omitted', requestId: REQ_2 },
                { role: 'user', content: 'Q4-no-id' },
                { role: 'assistant', content: 'A4-no-id' },
                { role: 'user', content: 'Q3', requestId: REQ_3 },
                { role: 'assistant', content: 'A3' },
              ],
            },
          },
        })
        return
      }
      opts.success({ statusCode: 200, data: { code: 0, data: [] } })
    })
    await page.restoreRemote()
    const byContent = Object.fromEntries(page.data.messages.map((m: any) => [m.content, m.requestId]))
    assert.equal(byContent['A1'], REQ_1)
    assert.equal(byContent['A1-extra'], undefined)
    assert.equal(byContent['A4-no-id'], undefined)
    assert.equal(byContent['A3'], REQ_3)
  }

  // 6. PersonalConversation.accept attaches reply.requestId directly on both user and assistant messages.
  {
    const conv = new PersonalConversation()
    const q = conv.question('Direct question', () => REQ_3)
    assert.equal(conv.accept({ conversationId: CONV_ID, requestId: q.requestId, status: 'completed', answer: 'Direct answer', sources: [] }), true)
    assert.equal(conv.messages[0].requestId, REQ_3)
    assert.equal(conv.messages[1].requestId, REQ_3)
  }
})

test('submit success deletes matching draft even after page unload or session loss, without deleting another draft', async () => {
  const wait = () => new Promise(r => setTimeout(r, 20))

  // K1: page unloads while report submit is in flight -> server accepts -> matching draft is deleted so reopening does not pop up sent text.
  {
    const { page, makePage, storage, setHandler } = createFixture()
    const held: any[] = []
    setHandler(opts => {
      if (opts.url.endsWith('/api/feedback')) { held.push(opts); return }
      if (opts.url.endsWith('/assistant/status')) { opts.success({ statusCode: 200, data: { code: 0, data: { enabled: true, backupEnabled: true, subscriptionActive: true, summaryCount: 1 } } }); return }
      if (opts.url.endsWith('/calendar/events')) { opts.success({ statusCode: 200, data: { code: 0, data: { enabled: false, subscriptionActive: true, events: [] } } }); return }
      if (opts.url.includes('/assistant/conversations/')) {
        opts.success({ statusCode: 200, data: { code: 0, data: { conversationId: CONV_ID, messages: [{ role: 'user', content: 'Q1', requestId: REQ_1 }, { role: 'assistant', content: 'A1' }] } } })
        return
      }
      opts.success({ statusCode: 200, data: { code: 0, data: [] } })
    })
    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
    page.onReportInput({ detail: { value: 'Sent before unload' } })
    const submitting = page.onSubmitReport()
    assert.equal(held.length, 1)
    page.onUnload()
    held[0].success({ statusCode: 200, data: { code: 0, data: { id: 951 } } })
    await submitting
    assert.equal(storage['awd.personalReportDraft'], undefined)

    const reopened = makePage()
    reopened.onLoad()
    reopened.onShow()
    await wait()
    assert.equal(reopened.data.reportOpen, false)
    assert.equal(reopened.data.reportDescription, '')
  }

  // K2: session disappears while report submit is in flight -> server accepts -> matching draft is deleted.
  {
    const { page, storage, setHandler, setSession } = createFixture()
    const held: any[] = []
    setHandler(opts => { held.push(opts) })
    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
    page.onReportInput({ detail: { value: 'Sent before session cleared' } })
    const submitting = page.onSubmitReport()
    assert.equal(held.length, 1)
    setSession(null)
    held[0].success({ statusCode: 200, data: { code: 0, data: { id: 952 } } })
    await submitting
    assert.equal(storage['awd.personalReportDraft'], undefined)
  }

  // K3: submit success for REQ_1 must NOT delete a stored draft belonging to another requestId or conversationId.
  {
    const { page, storage, setHandler } = createFixture()
    const held: any[] = []
    setHandler(opts => {
      if (opts.url.endsWith('/api/feedback')) { held.push(opts); return }
      opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 953, status: 'NEW', aiContentReport: true }] } } })
    })
    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
    page.onReportInput({ detail: { value: 'Report for REQ_1' } })
    const submitting = page.onSubmitReport()
    // Another answer's draft is currently stored in local storage.
    storage['awd.personalReportDraft'] = {
      scope: 'https://addin.aiworkdeck.com:71',
      conversationId: CONV_ID,
      requestId: REQ_2,
      description: 'Draft for REQ_2 must stay',
      savedAt: Date.now(),
      autoOpened: false,
    }
    held[0].success({ statusCode: 200, data: { code: 0, data: { id: 953 } } })
    await submitting
    assert.equal((storage['awd.personalReportDraft'] as any)?.requestId, REQ_2)
    assert.equal((storage['awd.personalReportDraft'] as any)?.description, 'Draft for REQ_2 must stay')

    // Different conversationId with same requestId must also not be deleted.
    const OTHER_CONV = '99999999-9999-4999-8999-999999999991'
    page.data.reportSubmitted = false
    page.data.reportId = 0
    page.data.reportDescription = 'Second try'
    const submitting2 = page.onSubmitReport()
    storage['awd.personalReportDraft'] = {
      scope: 'https://addin.aiworkdeck.com:71',
      conversationId: OTHER_CONV,
      requestId: REQ_1,
      description: 'Other conversation draft must stay',
      savedAt: Date.now(),
      autoOpened: false,
    }
    held[1].success({ statusCode: 200, data: { code: 0, data: { id: 954 } } })
    await submitting2
    assert.equal((storage['awd.personalReportDraft'] as any)?.conversationId, OTHER_CONV)
  }

  // K4: the account changed while the report was in flight; the new account's draft stays even with the same conversation and request.
  {
    const { page, storage, setHandler, setSession, setUser } = createFixture()
    const held: any[] = []
    setHandler(opts => { held.push(opts) })
    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
    page.onReportInput({ detail: { value: 'Report of account 71' } })
    const submitting = page.onSubmitReport()
    assert.equal(held.length, 1)
    setSession('session-72'); setUser(72)
    const other = { scope: 'https://addin.aiworkdeck.com:72', conversationId: CONV_ID, requestId: REQ_1, description: 'Draft of account 72', savedAt: Date.now(), autoOpened: false }
    storage['awd.personalReportDraft'] = other
    held[0].success({ statusCode: 200, data: { code: 0, data: { id: 955 } } })
    await submitting
    assert.deepEqual(storage['awd.personalReportDraft'], other)
  }
})

test('autoOpened marker works independently for auto-reopen without cancel and for typing then cancelling before reopen', async () => {
  const wait = () => new Promise(r => setTimeout(r, 25))
  const setupServer = (setHandler: any) => setHandler((opts: any) => {
    const ok = (data: any) => opts.success({ statusCode: 200, data: { code: 0, data } })
    if (opts.url.endsWith('/assistant/status')) return ok({ enabled: true, consentEnabled: true, backupEnabled: true, subscriptionActive: true, summaryCount: 1 })
    if (opts.url.endsWith('/calendar/events')) return ok({ enabled: false, subscriptionActive: true, events: [] })
    if (opts.url.endsWith('/desktop-copies')) return ok([])
    if (opts.url.includes('/assistant/conversations/')) {
      return ok({ conversationId: CONV_ID, messages: [{ role: 'user', content: 'Q1', requestId: REQ_1 }, { role: 'assistant', content: 'A1' }] })
    }
    return ok({})
  })

  // Case 2a: auto-opened once, user leaves WITHOUT tapping Cancel -> second reopen must NOT auto-open again, manual open still has draft.
  {
    const { page, makePage, setHandler } = createFixture()
    setupServer(setHandler)
    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
    page.onReportInput({ detail: { value: 'Auto-opened without cancel' } })

    const firstReopen = makePage()
    firstReopen.onLoad()
    firstReopen.onShow()
    await wait()
    assert.equal(firstReopen.data.reportOpen, true)
    assert.equal(firstReopen.data.reportDescription, 'Auto-opened without cancel')

    // Leave directly WITHOUT calling firstReopen.onCloseReport()
    const secondReopen = makePage()
    secondReopen.onLoad()
    secondReopen.onShow()
    await wait()
    assert.equal(secondReopen.data.reportOpen, false, 'leaving without cancel must not auto-open a second time')
    secondReopen.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
    assert.equal(secondReopen.data.reportDescription, 'Auto-opened without cancel')
  }

  // Case 2b: user types draft and taps Cancel -> first reopen must NOT auto-open, manual open still has draft.
  {
    const { page, makePage, setHandler } = createFixture()
    setupServer(setHandler)
    page.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
    page.onReportInput({ detail: { value: 'Typed then cancelled' } })
    page.onCloseReport()

    const reopened = makePage()
    reopened.onLoad()
    reopened.onShow()
    await wait()
    assert.equal(reopened.data.reportOpen, false, 'cancelling before leaving must prevent auto-open on reopen')
    reopened.onOpenReport({ currentTarget: { dataset: { requestId: REQ_1 } } })
    assert.equal(reopened.data.reportDescription, 'Typed then cancelled')
  }
})

test('composer enforces 8000-character server limit with clear warning and without silently truncating pasted text', async () => {
  const wxml = readFileSync(new URL('../miniprogram/pages/personal/personal.wxml', import.meta.url), 'utf8')
  assert.equal(wxml.includes('maxlength="12000"'), false, 'composer must not keep obsolete 12000 limit')
  assert.ok(wxml.includes('maxlength="-1"'), 'composer textarea must not silently truncate pasted text via native maxlength')
  assert.ok(wxml.includes('draftLimitError'), 'personal.wxml must render clear over-limit prompt')

  const { page, calls, setHandler } = createFixture()
  setLocale('zh-Hans')
  page.data.assistantAllowed = true
  setHandler(opts => {
    if (opts.url.endsWith('/auth/me')) { opts.success({ statusCode: 200, data: { code: 0, data: { id: 71 } } }); return }
    if (opts.url.endsWith('/billing/cloud-state')) { opts.success({ statusCode: 404, data: {} }); return }
    if (opts.url.endsWith('/assistant/chat')) {
      opts.success({ statusCode: 200, data: { code: 0, data: { status: 'completed', requestId: opts.data.requestId, conversationId: CONV_ID, answer: 'OK', sources: [] } } })
      return
    }
    opts.success({ statusCode: 200, data: { code: 0, data: {} } })
  })

  // Pasting 8001 chars keeps full text intact (no silent truncation), displays clear prompt, and blocks send.
  const over = '测'.repeat(8001)
  page.onInput({ detail: { value: over } })
  assert.equal(page.data.draft.length, 8001)
  assert.equal(page.data.draftOverLimit, true)
  assert.ok(page.data.draftLimitError.includes('8000') && page.data.draftLimitError.includes('8001'))
  await page.onSend()
  assert.equal(calls.filter(c => c.url.endsWith('/assistant/chat')).length, 0)

  // Trimming to exactly 8000 chars (even with surrounding spaces, matching server trim() before length check) clears warning and allows send.
  const exact = '  ' + '测'.repeat(8000) + '  '
  page.onInput({ detail: { value: exact } })
  assert.equal(page.data.draftOverLimit, false)
  assert.equal(page.data.draftLimitError, '')
  await page.onSend()
  assert.equal(calls.filter(c => c.url.endsWith('/assistant/chat')).length, 1)
})
