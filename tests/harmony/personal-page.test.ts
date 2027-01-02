// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
/** What the assistant and calendar of the Personal page say about access before, while and after the account is read (dev-board#2911). */
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import ts from 'typescript'
// @ts-ignore ArkTS pure modules.
import * as files from '../../harmony/entry/src/main/ets/model/ProjectFiles.ets'
// @ts-ignore ArkTS pure modules.
import * as workspace from '../../harmony/entry/src/main/ets/model/PersonalWorkspace.ets'
// @ts-ignore ArkTS pure modules.
import { AccountRegion } from '../../harmony/entry/src/main/ets/model/AccountRegion.ets'

const source = readFileSync(new URL('../../harmony/entry/src/main/ets/pages/Personal.ets', import.meta.url), 'utf8')
const components = readFileSync(new URL('../../harmony/entry/src/main/ets/design/Components.ets', import.meta.url), 'utf8')
const end = source.indexOf('\n  build() {')
const layout = source.slice(end)

/** The page's own fields and methods; ArkUI cannot be drawn here, so `shown` runs the conditions written in build(). */
function openPage(region: unknown, request: (path: string, method: string, body: any) => Promise<unknown>, entry: () => Promise<string>, openStore?: () => Promise<unknown>) {
  const code = (source.slice(0, end) + '\n}').replace(/@Component\s+export struct/, 'export class')
    .replace(/@(?:StorageProp|StorageLink|Watch)\([^)]*\)\s*|@State\s+/g, '')
  const output = ts.transpileModule(code, { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 } }).outputText
  const mocks: Record<string, unknown> = {
    '../model/ProjectFiles': files,
    '../model/AccountRegion': { AccountRegion },
    'contract': { ContractCapabilities: { assistantConsentVersion: 'assistant-new', calendarConsentVersion: 'calendar-old' } },
    '../model/PersonalWorkspace': workspace,
    '@kit.ArkTS': { util: { generateRandomUUID: () => 'request' } },
    '../services/ServiceLocator': { ServiceLocator: { region, baseUrl: () => '', backend: { personalRequest: request, postpaidEntry: entry } } },
    '../design/L10n': { LOCALE_ZH: 'zh', trIn: (_: string, key: string) => key },
    '@kit.NetworkKit': { http: { RequestMethod: { GET: 'GET', PUT: 'PUT', POST: 'POST' } } },
    '../services/PersonalConversationStore': { PersonalConversationStore: { clear: async () => {}, open: openStore } },
    './Feedback': { errorText: () => 'error.network' },
  }
  const module = { exports: {} as any }
  new Function('require', 'module', 'exports', 'NavPathStack', output)((name: string) => mocks[name] ?? {}, module, module.exports, class {})
  const page = new module.exports.Personal()
  page.alive = true; page.session = 'synthetic'
  return page
}

