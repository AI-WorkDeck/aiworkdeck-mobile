// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.model

import com.aiworkdeck.contract.ContractStrings

/**
 * dev-board#2256: what may be shown as a person's name. From desktop personalName() (digits wider here: dev-board#2267)
 * (aiworkdeck #2206) and miniprogram/utils/identity.ts: emails, phone numbers (masked or not)
 * and the desktop sign-in placeholder are not names. Cases: contract/fixtures/personal-name.json.
 */
object PersonalName {
    /** Desktop sign-in placeholder ("Local user") in every UI language, from the contract. */
    private val placeholders: Set<String> = ContractStrings.table["identity.desktopLocalUser"]?.values?.toSet() ?: emptySet()
    // One explicit character set per class, identical on mini program, iOS and Android, so no regex engine
    // decides (Java's \s is ASCII-only, ICU's \d is all of Unicode). SPACE is JavaScript's \s plus U+0085;
    // DIGIT is ASCII plus the digit sets of the shipped locales (full-width, Arabic-Indic, Persian, Devanagari, Thai).
    private const val SPACE = "\\t\\n\\u000B\\f\\r \\u0085\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF"
    private const val DIGIT = "0-9\\uFF10-\\uFF19\\u0660-\\u0669\\u06F0-\\u06F9\\u0966-\\u096F\\u0E50-\\u0E59"
    private val email = Regex("^[^$SPACE@]+@[^$SPACE@]+$")
    private val separators = Regex("[$SPACE\\-()+]")
    private val phoneLike = Regex("^[$DIGIT*]{7,}$")
    private val digits = Regex("[$DIGIT]")
    private val edgeSpace = Regex("^[$SPACE]+|[$SPACE]+\\z") // \z: Java's $ also matches before a final U+0085

    fun isContactIdentifier(value: String): Boolean {
        if (email.matches(value)) return true
        val compact = value.replace(separators, "")
        return phoneLike.matches(compact) && digits.findAll(compact).count() >= 4
    }

    /** The trimmed value if it can be shown as a name, else "" (caller shows its own fallback). */
    fun of(value: String?): String {
        val v = value.orEmpty().replace(edgeSpace, "")
        return if (v.isEmpty() || v in placeholders || isContactIdentifier(v)) "" else v
    }
}
