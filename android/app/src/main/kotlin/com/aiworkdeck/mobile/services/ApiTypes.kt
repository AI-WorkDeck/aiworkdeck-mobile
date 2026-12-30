package com.aiworkdeck.mobile.services

import kotlinx.serialization.Serializable

@Serializable
data class AccountUser(
    val id: Long,
    val username: String,
    val displayName: String,
    val avatarUrl: String? = null,
    val role: String? = null,
)

@Serializable
data class LoginResult(
    val sessionId: String,
    val isNewUser: Boolean? = null,
    val mustBindPhone: Boolean? = null,
    val user: AccountUser,
)

@Serializable
data class MediaStatus(
    val clientMediaId: String,
    val delivered: Boolean,
    val waitingSeconds: Long,
    val expiresAt: String? = null,
    val projectUid: String? = null,
    val fileUid: String? = null,
    val fileId: Long? = null,
)

@Serializable
data class MediaUsage(val usedBytes: Long, val quotaBytes: Long,
    val persistentUsedBytes: Long? = null, val persistentQuotaBytes: Long? = null,
    val persistentQuotaAvailable: Boolean? = null) {
    val persistentCloud: CloudWritable get() {
        // The server answers this way when it could not read the quota (billing unreachable), so it is not a "no".
        val quota = persistentQuotaBytes ?: return CloudWritable.unknown
        if (persistentQuotaAvailable == false) return CloudWritable.unknown
        return if (quota > (persistentUsedBytes ?: 0)) CloudWritable.yes else CloudWritable.no
    }
}

/**
 * Whether the account can store files in the cloud for good (dev-board#2949). [no] only when the server said so;
 * offline, a timeout or a server error is [unknown], and then nothing the user chose is changed.
 */
enum class CloudWritable { yes, no, unknown }

@Serializable
data class SubscriptionBalance(val active: Boolean, val availableCents: Long,
    val monthlyLimitCents: Long, val monthlyUsedCents: Long,
    val weeklyLimitCents: Long, val weeklyUsedCents: Long)

/** 统一账户余额（dev-board#425/#429）。金额整数分；plan 是计费档位（paid/free），
 * 不是套餐名，上游没给这个字段时才是 null——不得直接渲染给用户。 */
@Serializable
data class BillingBalance(val balanceCents: Long, val currency: String, val plan: String? = null,
    val subscription: SubscriptionBalance? = null,
    /** 计费线 standard / circle / bqt；旧服务器缺席时按 standard。 */
    val billingLine: String? = null)

/**
 * GET /api/mobile/billing/subscription/wxpay/quote (POLISH M3). available=false carries only [reason]
 * (disabled / channel_unavailable / appstore_subscription_active / not_connected); the server picks the SKU
 * and price, the client sends both back unchanged when ordering.
 */
@Serializable
data class ProQuote(
    val available: Boolean,
    val reason: String? = null,
    val skuId: String? = null,
    val amountCents: Long = 0,
    val standardAmountCents: Long = 0,
    val introEligible: Boolean = false,
    val introRemainingMonths: Int = 0,
    val days: Int = 0,
)

/**
 * 信封 code=1 时 /api/mobile/billing 系列接口附带的机器可读判别位（dev-board#425 复审 C2）。
 * 四端一律按它分支，禁止匹配 message 措辞——message 经服务端 LangText 按语言产文案，
 * 英文部署下会整条变英文，硬编码中文串必然全部落空。取值与 contract/api/mobile-v1.yaml
 * 的 Envelope.kind 同一套。
 */
enum class EnvelopeKind {
    DISABLED, UNAVAILABLE, NOT_CONNECTED, NOT_FOUND, REJECTED, REVIEW_ACCOUNT, ALREADY_PAID, IDEMPOTENCY_CONFLICT,
    /** Uploads (dev-board#484): the project uses local AI only / its desktop has not said yet / no valid permit was sent. */
    UPLOAD_RESTRICTED, UPLOAD_POLICY_UNKNOWN, UPLOAD_PERMIT_REQUIRED;

    /** Only the user can do something about these two; every other failed upload is retried automatically. */
    val refusesUploads: Boolean get() = this == UPLOAD_RESTRICTED || this == UPLOAD_POLICY_UNKNOWN

    companion object {
        /** 未知/缺席的 kind 一律解成 null，不猜、不抛——调用方按「读不到」降级。 */
        fun fromRaw(raw: String?): EnvelopeKind? = raw?.let { r -> entries.firstOrNull { it.name == r } }
    }
}

@Serializable
data class CloudConsent(
    /** ask: not answered yet. blocked: said no. ok: go ahead (agreed, or the models used stay in mainland China). */
    val state: String,
    /** yes, no, or empty when not answered. */
    val answer: String = "",
)

@Serializable
data class CaptureOrganization(val state: String, val originalName: String? = null, val fileName: String? = null, val archiveName: String? = null, val tags: List<String> = emptyList(),
                               /** Server's own sentence for a refusal the user can act on (dev-board#2377), in the request language. Absent on other failures. */
                               val notice: String? = null) {
    val caption: String get() {
        val key = when (state) { "ready" -> "ready"; "needs_review" -> "review"; "unknown" -> "unknown"; else -> "notApplied" }
        return notice?.trim()?.takeIf { key == "notApplied" && it.isNotEmpty() } ?: com.aiworkdeck.mobile.design.tr("organize.$key")
    }
}

@Serializable
data class UploadResult(val code: Int, val id: Long, val clientMediaId: String, val delivered: Boolean,
                        val projectUid: String? = null, val fileUid: String? = null, val fileId: Long? = null,
                        val organization: CaptureOrganization? = null)
