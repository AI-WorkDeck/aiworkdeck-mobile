// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { PersonalConversation } from '../miniprogram/utils/personal.ts'
import { reportAssistant, assistantReport } from '../miniprogram/utils/api.ts'
import { setLocale, t } from '../miniprogram/utils/i18n.ts'

let definition: any
;(globalThis as any).Page = (value: any) => { definition = value }
await import('../miniprogram/pages/personal/personal.ts')

const CONV_ID = '65ef7d42-15a8-4c26-a781-12b146662a5b'

function createFixture() {
  let session: string | null = 'synthetic-session'
  const calls: any[] = []
  let handler: (opts: any) => void = (opts) => opts.fail()
  ;(globalThis as any).wx = {
    getStorageSync: (key: string) => key === 'awd.session' ? session : key === 'awd.user' ? { id: 71 } : undefined,
    setStorageSync() {},
    removeStorageSync() {},
    reLaunch() {},
    getSystemInfoSync: () => ({ language: 'zh_CN', windowWidth: 375, windowHeight: 812 }),
    getAppBaseInfo: () => ({ language: 'zh_CN' }),
    request(opts: any) {
      calls.push(opts)
      handler(opts)
    },
  }
  ;(globalThis as any).getApp = () => ({ globalData: { metrics: { navTotalHeight: 64, statusBarHeight: 20, navContentHeight: 44, bottomInset: 0 } } })
  const page = {
    ...definition,
    data: structuredClone(definition.data),
    conversation: new PersonalConversation(),
    active: true,
    session,
    reportedConversationId: '',
    reportConversationScope: '',
    answerReports: {},
    setData(value: any) { Object.assign(this.data, value) },
  }
  page.conversation.conversationId = CONV_ID
  page.conversation.messages = [
    { role: 'user', content: 'Synthetic question' },
    { role: 'assistant', content: 'PRIVATE CHAT MUST NOT BE SENT' },
  ]
  page.data.conversationId = CONV_ID
  page.data.messages = structuredClone(page.conversation.messages)
  page.data.status = { enabled: true, subscriptionActive: true, backupEnabled: true, summaryCount: 1 }
  return {
    page,
    calls,
    setHandler(fn: (opts: any) => void) { handler = fn },
    setSession(next: string | null) { session = next },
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

test('personal.wxml renders per-answer AI label and report button on every assistant message without native text selection', () => {
  const wxml = readFileSync(new URL('../miniprogram/pages/personal/personal.wxml', import.meta.url), 'utf8')
  const assistantBlockMatch = /<block wx:if="\{\{item\.role === 'assistant'\}\}">([\s\S]*?)<\/block>/.exec(wxml)
  assert.ok(assistantBlockMatch, 'expected dedicated assistant message block inside messages loop')
  const assistantBlock = assistantBlockMatch[1]

  // Must fail if the AI-generated label is removed.
  assert.match(assistantBlock, /class="ai-label"[^>]*>\{\{labels\.aiGenerated\}\}<\/text>/)
  // Must fail if the per-answer report button is removed or stops passing data-index.
  assert.match(assistantBlock, /data-index="\{\{index\}\}"[^>]*bindtap="onOpenReport"[^>]*>[\s\S]*?\{\{labels\.reportTitle\}\}[\s\S]*?<\/button>/)
  // Assistant reply text must not be natively selectable (prevents copying without the AI notice, matching iOS/Android/Harmony).
  const assistantTextTag = /<text[^>]*>\{\{item\.content\}\}<\/text>/.exec(assistantBlock)
  assert.ok(assistantTextTag, 'expected assistant text element')
  assert.doesNotMatch(assistantTextTag[0], /\b(selectable|user-select)\b/)

  // User messages stay selectable.
  assert.match(wxml, /<text wx:else[^>]*selectable[^>]*>\{\{item\.content\}\}<\/text>/)

  // Report sheet contains privacy notice, fixed textarea, submit, login fallback, error retry, sent confirmation and progress refresh.
  assert.match(wxml, /wx:if="\{\{reportOpen\}\}"/)
  assert.match(wxml, /\{\{labels\.reportConversation\}\}/)
  assert.match(wxml, /\{\{labels\.reportPrivacy\}\}/)
  assert.match(wxml, /<textarea[^>]*class="report-input"[^>]*\bfixed\b[^>]*bindinput="onReportInput"/)
  assert.match(wxml, /bindtap="onSubmitReport"/)
  assert.match(wxml, /bindtap="onGuestLogin"[^>]*>[\s\S]*?\{\{labels\.login\}\}/)
  assert.match(wxml, /\{\{labels\.reportSent\}\}/)
  assert.match(wxml, /bindtap="onRefreshReportProgress"/)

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

  page.onOpenReport()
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
  page.onOpenReport()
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
    page.onOpenReport()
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

  page.onOpenReport()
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

test('account change during in-flight report discards late response and new chat resets report state', async () => {
  const { page, calls, setHandler, setSession } = createFixture()
  let hold: any
  setHandler(opts => { hold = opts })

  page.onOpenReport()
  page.onReportInput({ detail: { value: 'Synthetic issue' } })
  const pending = page.onSubmitReport()
  assert.equal(page.data.reporting, true)
  // Duplicate tap while in flight does not send a second POST.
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
  page.answerReports = { [`${CONV_ID}:1`]: { description: 'Draft', reportId: 300, submitted: true, progress: null, error: '', needsLogin: false, progressError: '', progressNeedsLogin: false } }
  page.onNewChat()
  assert.equal(page.data.reportOpen, false)
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportId, 0)
  assert.equal(page.data.conversationId, '')
  assert.equal(page.reportConversationScope, '')
  assert.deepEqual(page.answerReports, {})
})

test('closing and reopening report sheet preserves unsent draft for the same account and conversation; clears on success or switch', async () => {
  const { page, setHandler, setSession } = createFixture()
  setHandler(opts => opts.fail())

  page.onOpenReport({ currentTarget: { dataset: { index: 1 } } })
  page.onReportInput({ detail: { value: 'Unsent draft text' } })
  // Close via cancel / mask before submitting.
  page.onCloseReport()
  assert.equal(page.data.reportOpen, false)
  page.onOpenReport({ currentTarget: { dataset: { index: 1 } } })
  assert.equal(page.data.reportDescription, 'Unsent draft text')
  assert.equal(page.data.reportCanSubmit, true)

  // Fail submission, close, reopen -> text still preserved.
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, false)
  assert.ok(page.data.reportError.length > 0)
  page.onCloseReport()
  page.onOpenReport({ currentTarget: { dataset: { index: 1 } } })
  assert.equal(page.data.reportDescription, 'Unsent draft text')
  assert.equal(page.data.reportCanSubmit, true)

  // Succeed -> draft cleared; changing conversation or account clears state.
  setHandler(opts => {
    if (opts.url.endsWith('/api/feedback')) opts.success({ statusCode: 200, data: { code: 0, data: { id: 401 } } })
    else opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 401, status: 'NEW', aiContentReport: true }] } } })
  })
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportDescription, '')

  // Switching to another conversation opens a blank form.
  const OTHER_CONV = '11111111-1111-4111-8111-111111111111'
  page.conversation.conversationId = OTHER_CONV
  page.data.conversationId = OTHER_CONV
  page.onCloseReport()
  page.onOpenReport({ currentTarget: { dataset: { index: 1 } } })
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportId, 0)
  assert.equal(page.data.reportDescription, '')

  // Switching account via onShow clears unsent draft.
  page.onReportInput({ detail: { value: 'Account A draft' } })
  page.onCloseReport()
  setSession('account-b')
  setHandler(opts => opts.success({ statusCode: 200, data: { code: 0, data: { enabled: false, backupEnabled: false, subscriptionActive: false, summaryCount: 0, events: [] } } }))
  page.onShow()
  assert.equal(page.data.reportDescription, '')
  assert.deepEqual(page.answerReports, {})
  page.onUnload()
})

