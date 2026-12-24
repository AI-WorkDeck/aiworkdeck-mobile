package com.aiworkdeck.mobile.design

import androidx.compose.runtime.mutableStateOf
import com.aiworkdeck.contract.ContractBrand
import com.aiworkdeck.contract.ContractLocale
import com.aiworkdeck.contract.ContractStrings
import com.aiworkdeck.mobile.services.AccountRegion

/**
 * 契约文案。默认跟随账号区域（大陆版 zh-Hans、海外版 en），当用户主动选了语言偏好时以偏好为准。
 *
 * locale 放在 Compose 快照状态里：界面里每处 tr() 都读了它，换语言时读过它的界面自动重绘，
 * 不用逐屏通知。非界面调用（通知、Worker）读到的就是当下的值。
 */
object L10n {
    const val SYSTEM_PREFERENCE = "system"
    private val state = mutableStateOf(offered("zh-Hans", "zh-Hans"))
    private val prefState = mutableStateOf(SYSTEM_PREFERENCE)

    val supportedLocales: List<ContractLocale>
        get() = ContractBrand.supportedLocales

    var locale: String
        get() = state.value
        set(value) { state.value = value }

    var preference: String
        get() = prefState.value
        set(value) { prefState.value = value }

    /** Account site whose offers the texts describe; follows the region. */
    @Volatile var site: String = ContractBrand.defaultSite

    val wireCode: String
        get() {
            val cur = locale
            return supportedLocales.firstOrNull { it.code == cur }?.wireCode
                ?: if (cur == "en") "en-US" else "zh-CN"
        }

    val isRtl: Boolean
        get() = supportedLocales.firstOrNull { it.code == locale }?.dir == "rtl"

    val currentDisplayName: String
        get() = if (preference == SYSTEM_PREFERENCE) {
            tr("settings.languageFollowSystem")
        } else {
            supportedLocales.firstOrNull { it.code == preference }?.nativeName ?: preference
        }

    /** A language this brand offers: the wanted one, else the fallback, else the brand's default. */
    fun offered(wanted: String, fallback: String, codes: List<String> = supportedLocales.map { it.code }): String =
        listOf(wanted, fallback).firstOrNull { it in codes } ?: ContractBrand.defaultLocale

    fun normalize(raw: String?, fallback: String = "zh-Hans"): String {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) return offered(fallback, fallback)
        if (supportedLocales.any { it.code == trimmed }) return trimmed
        val norm = trimmed.replace('_', '-').lowercase()
        supportedLocales.firstOrNull {
            it.code.lowercase() == norm || it.wireCode.lowercase() == norm
        }?.let { return it.code }
        if (norm.startsWith("zh-hant") || norm == "zh-tw" || norm == "zh-hk" || norm == "zh-mo") {
            return offered("zh-Hant", fallback)
        }
        if (norm.startsWith("zh")) return offered("zh-Hans", fallback)
        if (norm.startsWith("pt")) return offered("pt-BR", fallback)
        val primary = norm.substringBefore('-')
        if (primary == "in") return offered("id", fallback)
        supportedLocales.firstOrNull { it.code.lowercase() == primary }?.let { return it.code }
        return offered(fallback, fallback)
    }

    /** The phone's language tag; tests replace it. */
    @Volatile var systemTag: () -> String = { java.util.Locale.getDefault().toLanguageTag() }

    /** The phone's language when the app supports it, else [fallback] (the account region's language). */
    fun resolveSystemLocale(fallback: String = "zh-Hans"): String = normalize(systemTag(), fallback)

    private val countryToLocale: Map<String, String> = mapOf(
        "CN" to "zh-Hans", "SG" to "zh-Hans",
        "TW" to "zh-Hant", "HK" to "zh-Hant", "MO" to "zh-Hant",
        "JP" to "ja", "KR" to "ko",
        "TH" to "th", "MY" to "ms", "BN" to "ms", "ID" to "id", "VN" to "vi",
        "FR" to "fr", "MC" to "fr",
        "DE" to "de", "AT" to "de", "LI" to "de",
        "ES" to "es", "MX" to "es", "AR" to "es", "CO" to "es", "CL" to "es", "PE" to "es",
        "BR" to "pt-BR", "PT" to "pt-BR",
        "IT" to "it",
        "RU" to "ru", "BY" to "ru", "KZ" to "ru",
        "GR" to "el", "CY" to "el",
        "TR" to "tr", "NL" to "nl", "IN" to "hi",
        "SA" to "ar", "AE" to "ar", "EG" to "ar", "QA" to "ar", "KW" to "ar", "MA" to "ar",
        "US" to "en", "GB" to "en", "AU" to "en", "CA" to "en", "NZ" to "en", "IE" to "en"
    )

    fun matchCountryToLocale(countryCode: String?): String? {
        val code = countryCode?.trim()?.uppercase().orEmpty()
        if (code.length != 2) return null
        return countryToLocale[code]
    }

    fun applyPreference(pref: String?, region: AccountRegion) {
        site = region.raw
        val valid = if (pref.isNullOrEmpty() || pref == SYSTEM_PREFERENCE) {
            SYSTEM_PREFERENCE
        } else {
            normalize(pref, region.locale)
        }
        preference = valid
        // "Follow system" follows the phone (a zh-TW phone opens in zh-Hant); the account region's language is only the
        // fallback for phone languages the app doesn't support (X48).
        locale = if (valid == SYSTEM_PREFERENCE) resolveSystemLocale(region.locale) else valid
    }

    /** 启动时与登录页切区域时调：偏好为 system 时跟随手机语言，手机语言不支持时才落到区域语言。 */
    fun follow(region: AccountRegion) {
        site = region.raw
        locale = if (preference == SYSTEM_PREFERENCE) resolveSystemLocale(region.locale) else normalize(preference, region.locale)
    }
}

/** The variant of a text that asks for a plan or a top-up, when the account site sells none. */
private fun soldKey(key: String): String {
    val site = ContractBrand.sites[L10n.site] ?: return key
    return when {
        !site.plan && "$key.noPlan" in ContractStrings.table -> "$key.noPlan"
        !site.topUp && "$key.noTopUp" in ContractStrings.table -> "$key.noTopUp"
        else -> key
    }
}

/** 回退顺序：requested → (zh-Hant → zh-Hans) → en → zh-Hans → key。 */
fun tr(key: String, vars: Map<String, Any> = emptyMap()): String {
    val entry = ContractStrings.table[soldKey(key)]
    val target = L10n.locale
    var s = entry?.get(target)?.takeIf { it.isNotEmpty() }
    if (s == null && target == "zh-Hant") {
        s = entry?.get("zh-Hans")?.takeIf { it.isNotEmpty() }
    }
    if (s == null) {
        s = entry?.get("en")?.takeIf { it.isNotEmpty() }
    }
    if (s == null) {
        s = entry?.get("zh-Hans")?.takeIf { it.isNotEmpty() }
    }
    var out = withBrand(s ?: key, target)
    for ((k, v) in vars) out = out.replace("{$k}", v.toString())
    return out
}

/**
 * Puts the brand's name and addresses in place of `[[brand]]` and the other tokens. Runs before the {x} values go in,
 * so text a user typed is never touched.
 */
internal fun withBrand(text: String, locale: String): String {
    if ("[[" !in text) return text
    val tokens = ContractBrand.tokens[locale] ?: ContractBrand.tokens[ContractBrand.defaultLocale] ?: return text
    return tokens.entries.fold(text) { out, (key, value) -> out.replace("[[$key]]", value) }
}
