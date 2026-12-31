// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { personalAccountScope } from './api'
import type { PersonalQuestion, PersonalDesktopCopy } from './personal'
export interface SavedPersonalConversation { conversationId?: string; pending?: PersonalQuestion; desktopCopy?: PersonalDesktopCopy }
export interface SavedReportDraft { scope: string; conversationId: string; requestId: string; description: string; savedAt: number; autoOpened?: boolean }
const KEY = 'awd.personalConversation'
const REPORT_DRAFT_KEY = 'awd.personalReportDraft'
const REPORT_DRAFT_TTL_MS = 24 * 60 * 60 * 1000
export function readPersonalConversation(): SavedPersonalConversation | undefined {
  const scope = personalAccountScope()
  const saved = wx.getStorageSync(KEY) as (SavedPersonalConversation & { scope: string }) | undefined
  return scope && saved?.scope === scope ? saved : undefined
}
export function savePersonalConversation(value: SavedPersonalConversation): void {
  const scope = personalAccountScope()
  if (scope) wx.setStorageSync(KEY, { scope, conversationId: value.conversationId, pending: value.pending, desktopCopy: value.desktopCopy })
}
function removeKey(key: string): void {
  if (typeof wx.removeStorageSync === 'function') wx.removeStorageSync(key)
  else wx.setStorageSync(key, undefined)
}
export function clearPersonalConversation(): void { removeKey(KEY) }
export function savePendingReportDraft(draft: { conversationId: string; requestId: string; description: string; autoOpened?: boolean }, now = Date.now()): void {
  const scope = personalAccountScope()
  const conversationId = draft.conversationId.trim()
  const requestId = draft.requestId.trim()
  const description = draft.description.slice(0, 2000)
  if (!scope || !conversationId || !requestId || !description.trim()) return
  wx.setStorageSync(REPORT_DRAFT_KEY, { scope, conversationId, requestId, description, savedAt: now, autoOpened: draft.autoOpened === true })
}
export function pruneExpiredReportDraft(now = Date.now()): SavedReportDraft | undefined {
  const raw = wx.getStorageSync(REPORT_DRAFT_KEY) as Partial<SavedReportDraft> | undefined
  if (!raw || typeof raw !== 'object') return undefined
  const valid = typeof raw.scope === 'string' && raw.scope.length > 0 &&
    typeof raw.conversationId === 'string' && raw.conversationId.length > 0 &&
    typeof raw.requestId === 'string' && raw.requestId.length > 0 &&
    typeof raw.description === 'string' && raw.description.trim().length > 0 &&
    typeof raw.savedAt === 'number' && Number.isFinite(raw.savedAt)
  if (!valid || now - raw.savedAt! > REPORT_DRAFT_TTL_MS || raw.savedAt! > now + 60_000) {
    removeKey(REPORT_DRAFT_KEY)
    return undefined
  }
  return raw as SavedReportDraft
}
export function readPendingReportDraft(now = Date.now()): SavedReportDraft | undefined {
  const raw = pruneExpiredReportDraft(now)
  if (!raw) return undefined
  const scope = personalAccountScope()
  if (!scope) return undefined
  if (raw.scope !== scope) {
    removeKey(REPORT_DRAFT_KEY)
    return undefined
  }
  return raw
}
export function markPendingReportDraftAutoOpened(now = Date.now()): void {
  const raw = readPendingReportDraft(now)
  if (!raw || raw.autoOpened) return
  wx.setStorageSync(REPORT_DRAFT_KEY, { ...raw, autoOpened: true })
}
export function clearPendingReportDraftIfMatches(conversationId: string, requestId: string, scope?: string | null): void {
  const cid = conversationId.trim()
  const rid = requestId.trim()
  if (!cid || !rid) return
  const raw = wx.getStorageSync(REPORT_DRAFT_KEY) as Partial<SavedReportDraft> | undefined
  if (!raw || typeof raw !== 'object') return
  if (raw.conversationId !== cid || raw.requestId !== rid) return
  if (scope && raw.scope !== scope) return
  removeKey(REPORT_DRAFT_KEY)
}
export function clearPendingReportDraft(): void { removeKey(REPORT_DRAFT_KEY) }
