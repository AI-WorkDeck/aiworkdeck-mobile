// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { cloudCanUse, cloudCanRead, cloudCanWrite, cloudNoticeKey, NOTICE_LINKS_ACCOUNT, type PostpaidEntry } from '../../utils/cloud-access'
import { ApiError, MaintenanceError, MaybeProcessedError, assistantReport, billingEntry, getSession, knownOr, myProjects, personalAccountScope, personalRequest, reportAssistant, uuid, setPersonalPreview } from '../../utils/api'
import { PERSONAL_QUESTION_MAX_LENGTH, PersonalConversation, personalCopyTarget, personalCopyDestinations, desktopCopyNeedsUpgrade, desktopCopyMatches, desktopCopyTerminal, desktopCopyStatusKey, type PersonalCopyDestination, type DesktopCopyReceipt, type PersonalCopyResult, upcoming, projectIdentity, type AssistantStatus, type CalendarSnapshot, type PersonalReply, type PersonalSource, type CalendarEvent, type PersonalMessage } from '../../utils/personal'
import { PERSONAL_CONSENT_VERSION } from '../../utils/contract/capabilities'
import { readPersonalConversation, savePersonalConversation, clearPersonalConversation, savePendingReportDraft, readPendingReportDraft, pruneExpiredReportDraft, markPendingReportDraftAutoOpened, clearPendingReportDraft, clearPendingReportDraftIfMatches, type SavedReportDraft } from '../../utils/personal-storage'
import { t, getLocale, isRtl } from '../../utils/i18n'
import { followMaintenance, isMaintenanceLine, maintenanceText } from '../../utils/maintenance'
import { openLegal } from '../../utils/legal'
import { stripEmoji } from '../../utils/reply-text'
import type { Metrics } from '../../utils/layout'

