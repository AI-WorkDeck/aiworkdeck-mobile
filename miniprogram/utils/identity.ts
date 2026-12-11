// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#2256: what may be shown as a person's name. Same rule as desktop personalName()
// (aiworkdeck #2206): emails, phone numbers (masked or not) and the desktop sign-in placeholder
// are not names. Cases: contract/fixtures/personal-name.json.
import { STRINGS } from './contract/strings'

// Desktop sign-in placeholder ("Local user") in every UI language, from the contract.
const PLACEHOLDERS = new Set(Object.values(STRINGS['identity.desktopLocalUser']))

export function isContactIdentifier(value: string): boolean {
  if (/^[^\s@]+@[^\s@]+$/.test(value)) return true
  const compact = value.replace(/[\s\-()+]/g, '')
  return /^[\d*]{7,}$/.test(compact) && (compact.match(/\d/g) || []).length >= 4
}

/** The trimmed value if it can be shown as a name, else '' (caller shows its own fallback). */
export function personalName(value: string | null | undefined): string {
  const v = (value || '').trim()
  return !v || PLACEHOLDERS.has(v) || isContactIdentifier(v) ? '' : v
}
