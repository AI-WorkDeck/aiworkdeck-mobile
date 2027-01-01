// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { CaptureItem } from './Capture'
import { TransferState } from './TransferState'
import { organizingHeld } from './Organizing'

/**
 * Whose capture is it (dev-board#2949). `scope` is the verified account (site origin + user id, stable across
 * sign-ins); `session` the fingerprint of the session that proved it (Prefs.organizationScope, never the session).
 */
export interface UploadAccount {
  scope: string
  session: string
}

/** What a new capture records. `accountScope` is null until the session's account was verified. */
export interface CaptureStamp {
  accountScope: string | null
  captureSession: string | null
}

/**
 * Why the queue is not sending a capture with a project: taken under another account, with no account recorded,
 * waiting until the signed-in account is verified (not uploading meanwhile), or still being organized by the server.
 */
export enum UploadHold {
  otherAccount = 'otherAccount',
  confirmAccount = 'confirmAccount',
  verifyingAccount = 'verifyingAccount',
  organizing = 'organizing',
}

export function holdMessageKey(hold: UploadHold): string {
  if (hold === UploadHold.otherAccount) return 'queue.otherAccount'
  if (hold === UploadHold.organizing) return 'queue.stillOrganizing'
  return hold === UploadHold.verifyingAccount ? 'queue.accountVerifying' : 'queue.confirmAccount'
}

/** For the queue page, without network: `now` is the stamp of the current session. */
export function uploadHoldOf(item: CaptureItem, now: CaptureStamp): UploadHold | null {
  if (item.project === null || (item.state !== TransferState.waiting && item.state !== TransferState.failed)) return null
  if (item.accountScope !== null) {
    if (now.accountScope === null) return UploadHold.verifyingAccount
    return item.accountScope !== now.accountScope ? UploadHold.otherAccount : organizingHoldOf(item)
  }
  if (item.captureSession !== null && item.captureSession === now.captureSession) {
    return now.accountScope === null ? UploadHold.verifyingAccount : organizingHoldOf(item)
  }
  return UploadHold.confirmAccount
}

function organizingHoldOf(item: CaptureItem): UploadHold | null {
  return item.state === TransferState.waiting && organizingHeld(item.organizingSince, Date.now()) ? UploadHold.organizing : null
}

/** Held, not waiting for its turn: it stays on the phone, and "uploading" would be untrue. */
export function isHeldOnPhone(item: CaptureItem, now: CaptureStamp): boolean {
  return item.state === TransferState.waiting && uploadHoldOf(item, now) !== null
}

/**
 * The upload checks the capture against the session it actually sends with (dev-board#2949): a sign-in between
 * the queue's pick and the upload must not send one account's capture with another's session.
 */
export class UploadAccountChanged extends Error {
  constructor() {
    super('upload account changed')
  }
}

/** Whether the session stamped `now` (its verified account and its fingerprint) may send `item`. */
export function ownsCapture(item: CaptureItem, now: CaptureStamp): boolean {
  if (item.accountScope !== null) return item.accountScope === now.accountScope
  return item.captureSession !== null && item.captureSession === now.captureSession
}

/** Captures the queue may send for `account`: its own, and ones of this same session not verified yet. */
export function sendableFor(item: CaptureItem, account: UploadAccount): boolean {
  return item.accountScope === account.scope || (item.accountScope === null && item.captureSession === account.session)
}

export interface ProjectCount {
  name: string
  count: number
}

/**
 * What a retry will do. `ready` belong to `account`; `needsConfirmation` have no recorded account and go out only
 * after the user confirms `account`; `projects` counts both by project name, in queue order.
 */
export interface RetryPlan {
  account: UploadAccount | null
  ready: string[]
  needsConfirmation: string[]
  projects: ProjectCount[]
  skippedUnassigned: number
  skippedOtherAccount: number
}

export function retryPlanIsEmpty(plan: RetryPlan): boolean {
  return plan.ready.length === 0 && plan.needsConfirmation.length === 0
}

/**
 * `items` in queue order (oldest first); `ids` null = every failed capture, plus waiting ones this account would
 * not send by itself. `account` null = no account gate.
 */
export function buildRetryPlan(items: CaptureItem[], ids: string[] | null, account: UploadAccount | null): RetryPlan {
  const ready: string[] = []
  const unconfirmed: string[] = []
  const projects: ProjectCount[] = []
  let unassigned: number = 0
  let other: number = 0
  for (const item of items) {
    if (ids !== null && !ids.includes(item.id)) continue
    const candidate: boolean = item.state === TransferState.failed ||
      (item.state === TransferState.waiting &&
        ((account !== null && item.accountScope !== account.scope) || organizingHeld(item.organizingSince, Date.now())))
    if (!candidate) continue
    if (item.project === null) { unassigned++; continue }
    if (account === null || item.accountScope === account.scope) ready.push(item.id)
    else if (item.accountScope !== null) { other++; continue }
    else if (item.captureSession !== null && item.captureSession === account.session) ready.push(item.id)
    else unconfirmed.push(item.id)
    const name: string = item.project.name
    const found: ProjectCount | undefined = projects.find((p: ProjectCount): boolean => p.name === name)
    if (found !== undefined) found.count++
    else projects.push({ name: name, count: 1 })
  }
  const plan: RetryPlan = {
    account: account, ready: ready, needsConfirmation: unconfirmed, projects: projects,
    skippedUnassigned: unassigned, skippedOtherAccount: other,
  }
  return plan
}

export function sameAccount(a: UploadAccount | null, b: UploadAccount | null): boolean {
  if (a === null || b === null) return a === b
  return a.scope === b.scope && a.session === b.session
}
