// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { CaptureItem } from './Capture'
import { CaptureStamp, ownsCapture } from './UploadAccount'

/**
 * What the signed-in account does not see of the captures on this phone (dev-board#3091). Pages show only how many,
 * never a picture or a project name. Nothing here is deleted: a capture shows again once its account is back.
 */
export interface HiddenCaptures {
  /** Taken with another account. */
  otherAccount: number
  /** The signed-in account is not verified yet, so nobody knows whose these are. */
  verifying: number
  /** No recorded account (taken before captures recorded one). The user may ask to see exactly these. */
  unrecorded: string[]
  /** The account these were hidden from. */
  accountScope: string | null
}

export interface CaptureSplit {
  visible: CaptureItem[]
  hidden: HiddenCaptures
}

export function nothingHidden(): HiddenCaptures {
  return { otherAccount: 0, verifying: 0, unrecorded: [], accountScope: null }
}

export function hasHidden(h: HiddenCaptures): boolean {
  return h.otherAccount > 0 || h.verifying > 0 || h.unrecorded.length > 0
}

/**
 * Splits every capture on the phone into what the session `now` may see and what it may not. `viewed` are the
 * captures without a recorded account that this account asked to see. The only place that decides this.
 */
export function splitCaptures(all: CaptureItem[], now: CaptureStamp, viewed: string[]): CaptureSplit {
  const visible: CaptureItem[] = []
  const hidden: HiddenCaptures = nothingHidden()
  hidden.accountScope = now.accountScope
  const asked: Set<string> = new Set<string>(viewed)
  for (const item of all) {
    if (ownsCapture(item, now)) visible.push(item)
    else if (now.accountScope === null) hidden.verifying++
    else if (item.accountScope !== null) hidden.otherAccount++
    else if (asked.has(item.id)) visible.push(item)
    else hidden.unrecorded.push(item.id)
  }
  const split: CaptureSplit = { visible: visible, hidden: hidden }
  return split
}