interface ReportProgressView { resolved: boolean; statusText: string; response: string; publishedAtText: string }
interface AnswerReportState {
  description: string
  reportId: number
  submitted: boolean
  progress: ReportProgressView | null
  error: string
  needsLogin: boolean
  progressError: string
  progressNeedsLogin: boolean
}
const REPORT_RESET = {
  reportOpen: false, reportConversationId: '', reportTargetKey: '', reportDescription: '', reportCanSubmit: false,
  reporting: false, reportSubmitted: false, reportId: 0, reportError: '', reportNeedsLogin: false,
  reportProgress: null as ReportProgressView | null, reportRefreshing: false, reportProgressError: '', reportProgressNeedsLogin: false,
}
const draftLimitState = (draft: string) => {
  const count = draft.trim().length
  const over = count > PERSONAL_QUESTION_MAX_LENGTH
  return {
    draftOverLimit: over,
    draftLimitError: over ? t('personal.messageTooLong', { max: PERSONAL_QUESTION_MAX_LENGTH, count }) : '',
  }
}
/** Everything one account's session shows; cleared on account change and when signed out. */
const SIGNED_OUT_VIEW = { consentOpen: false, draft: '', draftOverLimit: false, draftLimitError: '', conversationId: '', messages: [], sources: [], status: null, calendar: null, assistantAllowed: false, assistantNotice: '', calendarAllowed: false, calendarNotice: '', calendarWritable: false, events: [], copyTargets: [], copyReady: false, copyStatus: '', copyCanRetry: false, copySuccess: '', busy: false, loading: false, error: '', calendarError: '', ...REPORT_RESET }
const displayMessages = (messages: PersonalMessage[]): PersonalMessage[] => {
  let turnRequestId = ''
  return messages.map(m => {
    if (m.role === 'user') {
      turnRequestId = typeof m.requestId === 'string' ? m.requestId.trim() : ''
      return m
    }
    if (m.role === 'assistant') {
      const ownId = typeof m.requestId === 'string' ? m.requestId.trim() : ''
      const requestId = ownId || turnRequestId
      turnRequestId = ''
      return { ...m, content: stripEmoji(m.content), ...(requestId ? { requestId } : {}) }
    }
    turnRequestId = ''
    return m
  })
}
const reportKeyFor = (conversationId: string, requestId: string): string => `${conversationId}:${requestId}`
const isEphemeralReportKey = (key: string): boolean => !key || key.startsWith('ephemeral:')
const requestIdFromReportKey = (key: string, conversationId: string): string => {
  const prefix = conversationId + ':'
  return !isEphemeralReportKey(key) && key.startsWith(prefix) ? key.slice(prefix.length) : ''
}
const formatDateTime = (iso?: string | null): string => {
  const date = new Date(iso ?? '')
  return Number.isFinite(date.getTime()) ? date.toLocaleString(getLocale(), { year: 'numeric', month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' }) : ''
}
/** What turning the Assistant on means (dev-board#3076). Only mainland accounts can sign in to the mini program, so the
 *  processor and the privacy policy are those of the mainland site in every language. */
const consentSections = () => {
  const key = 'personal.assistantConsent'
  return [
    { title: t(key + '.content.title'), text: t(key + '.content') },
    { title: t(key + '.processor.title'), text: t(key + '.processor.cn') },
    { title: t(key + '.billing.title'), text: t(key + '.billing') },
    { title: t(key + '.off.title'), text: t(key + '.off') },
  ]
}
Page({
  data: {
    accountLink: NOTICE_LINKS_ACCOUNT,
    tab: 'assistant', direction: 'ltr', labels: {} as Record<string, string>, metrics: {} as Metrics,
    assistantAllowed: false, assistantNotice: '', calendarAllowed: false, calendarNotice: '', calendarWritable: false,
    consentOpen: false, consentSections: [] as { title: string; text: string }[],
    status: null as AssistantStatus | null, calendar: null as CalendarSnapshot | null,
    conversationId: '', messages: [] as PersonalMessage[], sources: [] as PersonalSource[], events: [] as CalendarEvent[],
    projects: [] as { id: string; name: string }[], projectIndex: 0, days: 3,
    copyTargets: [] as PersonalCopyDestination[], copyReady: false, copyUpgrade: false, copyStatus: '', copyCanRetry: false, copySuccess: '',
    ...REPORT_RESET,
    draft: '', draftOverLimit: false, draftLimitError: '', busy: false, loading: false, error: '', calendarError: '', summary: '',
    /** 正在维护、日程还没拉到：不能显示成没有日程 */
    calendarUnknown: false,
    guest: false, guestTitle: '', guestText: '', loginText: '', guestTexts: {} as Record<string, string>,
  },
  conversation: new PersonalConversation(),
  session: null as string | null,
  active: true,
  unfollow: null as (() => void) | null,
  loadAgain: false,
  restored: false,
  reportConversationScope: '',
  reportRefreshingKey: '',
  returningFromReportLogin: false,
  pendingReportRestore: null as SavedReportDraft | null,
  answerReports: {} as Record<string, AnswerReportState>,
  resetReport() { this.reportConversationScope = ''; this.reportRefreshingKey = ''; this.answerReports = {}; return REPORT_RESET },
  saveAnswerReport(key: string, patch: Partial<AnswerReportState>) {
    if (isEphemeralReportKey(key)) return
    const prev: AnswerReportState = this.answerReports[key] ?? {
      description: '', reportId: 0, submitted: false, progress: null,
      error: '', needsLogin: false, progressError: '', progressNeedsLogin: false,
    }
    this.answerReports[key] = { ...prev, ...patch }
  },
  onLoad() {
    this.active = true
    this.unfollow = followMaintenance(this, ['error', 'calendarError', 'reportError', 'reportProgressError'], () => {
      for (const report of Object.values(this.answerReports)) {
        if (isMaintenanceLine(report.error)) report.error = ''
        if (isMaintenanceLine(report.progressError)) report.progressError = ''
      }
      if (this.data.loading) this.loadAgain = true
      else this.load()
    })
    this.conversation = new PersonalConversation()
    this.reportConversationScope = ''
    this.reportRefreshingKey = ''
    this.returningFromReportLogin = false
    this.pendingReportRestore = null
    this.answerReports = {}
    this.session = getSession()
    if (this.session) this.restoreLocal()
    // WeChat review 1.12.3: a signed-out visitor lands on 采集, the feature that works without an account.
    else { pruneExpiredReportDraft(); this.setData({ tab: 'capture' }) }
    this.setData({ metrics: getApp<{ globalData: { metrics: Metrics } }>().globalData.metrics })
  },
  onShow() {
    if (getSession() && this.session !== getSession()) { this.conversation = new PersonalConversation(); this.reportConversationScope = ''; this.reportRefreshingKey = ''; this.returningFromReportLogin = false; this.pendingReportRestore = null; this.answerReports = {}; this.session = getSession(); this.setData(SIGNED_OUT_VIEW); this.restoreLocal() }
    const labels: Record<string, string> = {}
    for (const key of ['assistant', 'calendar', 'ask', 'send', 'processing', 'newChat', 'assistantConsent', 'calendarConsent', 'remindersUnavailable', 'noEvents', 'today', 'sources', 'aiGenerated']) labels[key] = t('personal.' + key)
    Object.assign(labels, {
      copyTitle: t('personal.copy.title'), copyHint: t('personal.copy.hint'), copyUpgrade: t('personal.copy.upgrade'),
      reportTitle: t('personal.report.title'), reportConversation: t('personal.report.conversation'), reportReason: t('personal.report.reason'),
      reportPrivacy: t('personal.report.privacy'), reportSent: t('personal.report.sent'), reportRefreshProgress: t('personal.report.refreshProgress'),
      reportProcessing: t('personal.report.processing'), reportResolved: t('personal.report.resolved'),
      reportResponse: t('personal.report.response'), reportNoResponse: t('personal.report.noResponse'),
      cancel: t('common.cancel'), close: t('common.close'), login: t('login.title'),
      emptyProjects: t('project.emptyTitle'), backup: t('backup.title'), account: t('settings.account'),
      projects: t('workspace.title'), capture: t('workspace.capture'), on: t('personal.turnOn'), off: t('personal.turnOff'),
      consentTitle: t('personal.assistantConsent.title'), consentAgree: t('backup.enable'), consentDecline: t('backup.decline'), privacyPolicy: t('privacy.policy'),
      retry: t('project.retry'), refresh: t('common.refresh'), maybeProcessed: t('error.maybeProcessed'), settings: t('home.settings'),
      next3: t('personal.nextDays', { days: 3 }), next5: t('personal.nextDays', { days: 5 }), files: t('project.files'),
    })
    // WeChat review (rejected 2026-11-16): never force login. Signed out, the main page stays open with a sign-in prompt.
    // Guest tabs switch like the signed-in ones and explain the feature; only the sign-in button opens login.
    if (!getSession()) { pruneExpiredReportDraft(); this.session = null; this.conversation = new PersonalConversation(); this.reportConversationScope = ''; this.reportRefreshingKey = ''; this.returningFromReportLogin = false; this.pendingReportRestore = null; this.answerReports = {}; this.setData({ ...SIGNED_OUT_VIEW, labels, direction: isRtl() ? 'rtl' : 'ltr', guest: true, guestTitle: t('intro.title'), guestText: t('intro.overview'), loginText: t('login.title'), guestTexts: { assistant: t('guest.assistant'), calendar: t('guest.calendar'), projects: t('guest.projects'), capture: t('guest.capture') } }); return }
    if (this.returningFromReportLogin && this.session === getSession()) {
      this.returningFromReportLogin = false
      this.setData({ labels, direction: isRtl() ? 'rtl' : 'ltr' })
      return
    }
    this.returningFromReportLogin = false
    this.setData({ guest: false, ...(this.data.tab === 'calendar' ? {} : { tab: 'assistant' }) })
    this.setData({ labels, direction: isRtl() ? 'rtl' : 'ltr', ...draftLimitState(this.data.draft), sources: this.displaySources(this.conversation.sources) }); this.renderCopy(); this.load()
  },
  onUnload() { this.unfollow?.(); this.unfollow = null; this.active = false },
  alive() { return this.active && this.session === getSession() },
  /** The status request and a saved setting answer with the same state. */
  showAssistant(status: AssistantStatus, entry: PostpaidEntry) {
    this.setData({ assistantAllowed: cloudCanUse(status), assistantNotice: t(cloudNoticeKey(status, 'personal.subscription', entry)), status, error: '', summary: t('personal.summaries', { count: status.summaryCount }) })
  },
  async load() {
    const account = this.session
    if (this.data.loading) return
    this.setData({ loading: true })
    let entry: PostpaidEntry = 'unknown'
    try { const status = await personalRequest<AssistantStatus>('assistant/status'); if (!cloudCanUse(status)) entry = await billingEntry(); if (this.alive() && this.session === account) {
      this.showAssistant(status, entry)
      if (status.consentEnabled === false) { this.conversation = new PersonalConversation(); clearPersonalConversation(); clearPendingReportDraft(); this.pendingReportRestore = null; this.setData({ conversationId: '', messages: [], sources: [], draft: '', draftOverLimit: false, draftLimitError: '', copyStatus: '', copyCanRetry: false, ...this.resetReport() }) }
    } }
    catch (error) { if (this.alive() && this.session === account) this.setData({ error: (error as Error).message }) }
    if (!this.alive() || this.session !== account) return
    try {
      const calendar = await personalRequest<CalendarSnapshot>('calendar/events')
      if (!cloudCanRead(calendar) && entry === 'unknown') entry = await billingEntry()
      if (this.alive() && this.session === account) {
        const seen = new Set<string>()
        const projects = [{ id: '', name: t('personal.allProjects') }, ...calendar.events.filter(e => { const key = projectIdentity(e); if (seen.has(key)) return false; seen.add(key); return true }).map(e => ({ id: projectIdentity(e), name: e.projectName }))]
        this.setData({ calendarAllowed: cloudCanRead(calendar), calendarNotice: t(cloudNoticeKey(calendar, 'personal.subscription', entry)), calendarWritable: cloudCanWrite(calendar), calendar, projects, calendarError: '', calendarUnknown: false, projectIndex: 0 }); this.filter()
      }
    } catch (error) { if (this.alive() && this.session === account) this.setData({ calendarError: (error as Error).message, calendarUnknown: error instanceof MaintenanceError && !this.data.calendar }) }
    if (this.alive() && this.session === account) { this.setData({ loading: false }); if (this.loadAgain) { this.loadAgain = false; await this.load(); return } if (!this.restored && this.data.status?.enabled) await this.restoreRemote() }
  },
  restoreLocal() {
    this.restored = false
    const saved = readPersonalConversation()
    const pendingDraft = readPendingReportDraft()
    this.pendingReportRestore = pendingDraft ?? null
    if (saved) {
      this.conversation.conversationId = saved.conversationId
      this.conversation.pending = saved.pending
      this.conversation.desktopCopy = saved.desktopCopy
      const savedDraft = saved.pending?.message ?? ''
      this.setData({ draft: savedDraft, ...draftLimitState(savedDraft), conversationId: saved.conversationId ?? '' })
      this.renderCopy()
    }
    if (pendingDraft && !this.conversation.conversationId) {
      this.conversation.conversationId = pendingDraft.conversationId
      this.setData({ conversationId: pendingDraft.conversationId })
    }
  },
  displaySources(sources: PersonalSource[]): PersonalSource[] {
    return sources.map(source => ({ ...source, sourceUpdatedAt: formatDateTime(source.sourceUpdatedAt) }))
  },
  saveRecent() { savePersonalConversation({ conversationId: this.conversation.conversationId, pending: this.conversation.pending, desktopCopy: this.conversation.desktopCopy }) },
  /** `quiet`: a failure changes nothing on the page. */
  async restoreRemote(quiet = false) {
    if (this.data.busy) return
    const account = this.session
    const question = this.conversation.pending
    let id = this.conversation.conversationId
    this.setData({ busy: true })
    try {
      let reply: PersonalReply | undefined
      if (question) {
        reply = await personalRequest<PersonalReply>('assistant/requests/' + question.requestId)
        for (let attempt = 0; reply.status === 'running' && attempt < 120; attempt++) {
          await new Promise<void>(resolve => setTimeout(resolve, 2000))
          if (!this.alive() || this.session !== account) return
          reply = await personalRequest<PersonalReply>('assistant/requests/' + question.requestId)
        }
        if (reply.status !== 'completed' || reply.requestId !== question.requestId) throw new Error(t('error.network'))
        id = reply.conversationId
      }
      if (id) {
        if (!this.alive() || this.session !== account) return
        const history = await personalRequest<{ conversationId: string; messages: PersonalMessage[] }>('assistant/conversations/' + id)
        if (!this.alive() || this.session !== account) return
        if (history.conversationId !== id) throw new Error(t('error.badResponse'))
        this.conversation.conversationId = id; this.conversation.messages = history.messages
        this.conversation.sources = reply?.sources ?? []; this.conversation.pending = undefined; this.saveRecent()
        const shown = displayMessages(history.messages)
        const reportPatch: Record<string, unknown> = this.reportConversationScope && this.reportConversationScope !== id ? { ...this.resetReport() } : {}
        if (this.pendingReportRestore && this.pendingReportRestore.conversationId === id) {
          const restoredDraft = this.pendingReportRestore
          this.pendingReportRestore = null
          const matched = shown.some(m => m.role === 'assistant' && m.requestId === restoredDraft.requestId)
          if (matched) {
            const targetKey = reportKeyFor(id, restoredDraft.requestId)
            this.reportConversationScope = id
            this.saveAnswerReport(targetKey, { description: restoredDraft.description, submitted: false, reportId: 0, progress: null, error: '', needsLogin: false, progressError: '', progressNeedsLogin: false })
            if (!restoredDraft.autoOpened) {
              markPendingReportDraftAutoOpened()
              Object.assign(reportPatch, {
                reportOpen: true, reportConversationId: id, reportTargetKey: targetKey,
                reportDescription: restoredDraft.description, reportCanSubmit: restoredDraft.description.trim().length > 0,
                reportSubmitted: false, reportId: 0, reportProgress: null,
                reportError: '', reportNeedsLogin: false, reportProgressError: '', reportProgressNeedsLogin: false,
              })
            }
          } else {
            clearPendingReportDraft()
          }
        }
        const draft = quiet && this.data.draft.trim() !== question?.message ? this.data.draft : ''
        this.setData({ ...reportPatch, conversationId: id, messages: shown, sources: this.displaySources(this.conversation.sources), draft, ...draftLimitState(draft), error: '' })
        if (!this.conversation.desktopCopy) {
          try {
            const receipts = await personalRequest<DesktopCopyReceipt[]>('assistant/conversations/' + encodeURIComponent(id) + '/desktop-copies')
            const latest = Array.isArray(receipts) ? receipts[0] : undefined
            if (this.alive() && this.session === account && this.conversation.conversationId === id && latest?.sourceConversationId === id && desktopCopyMatches(latest, latest)) {
              this.conversation.desktopCopy = { request: { requestId: latest.requestId, sourceConversationId: id, targetProjectUid: latest.targetProjectUid, targetDeviceId: latest.targetDeviceId, targetProjectKey: latest.targetProjectKey }, receipt: latest }
              this.saveRecent(); this.renderCopy()
            }
          } catch { /* Older servers may not expose desktop copies yet. */ }
        }
      }
      this.restored = true
    } catch (error) { if (!quiet && this.alive() && this.session === account) this.setData({ error: (error as Error).message }) }
    finally { if (this.alive() && this.session === account) this.setData({ busy: false }) }
  },
  onTab(e: { currentTarget: { dataset: { tab: string } } }) { this.setData({ tab: e.currentTarget.dataset.tab }) },
  onInput(e: { detail: { value: string } }) {
    const draft = String(e.detail?.value ?? '')
    this.setData({ draft, ...draftLimitState(draft) })
  },
  onDays(e: { currentTarget: { dataset: { days: string } } }) { this.setData({ days: Number(e.currentTarget.dataset.days) }); this.filter() },
  onProject(e: { detail: { value: string } }) { this.setData({ projectIndex: Number(e.detail.value) }); this.filter() },
  filter() { this.setData({ events: upcoming(this.data.calendar?.events ?? [], this.data.days, this.data.projects[this.data.projectIndex]?.id ?? '') }) },
  async onSend() {
    const trimmed = this.data.draft.trim()
    if (trimmed.length > PERSONAL_QUESTION_MAX_LENGTH) {
      this.setData(draftLimitState(this.data.draft))
      return
    }
    if (this.data.busy || this.data.loading || !trimmed || !this.data.status?.enabled || !cloudCanUse(this.data.status)) return
    const account = this.session
    const question = this.conversation.question(trimmed, uuid)
    this.setData({ busy: true, error: '' })
    try {
      this.saveRecent()
      let reply = await personalRequest<PersonalReply>('assistant/chat', 'POST', { ...question })
      for (let attempt = 0; reply.status === 'running' && attempt < 120; attempt++) {
        await new Promise<void>(resolve => setTimeout(resolve, 2000))
        if (!this.alive() || this.session !== account) return
        reply = await personalRequest<PersonalReply>('assistant/requests/' + question.requestId)
      }
      if (!this.alive() || this.session !== account) return
      if (reply.status !== 'completed') throw new Error(t('error.network'))
      if (!this.conversation.accept(reply)) throw new Error(t('error.badResponse'))
      this.saveRecent()
      const nextId = this.conversation.conversationId ?? ''
      const reportPatch = this.reportConversationScope && this.reportConversationScope !== nextId ? this.resetReport() : {}
      this.setData({ ...reportPatch, draft: '', draftOverLimit: false, draftLimitError: '', conversationId: nextId, messages: displayMessages(this.conversation.messages), sources: this.displaySources(this.conversation.sources) })
    } catch (error) { if (this.alive() && this.session === account) {
      if (error instanceof MaybeProcessedError) this.restored = false // the next refresh looks for this question
      this.setData({ error: (error as Error).message })
    } }
    finally { if (this.alive() && this.session === account) this.setData({ busy: false }) }
  },
  async onPrepareCopy() {
    if (this.data.busy || this.data.loading || this.conversation.pending || !this.conversation.conversationId) return
    const account = this.session
    this.setData({ loading: true, error: '', copySuccess: '' })
    try {
      const projects = await myProjects()
      if (this.alive() && this.session === account) this.setData({ copyTargets: personalCopyDestinations(projects, t('personal.copy.cloud')), copyUpgrade: desktopCopyNeedsUpgrade(projects), copyReady: true })
    } catch (error) { if (this.alive() && this.session === account) this.setData({ error: (error as Error).message }) }
    finally { if (this.alive() && this.session === account) this.setData({ loading: false }) }
  },
  async onCopy(e: { detail: { value: string } }) {
    if (this.data.busy || this.data.loading || this.conversation.pending) return
    const id = this.conversation.conversationId
    const destination = this.data.copyTargets[Number(e.detail.value)]
    const project = destination?.project
    const target = project && personalCopyTarget(project)
    if (!id || !project || (!destination.desktop && !target)) return
    const account = this.session
    this.setData({ loading: true })
    try {
      const choice = await wx.showModal({ title: project.name, content: t('personal.copy.hint'), confirmText: t('common.ok'), cancelText: t('common.cancel') })
      if (!choice.confirm || !this.alive() || this.session !== account || this.conversation.conversationId !== id) return
      if (destination.desktop) {
        const location = destination.desktop
        const previous = this.conversation.desktopCopy
        if (!previous || previous.request.sourceConversationId !== id || previous.request.targetProjectUid !== location.projectUid || previous.request.targetDeviceId !== location.deviceId || previous.request.targetProjectKey !== location.key || desktopCopyTerminal(previous.receipt)) {
          const recent = await personalRequest<DesktopCopyReceipt[]>('assistant/conversations/' + encodeURIComponent(id) + '/desktop-copies')
          if (!this.alive() || this.session !== account || this.conversation.conversationId !== id) return
          if (!Array.isArray(recent) || recent.some(item => item.sourceConversationId !== id || !desktopCopyMatches(item, item))) throw new Error(t('error.badResponse'))
          const prior = recent.find(item => item.targetProjectUid === location.projectUid && item.targetDeviceId === location.deviceId && item.targetProjectKey === location.key)
          this.conversation.desktopCopy = prior && !desktopCopyTerminal(prior)
            ? { request: { requestId: prior.requestId, sourceConversationId: id, targetProjectUid: prior.targetProjectUid, targetDeviceId: prior.targetDeviceId, targetProjectKey: prior.targetProjectKey }, receipt: prior }
            : { request: { requestId: uuid(), sourceConversationId: id, targetProjectUid: location.projectUid!, targetDeviceId: location.deviceId, targetProjectKey: location.key } }
        }
        this.saveRecent(); this.renderCopy()
        await this.submitDesktopCopy(account)
        if (this.alive() && this.session === account) this.setData({ copyReady: false, error: '' })
        return
      }
      const result = await personalRequest<PersonalCopyResult>('assistant/conversations/' + encodeURIComponent(id) + '/copy-to-project', 'POST', { targetProjectId: target })
      if (!this.alive() || this.session !== account || this.conversation.conversationId !== id) return
      if (result.mode !== 'copy' || !result.sourcePreserved || result.filesCopied !== false || result.sourceConversationId !== id || result.targetProjectId !== target) throw new Error(t('error.badResponse'))
      this.setData({ copySuccess: t('personal.copy.success'), copyReady: false, error: '' })
    } catch (error) { if (this.alive() && this.session === account) this.setData({ error: (error as Error).message }) }
    finally { if (this.alive() && this.session === account) this.setData({ loading: false }) }
  },
  renderCopy() {
    const value = this.conversation.desktopCopy
    this.setData({ copyStatus: value ? t(desktopCopyStatusKey(value)) : '', copyCanRetry: !!value && (!value.receipt || ['FAILED', 'EXPIRED'].includes(value.receipt.status)) })
  },
  async submitDesktopCopy(account: string | null) {
    const value = this.conversation.desktopCopy
    if (!value) return
    const { sourceConversationId, ...body } = value.request
    const receipt = await personalRequest<DesktopCopyReceipt>('assistant/conversations/' + encodeURIComponent(sourceConversationId) + '/copy-to-desktop', 'POST', body)
    if (!this.alive() || this.session !== account || this.conversation.desktopCopy?.request.requestId !== value.request.requestId) return
    if (!desktopCopyMatches(receipt, value.request)) throw new Error(t('error.badResponse'))
    this.conversation.desktopCopy = { request: value.request, receipt }; this.saveRecent(); this.renderCopy()
  },
  async onCopyRefresh() {
    const value = this.conversation.desktopCopy
    if (!value || this.data.loading || this.data.busy) return
    const account = this.session
    this.setData({ loading: true })
    try {
      const receipt = await personalRequest<DesktopCopyReceipt>('assistant/desktop-copies/' + encodeURIComponent(value.request.requestId))
      if (!this.alive() || this.session !== account || this.conversation.desktopCopy?.request.requestId !== value.request.requestId) return
      if (!desktopCopyMatches(receipt, value.request)) throw new Error(t('error.badResponse'))
      this.conversation.desktopCopy = { request: value.request, receipt }; this.saveRecent(); this.renderCopy(); this.setData({ error: '' })
    } catch { if (this.alive() && this.session === account) this.setData({ error: maintenanceText() || t('personal.copy.unknown') }) }
    finally { if (this.alive() && this.session === account) this.setData({ loading: false }) }
  },
  async onCopyRetry() {
    const value = this.conversation.desktopCopy
    if (!value || !this.data.copyCanRetry || this.data.loading || this.data.busy) return
    const account = this.session
    this.setData({ loading: true })
    try {
      const choice = await wx.showModal({ title: t('personal.copy.title'), content: t('personal.copy.hint'), confirmText: t('common.ok'), cancelText: t('common.cancel') })
      if (!choice.confirm || !this.alive() || this.session !== account) return
      if (desktopCopyTerminal(value.receipt)) this.conversation.desktopCopy = { request: { ...value.request, requestId: uuid() } }
      this.saveRecent(); this.renderCopy()
      await this.submitDesktopCopy(account)
      if (this.alive() && this.session === account) this.setData({ error: '' })
    } catch (e) { if (this.alive() && this.session === account) this.setData({ error: knownOr(e, 'personal.copy.unknown') }) }
    finally { if (this.alive() && this.session === account) this.setData({ loading: false }) }
  },
  /** "Refresh" beside Retry when the question may already be done: only reads, by the same request id. */
  async onCheckAgain() {
    if (this.data.busy || this.data.loading) return
    await (this.conversation.pending ? this.restoreRemote(true) : this.load())
  },
  onRetry() { if (this.conversation.pending) this.onSend(); else this.load() },
  onNewChat() { if (this.data.busy || this.data.loading || this.conversation.pending) return; this.conversation = new PersonalConversation(); this.saveRecent(); clearPendingReportDraft(); this.pendingReportRestore = null; this.setData({ conversationId: '', messages: [], sources: [], error: '', copyTargets: [], copyReady: false, copyStatus: '', copyCanRetry: false, copySuccess: '', ...this.resetReport() }) },
  onNoop() {},
  onOpenReport(e?: { currentTarget?: { dataset?: { requestId?: string } } }) {
    if (this.data.reporting || !this.alive()) return
    const id = this.conversation.conversationId || this.data.conversationId
    if (!id || !this.data.messages.some(m => m.role === 'assistant')) return
    if (this.reportConversationScope && this.reportConversationScope !== id) this.resetReport()
    this.reportConversationScope = id
    const requestId = String(e?.currentTarget?.dataset?.requestId ?? '').trim()
    const targetKey = requestId ? reportKeyFor(id, requestId) : `ephemeral:${uuid()}`
    const saved = isEphemeralReportKey(targetKey) ? undefined : this.answerReports[targetKey]
    const submitted = Boolean(saved?.submitted && saved.reportId > 0)
    const reportId = submitted ? saved!.reportId : 0
    const description = !submitted && saved ? saved.description : ''
    const stillRefreshingThis = this.data.reportRefreshing && this.reportRefreshingKey === targetKey
    this.setData({
      reportOpen: true,
      reportConversationId: id,
      reportTargetKey: targetKey,
      reportDescription: description,
      reportCanSubmit: description.trim().length > 0,
      reportSubmitted: submitted,
      reportId,
      reportProgress: submitted ? (saved?.progress ?? null) : null,
      reportRefreshing: stillRefreshingThis,
      reportError: '',
      reportNeedsLogin: false,
      reportProgressError: '',
      reportProgressNeedsLogin: false,
    })
    if (submitted && reportId > 0) void this.onRefreshReportProgress()
  },
  onCloseReport() {
    if (this.data.reporting) return
    if (!this.data.reportSubmitted) markPendingReportDraftAutoOpened()
    this.setData({ reportOpen: false })
  },
  onReportLogin() {
    const id = this.data.reportConversationId
    const requestId = requestIdFromReportKey(this.data.reportTargetKey, id)
    if (!this.data.reportSubmitted && id && requestId && this.data.reportDescription.trim()) {
      savePendingReportDraft({ conversationId: id, requestId, description: this.data.reportDescription })
    }
    this.returningFromReportLogin = true
    wx.navigateTo({ url: '/pages/login/login' })
  },
  onReportInput(e: { detail: { value: string } }) {
    const value = String(e.detail?.value ?? '').slice(0, 2000)
    const id = this.data.reportConversationId
    const requestId = requestIdFromReportKey(this.data.reportTargetKey, id)
    this.saveAnswerReport(this.data.reportTargetKey, { description: value, error: '', needsLogin: false })
    if (!value.trim()) clearPendingReportDraft()
    else if (!this.data.reportSubmitted && id && requestId) savePendingReportDraft({ conversationId: id, requestId, description: value })
    this.setData({ reportDescription: value, reportCanSubmit: value.trim().length > 0, reportError: '', reportNeedsLogin: false })
  },
  async onSubmitReport() {
    const account = this.session
    const scope = personalAccountScope()
    const id = this.data.reportConversationId
    const targetKey = this.data.reportTargetKey
    const requestId = requestIdFromReportKey(targetKey, id)
    const text = this.data.reportDescription.trim()
    if (this.data.reporting || this.data.reportSubmitted || !id || !targetKey || !text || !this.alive()) return
    this.setData({ reporting: true, reportError: '', reportNeedsLogin: false })
    try {
      const submittedId = await reportAssistant(id, text, () => {
        if (requestId) clearPendingReportDraftIfMatches(id, requestId, scope)
      })
      if (!this.alive() || this.session !== account || this.data.reportConversationId !== id || this.data.reportTargetKey !== targetKey) return
      this.reportConversationScope = id
      this.saveAnswerReport(targetKey, { description: '', reportId: submittedId, submitted: true, progress: null, error: '', needsLogin: false, progressError: '', progressNeedsLogin: false })
      this.setData({ reportId: submittedId, reportDescription: '', reportCanSubmit: false, reportSubmitted: true, reportProgress: null, reportProgressError: '', reportProgressNeedsLogin: false, reporting: false })
      await this.onRefreshReportProgress()
    } catch (error) {
      if (this.alive() && this.session === account && this.data.reportConversationId === id && this.data.reportTargetKey === targetKey) {
        const needsLogin = error instanceof ApiError && (error.code === 4010 || error.httpStatus === 401)
        const message = needsLogin ? t('error.signInRequired') : ((error as Error).message || t('error.network'))
        this.saveAnswerReport(targetKey, { description: this.data.reportDescription, error: message, needsLogin })
        this.setData({ reportError: message, reportNeedsLogin: needsLogin })
      }
    } finally {
      if (this.alive() && this.session === account && this.data.reporting) this.setData({ reporting: false })
    }
  },
  async onRefreshReportProgress() {
    const account = this.session
    const id = this.data.reportId
    const convId = this.data.reportConversationId
    const targetKey = this.data.reportTargetKey
    if (!id || !targetKey || (this.data.reportRefreshing && this.reportRefreshingKey === targetKey) || !this.alive()) return
    this.reportRefreshingKey = targetKey
    this.setData({ reportRefreshing: true, reportProgressError: '', reportProgressNeedsLogin: false })
    try {
      const item = await assistantReport(id)
      if (!this.alive() || this.session !== account || this.data.reportId !== id || this.data.reportConversationId !== convId || this.data.reportTargetKey !== targetKey) return
      if (!item) throw new ApiError(-1, t('error.badResponse'))
      const resolved = item.status === 'RESOLVED'
      const response = (item.reporterResponse ?? '').trim()
      const published = item.responsePublishedAt ? (formatDateTime(item.responsePublishedAt) || item.responsePublishedAt) : ''
      const progress: ReportProgressView = {
        resolved,
        statusText: t(resolved ? 'personal.report.resolved' : 'personal.report.processing'),
        response,
        publishedAtText: published ? t('personal.report.responsePublishedAt', { time: published }) : '',
      }
      this.saveAnswerReport(targetKey, { progress, progressError: '', progressNeedsLogin: false })
      this.setData({ reportProgress: progress, reportProgressError: '', reportProgressNeedsLogin: false })
    } catch (error) {
      if (this.alive() && this.session === account && this.data.reportId === id && this.data.reportTargetKey === targetKey) {
        const needsLogin = error instanceof ApiError && (error.code === 4010 || error.httpStatus === 401)
        const message = needsLogin ? t('error.signInRequired') : ((error as Error).message || t('error.network'))
        this.saveAnswerReport(targetKey, { progressError: message, progressNeedsLogin: needsLogin })
        this.setData({ reportProgressError: message, reportProgressNeedsLogin: needsLogin })
      }
    } finally {
      if (this.alive() && this.session === account && this.reportRefreshingKey === targetKey) {
        this.reportRefreshingKey = ''
        if (this.data.reportRefreshing) this.setData({ reportRefreshing: false })
      }
    }
  },
  async onConsent(e: { currentTarget: { dataset: { feature: string; enabled: boolean } } }) {
    if (this.data.loading || this.data.busy) return
    const account = this.session
    const feature = e.currentTarget.dataset.feature
    const enabled = e.currentTarget.dataset.enabled !== false
    if (enabled && feature === 'assistant') { this.setData({ consentOpen: true, consentSections: consentSections() }); return }
    if (enabled) {
      const confirm = await wx.showModal({ title: t('personal.' + feature), content: t('personal.' + feature + 'Consent'), confirmText: t('common.ok'), cancelText: t('common.cancel') })
      if (!confirm.confirm || !this.alive() || this.session !== account) return
    }
    await this.saveConsent(feature, enabled)
  },
  onConsentDecline() { this.setData({ consentOpen: false }) },
  onConsentPrivacy() { openLegal({ kind: 'privacy', region: 'cn' }) },
  async onConsentAgree() {
    if (!this.data.consentOpen || this.data.loading || this.data.busy) return
    this.setData({ consentOpen: false })
    if (this.alive()) await this.saveConsent('assistant', true)
  },
  async saveConsent(feature: string, enabled: boolean) {
    const account = this.session
    this.setData({ loading: true })
    try {
      const saved = await personalRequest<unknown>(feature + '/settings', 'PUT', { enabled, consentVersion: PERSONAL_CONSENT_VERSION })
      if (this.alive() && this.session === account) {
        if (feature === 'assistant' && !enabled) { this.conversation = new PersonalConversation(); clearPersonalConversation(); clearPendingReportDraft(); this.pendingReportRestore = null; this.setData({ conversationId: '', draft: '', draftOverLimit: false, draftLimitError: '', messages: [], sources: [], error: '', copyStatus: '', copyCanRetry: false, ...this.resetReport() }) }
        if (feature === 'assistant') {
          const status = saved as AssistantStatus
          const entry: PostpaidEntry = cloudCanUse(status) ? 'unknown' : await billingEntry()
          if (!this.alive() || this.session !== account) return
          this.showAssistant(status, entry)
        }
        this.setData({ loading: false }); await this.load()
      }
    }
    catch (error) { if (this.alive() && this.session === account) this.setData(feature === 'calendar' ? { calendarError: (error as Error).message } : { error: (error as Error).message }) }
    finally { if (this.alive() && this.session === account) this.setData({ loading: false }) }
  },
  onGuestLogin() { wx.navigateTo({ url: '/pages/login/login' }) },
  onProjects() { wx.navigateTo({ url: '/pages/project/project' }) },
  onCapture() { wx.navigateTo({ url: '/pages/index/index' }) },
  onSettings() { wx.navigateTo({ url: '/pages/settings/settings' }) },
  onSource(e: { currentTarget: { dataset: { index: number; event?: boolean } } }) {
    const source = e.currentTarget.dataset.event ? this.data.events[e.currentTarget.dataset.index] : this.data.sources[e.currentTarget.dataset.index]
    if (!source) return
    setPersonalPreview({ deviceId: source.deviceId, deviceName: null, key: source.projectKey, name: source.projectName })
    wx.navigateTo({ url: '/pages/files/files' })
  },
})
