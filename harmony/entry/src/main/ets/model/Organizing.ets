// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
/**
 * The server is still organizing an earlier upload of the same capture (dev-board#3198): not a failure, the same
 * capture is sent again later under the same id. Known by its `reason`, never by its message.
 */
const FIRST_DELAY_MS: number = 30000
const MAX_DELAY_MS: number = 120000
const LIMIT_MS: number = 600000

/** Sending again by itself. Off: the capture stays on the phone and says so until the user retries it. */
export class OrganizingResend {
  static on: boolean = false
}

export class CaptureOrganizingError extends Error {
  constructor() {
    super('capture still being organized')
  }
}

export function isOrganizing(body: Record<string, Object>): boolean {
  return body['reason'] === 'CAPTURE_ORGANIZING'
}

/** Not sent by itself any more: the switch is off, or it is 10 minutes since the first such answer. `since` 0 = none. */
export function organizingHeld(since: number, now: number): boolean {
  return since > 0 && (!OrganizingResend.on || now - since >= LIMIT_MS)
}

/** As long again as it has waited, between 30 seconds and 2 minutes, and not past the 10 minutes. */
export function organizingDelay(since: number, now: number): number {
  const waited: number = Math.max(0, now - since)
  return Math.min(MAX_DELAY_MS, Math.max(FIRST_DELAY_MS, waited), Math.max(0, LIMIT_MS - waited))
}
