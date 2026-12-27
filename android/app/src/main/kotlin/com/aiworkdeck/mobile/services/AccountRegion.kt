package com.aiworkdeck.mobile.services

import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.contract.ContractCapabilities
import com.aiworkdeck.mobile.model.RelayProject
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull

/**
 * 账号区域（dev-board#837）：大陆站与国际站是两套独立账号体系，主机不同、账号不通。
 *
 * 区域只在未登录的登录页切换，登录后固定；换区 = 退出登录后在登录页重选。
 * 所有接口都打 [baseUrl]，Backend 每次发请求现取，不缓存。
 */
enum class AccountRegion(val raw: String, val baseUrl: String, val locale: String, val appLanguage: String) {
    cn("cn", "https://addin.aiworkdeck.com", "zh-Hans", "zh-CN"),
    intl("intl", "https://addin.workdeck.ai", "en", "en-US");

    // locale：界面语言跟着区域走（大陆版中文、海外版英文），见 L10n.follow。
    // appLanguage：请求头 X-App-Language 的值，后端据此选报错语言。

    /** 国际站没有短信通道（阿里云只有大陆签名），只能邮箱验证码登录。 */
    val allowsPhoneLogin: Boolean get() = this == cn

    /** 余额与计费区块：大陆/国际两区均展示（国际版登大陆号只读展示 CNY 余额，不放充值入口）。 */
    val showsBilling: Boolean get() = true

    /** 开关翻到的另一边。 */
    val other: AccountRegion get() = if (this == cn) intl else cn

    /** 设置页「账号区域」行与登录页切换控件的文案键。 */
    val labelKey: String get() = "login.region.$raw"

    companion object {
        /**
         * 本机区域：存过就用存的，没存过（全新安装、或本功能上线前就登录着的老用户）走 flavor 缺省值
         * ——老用户因此零迁移，仍打原来那台主机。认不出的值同样退回缺省。
         */
        fun resolve(stored: String?, default: AccountRegion): AccountRegion =
            entries.firstOrNull { it.raw == stored } ?: default

        /** flavor 的 BuildConfig.DEFAULT_REGION → 枚举；认不出按大陆处理。 */
        fun ofDefault(raw: String): AccountRegion = resolve(raw, cn)
    }
}

/** 登录页翻区域时要一起改的本机偏好。[Prefs] 实现它；单测用内存假实现。 */
interface RegionPrefs {
    var accountRegion: AccountRegion
    var selectedProject: RelayProject?
}

/**
 * 登录页翻到另一区：记下新区；清掉存着的当前项目——那是另一站账号的桌面端项目，
 * 登进这一站后不能直接落到它上面；界面语言当场跟着换。返回新区。
 */
fun switchAccountRegion(prefs: RegionPrefs): AccountRegion {
    val next = prefs.accountRegion.other
    prefs.accountRegion = next
    prefs.selectedProject = null
    L10n.follow(next)
    return next
}

/** 站外引导（大陆 flavor + 大陆账号区域）。 */
fun showsExternalRecharge(flavor: String, region: AccountRegion, channel: String): Boolean =
    flavor != "intl" && region == AccountRegion.cn && channel != "false"

/**
 * Whether Settings offers pay as you go to this account: Settings hides the entry, and every sentence naming it, by this
 * one answer. BQT accounts have no entry. [unknown]: the balance has not been read, so nothing is promised.
 */
enum class PostpaidEntry { available, bqt, unknown }

fun postpaidEntry(balance: BillingBalance?): PostpaidEntry = when {
    balance == null -> PostpaidEntry.unknown
    balance.billingLine == "bqt" -> PostpaidEntry.bqt
    else -> PostpaidEntry.available
}

/** Whether an account without cloud access gets the Pro button next to that sentence. [sold]: this edition sells Pro to this region. */
fun offersPro(access: CloudAccess?, entry: PostpaidEntry, sold: Boolean): Boolean =
    sold && access?.frozen != true && entry != PostpaidEntry.bqt

/**
 * Text key for "no cloud access" ([base]: backup.subscriptionRequired or personal.subscription). Pay as you go is named
 * only where Settings of this app can turn it on: this account has the entry and the server has a switch for it. [billing]
 * is raw JSON: a wrong type reads as "not offered". Pro is sold only in the mainland edition, so the Play build says so to
 * mainland accounts. `.intl` names no way to pay; it also serves BQT accounts, who cannot buy Pro here.
 */
fun cloudNoticeKey(
    base: String,
    access: CloudAccess?,
    billing: JsonElement?,
    entry: PostpaidEntry,
    flavor: String,
    region: AccountRegion,
    channel: String = ContractCapabilities.recharge,
): String {
    val offer = billing as? JsonObject
    fun flag(name: String) = (offer?.get(name) as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull
    return when {
        access?.frozen == true || flag("accepted") == true -> "postpaid.restricted"
        entry == PostpaidEntry.bqt -> "$base.intl"
        entry == PostpaidEntry.available && showsExternalRecharge(flavor, region, channel) && flag("accepted") == false && flag("acceptEnabled") == true &&
            offer?.get("egressPrice") is JsonObject -> "$base.postpaid"
        region == AccountRegion.intl -> "$base.intl"
        flavor == "intl" && base == "personal.subscription" -> "personal.subscription.mainland"
        else -> base
    }
}

/** The notice links to the account section only where something can be done there. */
fun subscriptionNoticeLinksAccount(flavor: String): Boolean = flavor != "intl"

/** Settings shows the subscription row when there is one, or when this edition can sell one. */
fun showsSubscriptionRow(flavor: String, active: Boolean): Boolean = active || flavor != "intl"

/**
 * Personal Pro with WeChat APP pay (POLISH M3): mainland edition + mainland account, and only once the
 * contract flag is flipped. The server has its own switch on top (the quote answers available=false).
 */
fun showsWxpayPro(
    flavor: String,
    region: AccountRegion,
    enabled: Boolean = ContractCapabilities.androidWxpayPro || com.aiworkdeck.mobile.BuildConfig.WXPAY_PRO_TEST,
): Boolean = flavor == "cn" && region == AccountRegion.cn && enabled

/** Google Play 消耗型内购仅在 intl flavor + 国际区账号下开放（dev-board#665）。 */
fun showsPlayRecharge(
    flavor: String,
    region: AccountRegion,
    playEnabled: Boolean = ContractCapabilities.androidPlayRecharge,
): Boolean = flavor == "intl" && region == AccountRegion.intl && playEnabled

/** Purchases already paid in Google Play are collected here even when nothing is sold any more. */
fun recoversPlayPurchases(flavor: String, region: AccountRegion): Boolean = flavor == "intl" && region == AccountRegion.intl

fun mobilePrivacyUrl(flavor: String): String = if (flavor == "intl")
    "https://workdeck.ai/mobile-account/en/privacy?site=intl"
else "https://www.aiworkdeck.com/zh/legal/mobile-privacy?site=cn"

fun mobileTermsUrl(flavor: String): String = if (flavor == "intl")
    "https://workdeck.ai/mobile-account/en/terms?site=intl"
else "https://www.aiworkdeck.com/zh/legal/terms?site=cn"