const calendarAt = layout.indexOf('} else {\n          if (')
const sections = { assistant: layout.slice(layout.indexOf("if (this.tab === 'assistant')"), calendarAt), calendar: layout.slice(calendarAt) }
/** Text key of the sentence above each tab's content, '' when there is none. */
function shown(page: any): Record<string, string> {
  return Object.fromEntries(Object.entries(sections).map(([tab, part]) => {
    const gate = part.match(/if \((.+?)\) \{\s*Text\(this\.t\((.+?)\)\)\.fontColor/)
    assert.ok(gate, tab)
    return [tab, new Function(`return (${gate[1]}) ? (${gate[2]}) : ''`).call(page)]
  }))
}

const denied = { enabled: false, subscriptionActive: false, cloudAccess: { canUse: false, canRead: false, canWrite: false },
  billing: { accepted: false, acceptEnabled: true, egressPrice: { cashCentsPerGiB: 60 } } }
const never = (): Promise<never> => new Promise(() => {})
const settle = (): Promise<void> => new Promise((resolve) => setImmediate(resolve))
const NOTHING = { assistant: '', calendar: '' }

test('Personal: nothing is said about access before the first load', () => {
  assert.deepEqual(shown(openPage(AccountRegion.cn, never, never)), NOTHING)
})

test('Personal: nothing is said while the account or its balance is being read', async () => {
  const account = openPage(AccountRegion.cn, never, never)
  account.load(); await settle()
  assert.equal(account.loading, true)
  assert.deepEqual(shown(account), NOTHING)
  const balance = openPage(AccountRegion.cn, async () => denied, never)
  balance.load(); await settle()
  assert.equal(balance.loading, true)
  assert.deepEqual(shown(balance), NOTHING)
})

test('Personal: a failed load shows its error and a retry, not a sentence about Pro', async () => {
  const page = openPage(AccountRegion.cn, async () => { throw new Error('offline') }, never)
  await page.load()
  assert.equal(page.loading, false)
  assert.deepEqual(shown(page), NOTHING)
  assert.equal(page.error, 'error.network'); assert.equal(page.calendarError, 'error.network')
  assert.match(sections.assistant, /if \(this\.error\.length > 0\) \{ Text\(this\.error\).*Button\(this\.t\('project\.retry'\)\)/)
  assert.match(sections.calendar, /Button\(this\.t\('common\.refresh'\)\)[^\n]*this\.load\(\)/)
  assert.match(sections.calendar, /if \(this\.calendarError\.length > 0\) Text\(this\.calendarError\)/)
})

test('Personal: a tab whose own request failed says nothing, the other one says its sentence', async () => {
  const page = openPage(AccountRegion.cn, async (path) => { if (path.startsWith('calendar')) throw new Error('offline'); return denied }, async () => 'bqt')
  await page.load()
  assert.deepEqual(shown(page), { assistant: 'personal.subscription.intl', calendar: '' })
})

test('Personal: BQT and international accounts get the neutral sentence', async () => {
  for (const [region, entry] of [[AccountRegion.cn, 'bqt'], [AccountRegion.intl, 'unknown']] as const) {
    const page = openPage(region, async () => denied, async () => entry)
    await page.load()
    assert.deepEqual(shown(page), { assistant: 'personal.subscription.intl', calendar: 'personal.subscription.intl' })
  }
})

test('Personal: with access but not turned on, each tab asks for its consent; turned on, nothing', async () => {
  const allowed = { ...denied, cloudAccess: { canUse: true, canRead: true, canWrite: true } }
  const off = openPage(AccountRegion.cn, async () => allowed, never)
  await off.load()
  assert.deepEqual(shown(off), { assistant: 'personal.assistantConsent', calendar: 'personal.calendarConsent' })
  const on = openPage(AccountRegion.cn, async () => ({ ...allowed, enabled: true }), never)
  on.restoreConversation = async () => {}
  await on.load()
  assert.deepEqual(shown(on), NOTHING)
})

test('Personal: opening or closing the assistant consent sends nothing; only agreeing in it turns the assistant on', async () => {
  const requests: unknown[] = []
  const page = openPage(AccountRegion.cn, async (path, method, body) => { requests.push([method, path, body]); return { ...denied, enabled: true } }, never)
  page.restoreConversation = async () => {}
  page.consent('assistant'); await settle()
  assert.equal(page.consentOpen, true)
  page.consentOpen = false; await settle()
  assert.deepEqual(requests, [])
  page.consent('assistant'); page.agreeAssistant(); await settle()
  assert.equal(page.consentOpen, false)
  assert.deepEqual(requests[0], ['PUT', 'assistant/settings', { enabled: true, consentVersion: 'assistant-new' }])
})

const assistantOff = { enabled: false, consentEnabled: false, subscriptionActive: true, backupEnabled: true, summaryCount: 0 }
const assistantOn = { ...assistantOff, enabled: true, consentEnabled: true, summaryCount: 5 }

test('Personal: when turning the assistant on fails it stays off and the reason is shown', async () => {
  const page = openPage(AccountRegion.cn, async (_, method) => { if (method === 'PUT') throw new Error('offline'); return assistantOff }, never)
  await page.load()
  await page.configure('assistant', true)
  assert.equal(page.assistantEnabled, false)
  assert.equal(page.error, 'error.network')
  assert.equal(page.loading, false)
})

test('Personal: the assistant shows as on or off as the server saved it, even when the status refresh then fails', async () => {
  for (const [before, saved] of [[assistantOff, assistantOn], [assistantOn, assistantOff]]) {
    let written = false
    const page = openPage(AccountRegion.cn, async (path, method) => {
      if (method === 'PUT') { written = true; return saved }
      if (written) throw new Error('offline')
      return path === 'assistant/status' ? before : { subscriptionActive: true }
    }, never)
    page.restoreConversation = async () => {}
    await page.load()
    assert.equal(page.assistantEnabled, before.enabled)
    await page.configure('assistant', saved.enabled)
    assert.equal(page.assistantEnabled, saved.enabled)
    assert.equal(page.summaryCount, saved.summaryCount)
    assert.equal(page.error, 'error.network')
  }
})

/** The server saves the consent, then the status refresh fails; everything else answers. */
function consentThenOffline(openStore: () => Promise<unknown>) {
  const sent: unknown[] = []
  let written = false
  const page = openPage(AccountRegion.cn, async (path, method, body) => {
    if (method === 'PUT') { written = true; return assistantOn }
    if (method === 'POST') { sent.push([path, body]); return { status: 'completed', conversationId: 'conversation', requestId: body.requestId, answer: 'Answer', sources: [] } }
    if (written) throw new Error('offline')
    return path === 'assistant/status' ? assistantOff : { subscriptionActive: true }
  }, never, openStore)
  return { page, sent }
}

test('Personal: a question is sent after the assistant was turned on, even when the status refresh then failed', async () => {
  const { page, sent } = consentThenOffline(async () => ({ isCurrent: async () => true, load: async () => new workspace.PersonalConversation(), save: async () => true }))
  await page.load()
  await page.configure('assistant', true)
  assert.equal(page.assistantEnabled, true)
  assert.equal(page.error, 'error.network')
  page.draft = 'What is due?'
  await page.send()
  assert.deepEqual(sent, [['assistant/chat', { message: 'What is due?', requestId: 'request' }]])
  assert.deepEqual(page.messages.map((message: any) => message.content), ['What is due?', 'Answer'])
})

test('Personal: a conversation opened after the page went away is not kept', async () => {
  let opened: (store: unknown) => void = () => {}
  let asked = false
  const { page } = consentThenOffline(() => { asked = true; return new Promise((resolve) => { opened = resolve }) })
  await page.load()
  const turningOn = page.configure('assistant', true)
  await settle()
  assert.equal(asked, true)
  page.aboutToDisappear()
  opened({ isCurrent: async () => true, load: async () => new workspace.PersonalConversation(), save: async () => true })
  await turningOn
  assert.equal(page.conversationStore, null)
})

const oldAssistant = { ...assistantOn, consentVersion: '2026-10-27', reconfirmRequired: true }
const confirmedAssistant = { ...assistantOn, consentVersion: '2026-12-29', reconfirmRequired: false }

test('Personal: old consent is shown again, declining sends nothing, and confirming once stops the prompt', async () => {
  const requests: any[] = []
  let confirmed = false
  const page = openPage(AccountRegion.cn, async (path, method, body) => {
    requests.push([method, path, body])
    if (method === 'PUT') { confirmed = true; return confirmedAssistant }
    if (path === 'assistant/status') return confirmed ? confirmedAssistant : oldAssistant
    return { enabled: false, subscriptionActive: true, events: [] }
  }, never)
  page.restoreConversation = async () => {}
  await page.load()
  assert.equal(page.consentOpen, true)
  assert.equal(requests.filter(call => call[0] === 'PUT').length, 0)
  page.closeAssistantConsent()
  assert.equal(page.reconfirmDismissed, true)
  page.presentReconfirmation()
  assert.equal(page.consentOpen, false)
  page.openTab('calendar'); page.openTab('assistant')
  assert.equal(page.consentOpen, true)
  page.agreeAssistant(); await settle()
  assert.deepEqual(requests.find(call => call[0] === 'PUT'), ['PUT', 'assistant/settings', { enabled: true, consentVersion: 'assistant-new' }])
  assert.equal(page.reconfirmRequired, false)
  assert.equal(page.consentOpen, false)
  page.presentReconfirmation()
  assert.equal(page.consentOpen, false)
})

test('Personal: failed reconfirmation preserves the old state and the next visit asks again', async () => {
  const page = openPage(AccountRegion.cn, async (path, method) => {
    if (method === 'PUT') throw new Error('offline')
    return path === 'assistant/status' ? oldAssistant : { enabled: false, subscriptionActive: true, events: [] }
  }, never)
  page.restoreConversation = async () => {}
  await page.load()
  page.agreeAssistant(); await settle()
  assert.equal(page.reconfirmRequired, true)
  assert.equal(page.consentOpen, false)
  assert.equal(page.error, 'error.network')
  page.openTab('calendar'); page.openTab('assistant')
  assert.equal(page.consentOpen, true)
})

test('Personal: missing or false reconfirmRequired does not open the consent sheet', async () => {
  for (const status of [assistantOn, { ...assistantOn, reconfirmRequired: false }]) {
    const page = openPage(AccountRegion.cn, async (path) => path === 'assistant/status' ? status : { enabled: false, subscriptionActive: true, events: [] }, never)
    page.restoreConversation = async () => {}
    await page.load()
    assert.equal(page.consentOpen, false)
  }
})

test('Personal: assistant shutdown has no version and calendar retains its own version', async () => {
  for (const [feature, enabled, expected] of [
    ['assistant', false, { enabled: false }],
    ['calendar', true, { enabled: true, consentVersion: 'calendar-old' }],
    ['calendar', false, { enabled: false, consentVersion: 'calendar-old' }],
  ] as const) {
    const writes: any[] = []
    const page = openPage(AccountRegion.cn, async (path, method, body) => {
      if (method === 'PUT') { writes.push(body); return feature === 'assistant' ? assistantOff : { enabled, subscriptionActive: true } }
      return path === 'assistant/status' ? oldAssistant : { enabled: false, subscriptionActive: true, events: [] }
    }, never)
    page.restoreConversation = async () => {}
    await page.load()
    if (feature === 'assistant') page.closeAssistantConsent()
    await page.configure(feature, enabled)
    assert.deepEqual(writes, [expected])
  }
})

test('Personal: the button that agrees grows with its label', () => {
  const button = components.slice(components.indexOf('export struct PrimaryButton'))
  const body = button.slice(0, button.indexOf('@Component'))
  assert.match(source.slice(source.indexOf('assistantConsentSheet() {')), /PrimaryButton\(\{ label: this\.t\('backup\.enable'\)/)
  assert.match(body, /constraintSize\(\{ minHeight: Tk\.touchMin \}\)/)
  assert.doesNotMatch(body, /\.height\(/)
})

test('Personal: a question is not sent while the assistant is off', async () => {
  const requests: string[] = []
  const page = openPage(AccountRegion.cn, async (path) => { requests.push(path); return {} }, never)
  page.draft = 'Private question'
  await page.send()
  assert.deepEqual(requests, [])
})

test('Personal: the assistant consent has four parts and names the processor of the account site', () => {
  for (const [region, site] of [[AccountRegion.cn, 'cn'], [AccountRegion.intl, 'intl']] as const) {
    const key = 'personal.assistantConsent'
    assert.deepEqual(openPage(region, never, never).consentSections(), [
      [key + '.content.title', key + '.content'], [key + '.processor.title', key + '.processor.' + site],
      [key + '.billing.title', key + '.billing'], [key + '.off.title', key + '.off']])
  }
  assert.match(layout, /bindSheet\(this\.consentOpen, this\.assistantConsentSheet\(\)/)
  assert.match(layout, /this\.t\('privacy\.policy'\)[\s\S]*this\.openPrivacy\(\)/)
  assert.match(source, /uri: privacyUrlOf\(ServiceLocator\.region\)/)
})
