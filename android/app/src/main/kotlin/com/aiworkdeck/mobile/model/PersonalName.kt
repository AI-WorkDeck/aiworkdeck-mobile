package com.aiworkdeck.mobile.model

import com.aiworkdeck.contract.ContractStrings

/**
 * dev-board#2256: what may be shown as a person's name. Same rule as desktop personalName()
 * (aiworkdeck #2206) and miniprogram/utils/identity.ts: emails, phone numbers (masked or not)
 * and the desktop sign-in placeholder are not names. Cases: contract/fixtures/personal-name.json.
 */
object PersonalName {
    /** Desktop sign-in placeholder ("Local user") in every UI language, from the contract. */
    private val placeholders: Set<String> = ContractStrings.table["identity.desktopLocalUser"]?.values?.toSet() ?: emptySet()
    private val email = Regex("^[^\\s@]+@[^\\s@]+$")
    private val separators = Regex("[\\s\\-()+]")
    private val phoneLike = Regex("^[\\d*]{7,}$")

    fun isContactIdentifier(value: String): Boolean {
        if (email.matches(value)) return true
        val compact = value.replace(separators, "")
        return phoneLike.matches(compact) && compact.count { it.isDigit() } >= 4
    }

    /** The trimmed value if it can be shown as a name, else "" (caller shows its own fallback). */
    fun of(value: String?): String {
        val v = value?.trim().orEmpty()
        return if (v.isEmpty() || v in placeholders || isContactIdentifier(v)) "" else v
    }
}