test('each assistant answer in the same conversation tracks its own report state independently', async () => {
  const { page, calls, setHandler } = createFixture()
  page.conversation.messages = [
    { role: 'user', content: 'Q1' },
    { role: 'assistant', content: 'A1' },
    { role: 'user', content: 'Q2' },
    { role: 'assistant', content: 'A2' },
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

  // Report answer #1 (index 1).
  page.onOpenReport({ currentTarget: { dataset: { index: 1 } } })
  page.onReportInput({ detail: { value: 'Issue with answer 1' } })
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 501)
  page.onCloseReport()

  // Open report on answer #2 (index 3) -> MUST open a blank form, NOT show submitted!
  page.onOpenReport({ currentTarget: { dataset: { index: 3 } } })
  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportId, 0)
  assert.equal(page.data.reportDescription, '')
  assert.equal(page.data.reportCanSubmit, false)

  // Submit report on answer #2 -> sends a new POST /api/feedback.
  page.onReportInput({ detail: { value: 'Issue with answer 2' } })
  await page.onSubmitReport()
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 502)
  assert.equal(page.data.reportProgress?.response, 'Second handled')
  assert.equal(calls.filter(c => c.url.endsWith('/api/feedback')).length, 2)

  // Reopen answer #1 -> still remembers its own id 501.
  page.onCloseReport()
  page.onOpenReport({ currentTarget: { dataset: { index: 1 } } })
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 501)
})

