// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
/**
 * 同一件影像的上一次上传还在整理（dev-board#3198）：不算失败，编号不变，稍后再传。
 * 只认 reason，不看 message。
 */

/** 自动再发的开关，默认关：关着时停下，写明还在整理，由用户手动再传。 */
export const autoResend = { organizing: false }

const FIRST_DELAY_MS = 30_000
const MAX_DELAY_MS = 120_000
const LIMIT_MS = 10 * 60_000

export function isOrganizing(body: unknown): boolean {
  return !!body && typeof body === 'object' && (body as { reason?: unknown }).reason === 'CAPTURE_ORGANIZING'
}

/** 不再自动发了：开关关着，或从第一次收到这种回答算起已满 10 分钟。 */
export function organizingHeld(since: number | undefined, now = Date.now()): boolean {
  return since !== undefined && (!autoResend.organizing || now - since >= LIMIT_MS)
}

/** 下一次隔多久：已经等了多久就再等多久，最短 30 秒，最长 2 分钟，不越过 10 分钟。 */
export function organizingDelay(since: number, now = Date.now()): number {
  const waited = Math.max(0, now - since)
  return Math.min(MAX_DELAY_MS, Math.max(FIRST_DELAY_MS, waited), Math.max(0, LIMIT_MS - waited))
}
