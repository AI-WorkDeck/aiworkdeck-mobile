// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { PersonalConversation, personalCopyDestinations, desktopCopyNeedsUpgrade } from '../miniprogram/utils/personal.ts'
import { t } from '../miniprogram/utils/i18n.ts'
let definition: any
;(globalThis as any).Page = (value: any) => { definition = value }
await import('../miniprogram/pages/personal/personal.ts')

function fixture() {
  let session = 'synthetic-account'
  let fail = true
  const calls: any[] = []
  let held: any
  ;(globalThis as any).wx = {
    getStorageSync: (key: string) => key === 'awd.session' ? session : undefined,
    removeStorageSync() {},
    setStorageSync() {},
    request(opts: any) {
      if (opts.url.endsWith('/auth/me')) { opts.success({statusCode:200,data:{code:0,data:{id:71}}}); return }
      if (opts.url.endsWith('/billing/cloud-state')) { opts.success({statusCode:404,data:{}}); return }
      calls.push(opts)
      if (opts.url.endsWith('/assistant/chat')) {
        if (fail) return opts.fail()
        held = opts
        return
      }
      const data = opts.url.endsWith('/assistant/status') ? { enabled: false, backupEnabled: true, subscriptionActive: true, summaryCount: 0 } : { enabled: false, subscriptionActive: true, events: [] }
      opts.success({ statusCode: 200, data: { code: 0, data } })
    },
  }
  const page = { ...definition, data: structuredClone(definition.data), conversation: new PersonalConversation(), active: true, session,
    setData(value: any) { Object.assign(this.data, value) } }
  page.data.status = { enabled: true, subscriptionActive: true, backupEnabled: true, summaryCount: 2 }
  page.data.draft = 'Synthetic question'
  return { page, calls, succeed() { fail = false }, changeAccount() { session = 'other-account' }, complete() { held.success({ statusCode: 200, data: { code: 0, data: { status: 'completed', requestId: held.data.requestId, conversationId: 'conversation', answer: 'Answer', sources: [] } } }) } }
}
test('failed transport preserves draft and repeats the same request UUID without a project selection', async () => {
  const { page, calls, succeed, complete } = fixture()
  await page.onSend()
  assert.equal(page.data.draft, 'Synthetic question')
  assert.equal(page.data.busy, false)
  const id = calls[0].data.requestId
  succeed()
  const pending = page.onSend()
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(calls[1].data.requestId, id)
  assert.equal(calls[1].data.projectKey, undefined)
  complete(); await pending
  assert.equal(page.data.draft, '')
  assert.equal(page.data.messages.length, 2)
  assert.equal(calls[1].timeout, 240000)
})
test('late response after account switch cannot publish the former answer', async () => {
  const { page, succeed, changeAccount, complete } = fixture(); succeed()
  const pending = page.onSend(); await new Promise(resolve => setImmediate(resolve)); changeAccount(); complete(); await pending
  assert.equal(page.data.messages.length, 0)
})
test('assistant disable clears current conversation only after settings succeeds', async () => {
  const { page } = fixture()
  page.data.messages = [{ role: 'user', content: 'Private' }]
  page.conversation.question('Private', () => 'pending')
  await page.onConsent({ currentTarget: { dataset: { feature: 'assistant', enabled: false } } })
  assert.equal(page.data.messages.length, 0)
  assert.equal(page.data.draft, '')
  assert.equal(page.conversation.pending, undefined)
})
test('assistant disable also clears the over-limit warning when the status refresh then fails', async () => {
  const { page } = fixture()
  page.onInput({ detail: { value: '测'.repeat(8100) } })
  assert.equal(page.data.draftOverLimit, true)
  const request = (globalThis as any).wx.request
  ;(globalThis as any).wx.request = (opts: any) => opts.url.endsWith('/assistant/status') ? opts.fail() : request(opts)
  await page.onConsent({ currentTarget: { dataset: { feature: 'assistant', enabled: false } } })
  assert.equal(page.data.draft, '')
  assert.equal(page.data.draftOverLimit, false)
  assert.equal(page.data.draftLimitError, '')
})
const turnOn = { currentTarget: { dataset: { feature: 'assistant', enabled: true } } }
test('turning the assistant on shows the four parts and sends nothing until the user agrees', async () => {
  const { page, calls } = fixture()
  const opened: string[] = []
  ;(globalThis as any).wx.navigateTo = (opts: any) => { opened.push(opts.url) }
  await page.onConsent(turnOn)
  assert.equal(page.data.consentOpen, true)
  assert.deepEqual(page.data.consentSections, ['content', 'processor', 'billing', 'off'].map(part => ({
    title: t(`personal.assistantConsent.${part}.title`),
    text: t(part === 'content' ? 'personal.assistantConsent.content' : part === 'processor' ? 'personal.assistantConsent.processor.cn' : `personal.assistantConsent.${part}`),
  })))
  page.onConsentPrivacy()
  assert.deepEqual(opened, ['/pages/legal/legal?kind=privacy&region=cn'])
  page.onConsentDecline()
  assert.equal(page.data.consentOpen, false)
  await page.onConsentAgree()
  assert.equal(calls.length, 0)

  await page.onConsent(turnOn)
  await page.onConsentAgree()
  assert.equal(page.data.consentOpen, false)
  const writes = calls.filter(call => call.method !== 'GET')
  assert.equal(writes.length, 1)
  assert.ok(writes[0].url.endsWith('/assistant/settings'))
  assert.equal(writes[0].method, 'PUT')
  assert.equal(writes[0].data.enabled, true)
})
/** Answers the assistant's settings request and its status request separately; undefined means the request fails. */
function answerAssistant(replies: { settings?: object; status?: object }) {
  const request = (globalThis as any).wx.request
  ;(globalThis as any).wx.request = (opts: any) => {
    const feature = opts.url.endsWith('/assistant/settings') ? 'settings' : opts.url.endsWith('/assistant/status') ? 'status' : undefined
    if (!feature) return request(opts)
    const data = replies[feature]
    return data ? opts.success({ statusCode: 200, data: { code: 0, data } }) : opts.fail()
  }
}
const assistantOff = { enabled: false, consentEnabled: false, subscriptionActive: true, backupEnabled: true, summaryCount: 0 }
const assistantOn = { ...assistantOff, enabled: true, consentEnabled: true, summaryCount: 5 }
test('when turning the assistant on fails it stays off and the reason is shown', async () => {
  const { page } = fixture()
  page.data.status = assistantOff
  answerAssistant({ status: assistantOff })
  await page.onConsent(turnOn); await page.onConsentAgree()
  assert.equal(page.data.status.enabled, false)
  assert.equal(page.data.error, t('error.unreachable'))
  assert.equal(page.data.loading, false)
})
test('the assistant shows as on or off as the server saved it, even when the status refresh then fails', async () => {
  const { page } = fixture()
  page.data.status = assistantOff
  answerAssistant({ settings: assistantOn })
  await page.onConsent(turnOn); await page.onConsentAgree()
  assert.deepEqual(page.data.status, assistantOn)
  assert.equal(page.data.assistantAllowed, true)
  assert.equal(page.data.summary, t('personal.summaries', { count: 5 }))
  assert.equal(page.data.error, t('error.unreachable'))

  const off = fixture().page
  answerAssistant({ settings: assistantOff })
  await off.onConsent({ currentTarget: { dataset: { feature: 'assistant', enabled: false } } })
  assert.deepEqual(off.data.status, assistantOff)
  assert.equal(off.data.error, t('error.unreachable'))
})
test('an answer given after the account changed is not saved for the new account', async () => {
  const { page, calls, changeAccount } = fixture()
  await page.onConsent(turnOn); changeAccount(); await page.onConsentAgree()
  assert.equal(calls.length, 0)
})
test('the answers stay outside the scrolling text and the texts are readable by a screen reader', () => {
  const wxml = readFileSync(new URL('../miniprogram/pages/personal/personal.wxml', import.meta.url), 'utf8')
  const body = wxml.indexOf('class="consent-body"'), actions = wxml.indexOf('class="consent-actions"')
  assert.ok(body > 0 && body < wxml.indexOf('onConsentPrivacy') && wxml.indexOf('onConsentPrivacy') < actions)
  assert.ok(actions < wxml.indexOf('bindtap="onConsentAgree"') && wxml.includes('bindtap="onConsentDecline"'))
  const wxss = readFileSync(new URL('../miniprogram/pages/personal/personal.wxss', import.meta.url), 'utf8')
  assert.match(wxss, /\.consent-body \{[^}]*overflow-y: auto/)
  assert.match(wxss, /\.consent-actions \{ flex-shrink: 0/)
})

// WeChat's style compiler rejects the universal selector, and one such rule stops every page from opening.
test('mini program styles never use the universal selector', () => {
  const root = new URL('../miniprogram/', import.meta.url)
  const files = readdirSync(root, { recursive: true, encoding: 'utf8' }).filter(name => name.endsWith('.wxss'))
  assert.ok(files.length > 10)
  for (const name of files) {
    const css = readFileSync(new URL(name, root), 'utf8').replace(/\/\*[\s\S]*?\*\//g, '')
    for (const [, selector] of css.matchAll(/([^{};]+)\{/g)) assert.ok(!selector.includes('*'), `${name}: ${selector.trim()}`)
  }
})
test('disabled assistant never sends entered text', async () => {
  const { page, calls } = fixture(); page.data.status.enabled = false
  await page.onSend(); assert.equal(calls.length, 0)
})

test('restart recovers original pending result and history with GET only', async () => {
  const { page } = fixture()
  const requests: string[] = []
  const stored = { scope: 'https://addin.aiworkdeck.com:71', pending: { message: 'Synthetic question', requestId: 'persisted-id' } }
  ;(globalThis as any).wx = {
    getStorageSync: (key: string) => key === 'awd.session' ? 'synthetic-account' : key === 'awd.user' ? { id: 71 } : key === 'awd.personalConversation' ? stored : undefined,
    setStorageSync() {},
    request(opts: any) {
      if (opts.url.endsWith('/auth/me')) { opts.success({statusCode:200,data:{code:0,data:{id:71}}}); return }
      if (opts.url.endsWith('/billing/cloud-state')) { opts.success({statusCode:404,data:{}}); return }
      requests.push(opts.method + ' ' + opts.url)
      const data = opts.url.includes('/requests/') ? { status: 'completed', conversationId: 'conversation', requestId: 'persisted-id', answer: 'Recovered', sources: [] }
        : { conversationId: 'conversation', messages: [{ role: 'user', content: 'Synthetic question' }, { role: 'assistant', content: 'Recovered' }] }
      opts.success({ statusCode: 200, data: { code: 0, data } })
    },
  }
  page.restoreLocal()
  assert.equal(page.data.draft, 'Synthetic question')
  await page.restoreRemote()
  assert.equal(page.conversation.pending, undefined)
  assert.equal(page.data.messages[1].content, 'Recovered')
  assert.ok(requests.every(url => url.startsWith('GET ')))
  assert.ok(requests[0].endsWith('/requests/persisted-id'))
})

// The server finished the question and the connection broke before its answer: the page says so, sends nothing again,
// and the next refresh finds the one that was done.
test('a question done before the connection broke is found by a refresh, not asked again', async () => {
  const { page } = fixture()
  const posts: any[] = []
  const done = new Map<string, string>()
  ;(globalThis as any).wx.request = (opts: any) => {
    const ok = (data: unknown) => opts.success({ statusCode: 200, data: { code: 0, data } })
    if (opts.url.endsWith('/auth/me')) return ok({ id: 71 })
    if (opts.url.endsWith('/billing/cloud-state')) return opts.success({ statusCode: 404, data: {} })
    if (opts.url.endsWith('/assistant/chat')) {
      posts.push(opts.data); done.set(opts.data.requestId, opts.data.message)
      return opts.success({ statusCode: 502, data: { code: 502, reason: 'maybe_processed', message: 'server text' } })
    }
    if (opts.url.endsWith('/assistant/status')) return ok({ enabled: true, subscriptionActive: true, backupEnabled: true, summaryCount: 0 })
    if (opts.url.endsWith('/calendar/events')) return ok({ enabled: false, subscriptionActive: true, events: [] })
    const id = opts.url.split('/requests/')[1]
    if (id) return done.has(id) ? ok({ status: 'completed', conversationId: 'conversation', requestId: id, answer: 'Answer', sources: [] }) : opts.success({ statusCode: 404, data: {} })
    if (opts.url.endsWith('/desktop-copies')) return ok([])
    ok({ conversationId: 'conversation', messages: [...done.values()].flatMap(q => [{ role: 'user', content: q }, { role: 'assistant', content: 'Answer' }]) })
  }
  await page.load() // an ordinary visit: nothing is waiting, and the page counts as restored
  page.data.draft = 'Synthetic question'
  await page.onSend()
  assert.equal(page.data.error, t('error.maybeProcessed'))
  assert.equal(page.data.draft, 'Synthetic question')
  assert.equal(page.conversation.pending.requestId, posts[0].requestId)
  await new Promise(resolve => setTimeout(resolve, 50))
  assert.equal(posts.length, 1, 'nothing is sent again by itself')
  await page.load()
  assert.deepEqual(page.data.messages.map((m: any) => m.content), ['Synthetic question', 'Answer'])
  assert.deepEqual([page.data.error, page.data.draft, page.conversation.pending], ['', '', undefined])
  assert.deepEqual([posts.length, done.size], [1, 1])
})

// Refresh beside Retry under that sentence: it only reads, and anything but the answer leaves everything as it was.
test('refresh after a 502 only reads: kept when not found or failed, one read per tap, the answer when it is done', async () => {
  const wxml = readFileSync(new URL('../miniprogram/pages/personal/personal.wxml', import.meta.url), 'utf8')
  assert.match(wxml, /<button wx:if="\{\{error === labels\.maybeProcessed\}\}"[^>]*disabled="\{\{loading \|\| busy\}\}"[^>]*bindtap="onCheckAgain">\{\{labels\.refresh\}\}<\/button>\s*<button[^>]*bindtap="onRetry"/)
  const { page } = fixture()
  const posts: any[] = [], reads: string[] = []
  let answer: 'missing' | 'down' | 'offline' | 'done' = 'missing'
  ;(globalThis as any).wx.request = (opts: any) => {
    const ok = (data: unknown) => opts.success({ statusCode: 200, data: { code: 0, data } })
    if (opts.url.endsWith('/auth/me')) return ok({ id: 71 })
    if (opts.url.endsWith('/assistant/chat')) { posts.push(opts.data); return opts.success({ statusCode: 502, data: { code: 502, reason: 'maybe_processed', message: 'server text' } }) }
    if (opts.url.endsWith('/desktop-copies')) return ok([])
    const id = opts.url.split('/requests/')[1]
    if (!id) return ok({ conversationId: 'conversation', messages: [{ role: 'user', content: 'Synthetic question' }, { role: 'assistant', content: 'Answer' }] })
    reads.push(id)
    if (answer === 'offline') return opts.fail({ errMsg: 'request:fail' })
    if (answer === 'done') return ok({ status: 'completed', conversationId: 'conversation', requestId: id, answer: 'Answer', sources: [] })
    return opts.success({ statusCode: answer === 'down' ? 503 : 404, data: {} })
  }
  page.data.draft = 'Synthetic question'
  await page.onSend()
  const id = posts[0].requestId
  page.data.draft = 'Something typed since'
  for (answer of ['missing', 'down', 'offline'] as const) {
    reads.length = 0
    await Promise.all([page.onCheckAgain(), page.onCheckAgain(), page.onCheckAgain()])
    assert.deepEqual(reads, [id], answer)
    assert.deepEqual([page.data.error, page.data.draft, page.conversation.pending.requestId, page.data.busy], [t('error.maybeProcessed'), 'Something typed since', id, false], answer)
  }
  answer = 'done'
  await page.onCheckAgain()
  assert.deepEqual(page.data.messages.map((m: any) => m.content), ['Synthetic question', 'Answer'])
  assert.deepEqual([page.data.error, page.data.draft, page.conversation.pending], ['', 'Something typed since', undefined])
  assert.equal(posts.length - 1, 0, 'refresh sends no question')
})

test('copy uses cloud location ID, preserves source history and requires confirmation', async () => {
  const { page } = fixture()
  page.conversation.conversationId = 'source-id'
  page.conversation.messages = [{ role: 'user', content: 'Keep original' }]
  const calls: any[] = []
  let confirmed = false
  ;(globalThis as any).wx = {
    getStorageSync: (key: string) => key === 'awd.session' ? 'synthetic-account' : undefined,
    setStorageSync() {},
    showModal: async () => ({ confirm: confirmed }),
    request(opts: any) {
      if (opts.url.endsWith('/auth/me')) { opts.success({statusCode:200,data:{code:0,data:{id:71}}}); return }
      if (opts.url.endsWith('/billing/cloud-state')) { opts.success({statusCode:404,data:{}}); return }
      calls.push(opts)
      const data = opts.url.endsWith('/catalog') ? [
        { projectUid: 'formal-uid', name: 'Same name', projectType: 'BLANK', locations: [{ kind: 'desktop', deviceId: 'd', key: '999' }, { kind: 'cloud', deviceId: 'cloud', key: '71' }] },
        { projectUid: 'scratch-uid', name: 'Same name', projectType: 'SCRATCH', locations: [{ kind: 'cloud', deviceId: 'cloud', key: '72' }] },
        { projectUid: 'archive-uid', name: 'Archive', locations: [{ kind: 'cloud', deviceId: 'cloud', key: '73', archiveOnly: true }] },
      ] : { mode: 'copy', sourcePreserved: true, filesCopied: false, sourceConversationId: 'source-id', targetProjectId: 71, conversationId: 'new-id', messageCount: 1 }
      opts.success({ statusCode: 200, data: opts.url.endsWith('/catalog') ? data : { code: 0, data } })
    },
  }
  await page.onPrepareCopy()
  assert.equal(page.data.copyTargets.length, 1)
  await page.onCopy({ detail: { value: '0' } })
  assert.equal(calls.length, 1)
  confirmed = true
  await page.onCopy({ detail: { value: '0' } })
  assert.equal(calls[1].data.targetProjectId, 71)
  assert.ok(calls[1].url.endsWith('/assistant/conversations/source-id/copy-to-project'))
  assert.equal(page.conversation.conversationId, 'source-id')
  assert.equal(page.conversation.messages[0].content, 'Keep original')
  assert.ok(page.data.copySuccess)
})

test('account switch during copy confirmation never sends the prior conversation', async () => {
  const { page, changeAccount, calls } = fixture()
  page.conversation.conversationId = 'source-id'
  page.data.copyTargets = personalCopyDestinations([{ deviceId: 'cloud', deviceName: null, key: '71', name: 'Target', locations: [{ kind: 'cloud', deviceId: 'cloud', key: '71' }] }], 'Cloud')
  ;(globalThis as any).wx.showModal = async () => { changeAccount(); return { confirm: true } }
  await page.onCopy({ detail: { value: '0' } })
  assert.equal(calls.length, 0)
})


test('desktop copy requires location proof and keeps ambiguous delivery UUID across retry and reload', async () => {
  const { page } = fixture()
  page.conversation.conversationId = 'source-id'
  page.conversation.messages = [{ role: 'user', content: 'Keep original' }]
  const project = { deviceId: 'cloud', deviceName: null, key: '71', projectUid: 'cloud-uid', name: 'Matter', locations: [
    { kind: 'desktop' as const, deviceId: 'mac-a', deviceName: 'Mac A', key: 'local-17', projectUid: 'device-uid', projectType: 'LOCAL_DIR', owned: true },
    { kind: 'desktop' as const, deviceId: 'mac-old', key: 'old' },
    { kind: 'desktop' as const, deviceId: 'mac-b', key: 'shared', projectUid: 'shared', projectType: 'LOCAL_DIR', owned: false },
    { kind: 'cloud' as const, deviceId: 'cloud', key: '71' },
  ] }
  const targets = personalCopyDestinations([project], 'Cloud')
  assert.equal(targets.length, 2)
  assert.ok(desktopCopyNeedsUpgrade([project]))
  page.data.copyTargets = targets
  const calls: any[] = []; let saved: any
  ;(globalThis as any).wx = {
    getStorageSync: (key: string) => key === 'awd.session' ? 'synthetic-account' : key === 'awd.user' ? { id: 71 } : key === 'awd.personalConversation' ? saved : undefined,
    setStorageSync(key: string, value: any) { if(key==='awd.personalConversation') saved = structuredClone(value) },
    showModal: async () => ({ confirm: true }),
    request(opts: any) {
      if (opts.url.endsWith('/auth/me')) { opts.success({statusCode:200,data:{code:0,data:{id:71}}}); return }
      if (opts.url.endsWith('/billing/cloud-state')) { opts.success({statusCode:404,data:{}}); return }
      if (opts.url.endsWith('/desktop-copies')) return opts.success({ statusCode: 200, data: { code: 0, data: [] } })
      calls.push(opts)
      if (calls.length === 1) return opts.fail()
      const request = page.conversation.desktopCopy.request
      const data = { ...request, status: opts.method === 'GET' ? 'DELIVERED' : 'QUEUED', sourcePreserved: true, filesCopied: false, conversationId: 'copied', messageCount: 1, expiresAt: '2026-11-10T00:00:00Z' }
      opts.success({ statusCode: 200, data: { code: 0, data } })
    },
  }
  await page.onCopy({ detail: { value: '1' } })
  assert.equal(calls[0].data.targetProjectUid, 'device-uid')
  assert.equal(calls[0].data.targetProjectKey, 'local-17')
  assert.equal(calls[0].data.targetProjectId, undefined)
  assert.ok(saved.desktopCopy.request.requestId)
  page.conversation = new PersonalConversation(); page.restoreLocal()
  await page.onCopyRetry()
  assert.equal(calls[0].data.requestId, calls[1].data.requestId)
  assert.equal(page.conversation.desktopCopy.receipt.status, 'QUEUED')
  assert.equal(page.data.copySuccess, '')
  assert.equal(page.data.copyCanRetry, false)
  await page.onCopyRefresh()
  assert.equal(page.conversation.desktopCopy.receipt.status, 'DELIVERED')
  assert.equal(page.conversation.conversationId, 'source-id')
  page.onNewChat(); assert.equal(page.conversation.desktopCopy, undefined)
})

test('desktop copy does not create a new request when recent receipt recovery fails', async () => {
  const { page } = fixture()
  page.conversation.conversationId = 'source'
  page.data.copyTargets = personalCopyDestinations([{ deviceId: 'mac', key: 'local', name: 'Matter', locations: [{ kind: 'desktop', deviceId: 'mac', key: 'local', projectUid: 'uid', projectType: 'LOCAL_DIR', owned: true }] }])
  let posts = 0
  ;(globalThis as any).wx.showModal = async () => ({ confirm: true })
  ;(globalThis as any).wx.request = (opts: any) => { if (opts.method === 'POST') posts++; opts.fail() }
  await page.onCopy({ detail: { value: '0' } })
  assert.equal(posts, 0)
  assert.equal(page.conversation.desktopCopy, undefined)
  assert.ok(page.data.error)
})

test('postpaid restriction preserves local draft and does not send a paid request', async () => {
  const {page, calls} = fixture()
  page.data.status.cloudAccess = {canUse: false, canRead: true, canWrite: false, cleanupState: 'none'}
  await page.onSend()
  assert.equal(calls.length, 0)
  assert.equal(page.data.draft, 'Synthetic question')
})
test('without cloud access the page shows the sentence that fits the account', async () => {
  const offer = { accepted: false, acceptEnabled: true, egressPrice: { cashCentsPerGiB: 60, cashCurrency: 'CNY', gibBytes: 1073741824 } }
  const show = async (billing: unknown, billingLine?: string) => {
    const { page } = fixture()
    const cloudAccess = { canUse: false, canWrite: false, canRead: false, reason: 'policy_required' }
    ;(globalThis as any).wx.request = (opts: any) => billingLine === 'fail' && opts.url.endsWith('/billing/balance') ? opts.fail()
      : opts.success({ statusCode: 200, data: { code: 0, data: { enabled: false, backupEnabled: false, subscriptionActive: false, summaryCount: 0, events: [], cloudAccess, billing, billingLine } } })
    await page.load()
    assert.equal(page.data.error + page.data.calendarError, '')
    return [page.data.assistantNotice, page.data.calendarNotice]
  }
  assert.deepEqual(await show(undefined), [t('personal.subscription'), t('personal.subscription')])
  assert.deepEqual(await show(offer), [t('personal.subscription.postpaid'), t('personal.subscription.postpaid')])
  assert.deepEqual(await show({ ...offer, accepted: true }), [t('postpaid.restricted'), t('postpaid.restricted')])
  // A BQT account has no entry in Settings; an unreadable balance promises nothing either, and never fails the page.
  assert.deepEqual(await show(offer, 'bqt'), [t('personal.subscription.intl'), t('personal.subscription.intl')])
  assert.deepEqual(await show(offer, 'fail'), [t('personal.subscription'), t('personal.subscription')])
})