test('late response from previous account cannot clear current account reporting or refreshing lock', async () => {
  const { page, setHandler, setSession } = createFixture()
  const held: any[] = []
  setHandler(opts => { held.push(opts) })

  // Account A starts submitting.
  page.onOpenReport({ currentTarget: { dataset: { index: 1 } } })
  page.onReportInput({ detail: { value: 'Account A issue' } })
  const pendingA = page.onSubmitReport()
  assert.equal(page.data.reporting, true)

  // Account B takes over the same page instance and starts its own submit.
  setSession('account-b')
  page.session = 'account-b'
  page.data.reporting = false
  page.data.reportSubmitted = false
  page.onOpenReport({ currentTarget: { dataset: { index: 1 } } })
  page.onReportInput({ detail: { value: 'Account B issue' } })
  const pendingB = page.onSubmitReport()
  assert.equal(page.data.reporting, true)
  assert.equal(held.length, 2)

  // Account A finishes late -> MUST NOT clear Account B's reporting lock!
  held[0].success({ statusCode: 200, data: { code: 0, data: { id: 601 } } })
  await pendingA
  assert.equal(page.data.reporting, true)
  assert.equal(page.data.reportSubmitted, false)

  // Account B finishes cleanly.
  setHandler(opts => opts.success({ statusCode: 200, data: { code: 0, data: { items: [{ id: 602, status: 'NEW', aiContentReport: true }] } } }))
  held[1].success({ statusCode: 200, data: { code: 0, data: { id: 602 } } })
  await pendingB
  assert.equal(page.data.reporting, false)
  assert.equal(page.data.reportSubmitted, true)
  assert.equal(page.data.reportId, 602)
})

test('HTTP 401 shows user-facing sign-in prompt with login entry while preserving typed text', async () => {
  const { page, setHandler } = createFixture()
  setLocale('zh-Hans')
  setHandler(opts => {
    opts.success({ statusCode: 401, data: { code: 1, message: '请先登录', data: {} } })
  })

  page.onOpenReport({ currentTarget: { dataset: { index: 1 } } })
  page.onReportInput({ detail: { value: 'Keep my report text' } })
  await page.onSubmitReport()

  assert.equal(page.data.reportSubmitted, false)
  assert.equal(page.data.reportError, t('error.signInRequired'))
  assert.equal(page.data.reportError.includes('401'), false)
  assert.equal(page.data.reportNeedsLogin, true)
  assert.equal(page.data.reportDescription, 'Keep my report text')

  // Same for expired session on progress refresh.
  page.data.reportSubmitted = true
  page.data.reportId = 701
  await page.onRefreshReportProgress()
  assert.equal(page.data.reportProgressError, t('error.signInRequired'))
  assert.equal(page.data.reportProgressNeedsLogin, true)
})
