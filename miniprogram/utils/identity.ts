// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#2256: what may be shown as a person's name. From desktop personalName() (digits wider here: dev-board#2267)
// (aiworkdeck #2206): emails, phone numbers (masked or not) and the desktop sign-in placeholder
// are not names. Cases: contract/fixtures/personal-name.json.
import { STRINGS } from './contract/strings'

// Desktop sign-in placeholder ("Local user") in every UI language, from the contract.
const PLACEHOLDERS = new Set(Object.values(STRINGS['identity.desktopLocalUser']))

// One explicit character set per class, identical on mini program, iOS and Android, so no regex engine
// decides (Java's \s is ASCII-only, ICU's \d is all of Unicode). SPACE is JavaScript's \s plus U+0085;
// DIGIT is ASCII plus the digit sets of the shipped locales (full-width, Arabic-Indic, Persian, Devanagari, Thai).
const SPACE = '\\t\\n\\u000b\\f\\r \\u0085\\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000\\ufeff'
const DIGIT = '0-9\\uff10-\\uff19\\u0660-\\u0669\\u06f0-\\u06f9\\u0966-\\u096f\\u0e50-\\u0e59'
const EMAIL = new RegExp(`^[^${SPACE}@]+@[^${SPACE}@]+$`)
const SEPARATORS = new RegExp(`[${SPACE}\\-()+]`, 'g')
const PHONE_LIKE = new RegExp(`^[${DIGIT}*]{7,}$`)
const DIGITS = new RegExp(`[${DIGIT}]`, 'g')
const EDGE_SPACE = new RegExp(`^[${SPACE}]+|[${SPACE}]+$`, 'g')

export function isContactIdentifier(value: string): boolean {
  if (EMAIL.test(value)) return true
  const compact = value.replace(SEPARATORS, '')
  return PHONE_LIKE.test(compact) && (compact.match(DIGITS) || []).length >= 4
}

/** The trimmed value if it can be shown as a name, else '' (caller shows its own fallback). */
export function personalName(value: string | null | undefined): string {
  const v = (value || '').replace(EDGE_SPACE, '')
  return !v || PLACEHOLDERS.has(v) || isContactIdentifier(v) ? '' : v
}
