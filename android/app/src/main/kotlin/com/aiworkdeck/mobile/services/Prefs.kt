package com.aiworkdeck.mobile.services

import android.content.Context
import com.aiworkdeck.contract.ContractCapabilities
import com.aiworkdeck.mobile.model.ArchiveMoveAccount
import com.aiworkdeck.mobile.model.RelayProject
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** 本机偏好：文件 "prefs"，非敏感设置（相册开关、当前项目、图集的看法），不加密。仅此文件依赖 Android，不参与 JVM 单测。 */
class Prefs(context: Context, private val defaultRegion: AccountRegion) : RegionPrefs {
    private val prefs = context.getSharedPreferences("prefs", Context.MODE_PRIVATE)
    private val json = Json { ignoreUnknownKeys = true; explicitNulls = false }

    fun organizeCaptures(scope: String?): Boolean = scope != null && prefs.getBoolean("captureOrganize.enabled.$scope", false)
    fun setOrganizeCaptures(scope: String?, enabled: Boolean) {
        if (scope != null) prefs.edit().putBoolean("captureOrganize.enabled.$scope", enabled).apply()
    }
    fun removeOrganizationResults(ids: Set<String>) {
        val editor = prefs.edit()
        for (key in prefs.all.keys) if (key.startsWith("captureOrganize.result.") && ids.any { key.endsWith(".$it") }) editor.remove(key)
        editor.apply()
    }
    @Synchronized fun clearOrganization(scope: String?) {
        if (scope == null) return
        val editor = prefs.edit().remove("captureOrganize.enabled.$scope")
        for (key in prefs.all.keys) if (key.startsWith("captureOrganize.result.$scope.")) editor.remove(key)
        editor.apply()
    }
    fun organizationResult(scope: String?, id: String): CaptureOrganization? {
        if (scope == null) return null
        return prefs.getString("captureOrganize.result.$scope.$id", null)?.let { try { json.decodeFromString<CaptureOrganization>(it) } catch (_: Exception) { null } }
    }
    fun saveOrganization(scope: String?, id: String, result: CaptureOrganization) {
        if (scope != null) prefs.edit().putString("captureOrganize.result.$scope.$id", json.encodeToString(result)).apply()
    }

    /** 记下「这个会话核实过是哪个用户」。移动事务按用户绑定，跨会话轮换稳定（镜像 iOS WatchAccountScope）。 */
    fun rememberVerifiedUser(userId: Long, sessionId: String, baseUrl: String) {
        if (userId <= 0 || sessionId.isEmpty()) return
        prefs.edit()
            .putString("archiveMoveAccount.session", ArchiveMoveAccount.sessionFingerprint(baseUrl, sessionId))
            .putString("archiveMoveAccount.binding", ArchiveMoveAccount.binding(baseUrl, userId))
            .apply()
    }

    /** 没核实过当前会话就是 null——长事务不用按会话的兜底绑定。 */
    fun stableAccountBinding(sessionId: String, baseUrl: String): String? {
        if (prefs.getString("archiveMoveAccount.session", null) != ArchiveMoveAccount.sessionFingerprint(baseUrl, sessionId)) return null
        return prefs.getString("archiveMoveAccount.binding", null)
    }

    var notificationPermissionAsked: Boolean
        get() = prefs.getBoolean("notificationPermissionAsked", false)
        set(value) { prefs.edit().putBoolean("notificationPermissionAsked", value).apply() }

    var privacyConsentVersion: String?
        get() = prefs.getString("privacyConsentVersion", null)
        set(value) { prefs.edit().putString("privacyConsentVersion", value).apply() }

    val hasPrivacyConsent: Boolean
        get() = privacyConsentVersion == ContractCapabilities.privacyPolicyVersion

    var saveToAlbum: Boolean
        get() = prefs.getBoolean(KEY_SAVE_TO_ALBUM, true)
        set(value) { prefs.edit().putBoolean(KEY_SAVE_TO_ALBUM, value).apply() }

    /**
     * 账号区域（dev-board#837）。没存过就是 flavor 缺省值——包括本功能上线前就登录着的老用户，
     * 他们因此零迁移、仍打原来的主机。只由登录页（未登录态）写入。
     */
    override var accountRegion: AccountRegion
        get() = AccountRegion.resolve(prefs.getString(KEY_ACCOUNT_REGION, null), defaultRegion)
        set(value) { prefs.edit().putString(KEY_ACCOUNT_REGION, value.raw).apply() }

    override var selectedProject: RelayProject?
        get() = prefs.getString(KEY_SELECTED_PROJECT, null)?.let {
            try { json.decodeFromString<RelayProject>(it) } catch (e: Exception) { null }
        }
        set(value) {
            val editor = prefs.edit()
            if (value == null) editor.remove(KEY_SELECTED_PROJECT) else editor.putString(KEY_SELECTED_PROJECT, json.encodeToString(value))
            editor.apply()
        }

    /** R1 D1: name of the capture project that is no longer available from the desktop; kept until the next choice. */
    var removedProjectName: String?
        get() = prefs.getString(KEY_REMOVED_PROJECT, null)
        set(value) { prefs.edit().apply { if (value == null) remove(KEY_REMOVED_PROJECT) else putString(KEY_REMOVED_PROJECT, value) }.apply() }

    /** 最近选过的项目（只存 id，最多 5 个，新的在前）。项目条目不是凭据，存这儿即可。与 iOS `RecentProjects` 对齐。 */
    val recentProjectIds: List<String>
        get() = prefs.getString(KEY_RECENT_PROJECTS, null)?.split('\n')?.filter { it.isNotEmpty() } ?: emptyList()

    fun useRecentProject(id: String) {
        val ids = (listOf(id) + recentProjectIds.filter { it != id }).take(5)
        prefs.edit().putString(KEY_RECENT_PROJECTS, ids.joinToString("\n")).apply()
    }

    /**
     * 图集怎么看：列数、网格/列表、正在看的项目。
     * 存这儿而不是 `rememberSaveable`：后者只跨配置变更，进程被杀（现场把 app 切后台一会儿
     * 就会）回来又是默认 3 列网格。与 iOS 的 `@AppStorage("libraryColumns"/"libraryViewMode")` 对齐。
     */
    var libraryColumns: Int
        get() = prefs.getInt(KEY_LIBRARY_COLUMNS, 3)
        set(value) { prefs.edit().putInt(KEY_LIBRARY_COLUMNS, value).apply() }

    var libraryViewMode: String
        get() = prefs.getString(KEY_LIBRARY_VIEW_MODE, null) ?: "grid"
        set(value) { prefs.edit().putString(KEY_LIBRARY_VIEW_MODE, value).apply() }

    /** 正在看的项目：可能是已经没记录的项目，图集自己会退回第一项，所以这里只记不校验。 */
    var libraryViewingProject: String?
        get() = prefs.getString(KEY_LIBRARY_VIEWING_PROJECT, null)
        set(value) {
            val editor = prefs.edit()
            if (value == null) editor.remove(KEY_LIBRARY_VIEWING_PROJECT) else editor.putString(KEY_LIBRARY_VIEWING_PROJECT, value)
            editor.apply()
        }

    /** 微信 APP 支付待确认订单（PendingRechargeStore 的落盘处）：幂等键与单号，不是凭据。 */
    val pendingRecharge: PendingRechargeStore = PendingRechargeStore(
        read = { prefs.getString(KEY_PENDING_RECHARGE, null) },
        // commit 而不是 apply：幂等键必须在发请求之前真正落盘（扛进程被杀）
        write = { v -> prefs.edit().apply { if (v == null) remove(KEY_PENDING_RECHARGE) else putString(KEY_PENDING_RECHARGE, v) }.commit() },
    )

    /** Personal Pro WeChat orders: own slot so Pro and top-up idempotency keys never mix. */
    val pendingPro: PendingRechargeStore = PendingRechargeStore(
        read = { prefs.getString(KEY_PENDING_PRO, null) },
        write = { v -> prefs.edit().apply { if (v == null) remove(KEY_PENDING_PRO) else putString(KEY_PENDING_PRO, v) }.commit() },
    )

    /** Captures without a recorded account that [accountScope] asked to see (dev-board#3091). Ids only. */
    fun viewedOldCaptures(accountScope: String?): Set<String> =
        accountScope?.let { prefs.getString(KEY_VIEWED_OLD_CAPTURES + it, null) }?.split('\n')?.filterTo(mutableSetOf()) { it.isNotEmpty() } ?: emptySet()

    fun addViewedOldCaptures(accountScope: String, ids: Set<String>) {
        prefs.edit().putString(KEY_VIEWED_OLD_CAPTURES + accountScope, (viewedOldCaptures(accountScope) + ids).joinToString("\n")).apply()
    }

    var appLocale: String
        get() = prefs.getString(KEY_APP_LOCALE, null) ?: "system"
        set(value) {
            val editor = prefs.edit()
            if (value == "system" || value.isBlank()) editor.remove(KEY_APP_LOCALE) else editor.putString(KEY_APP_LOCALE, value)
            editor.apply()
        }

    fun playIdempotencyStore(): PlayIdempotencyStore = object : PlayIdempotencyStore {
        override fun take(scope: String?, productId: String): String {
            val key = "playRecharge.idem.${scope.orEmpty()}.$productId"
            prefs.getString(key, null)?.takeIf { it.isNotBlank() }?.let { return it }
            val created = java.util.UUID.randomUUID().toString()
            prefs.edit().putString(key, created).apply()
            return created
        }
        override fun clear(scope: String?, productId: String) {
            prefs.edit().remove("playRecharge.idem.${scope.orEmpty()}.$productId").apply()
        }
    }

    private companion object {
        const val KEY_SAVE_TO_ALBUM = "saveToAlbum"
        const val KEY_ACCOUNT_REGION = "accountRegion"
        const val KEY_SELECTED_PROJECT = "selectedProject"
        const val KEY_REMOVED_PROJECT = "removedProjectName"
        const val KEY_LIBRARY_COLUMNS = "libraryColumns"
        const val KEY_LIBRARY_VIEW_MODE = "libraryViewMode"
        const val KEY_LIBRARY_VIEWING_PROJECT = "libraryViewingProject"
        const val KEY_VIEWED_OLD_CAPTURES = "viewedOldCaptures."
        const val KEY_APP_LOCALE = "appLocale"
        const val KEY_RECENT_PROJECTS = "recentProjectIds"
        const val KEY_PENDING_RECHARGE = "wxpayPendingRecharge"
        const val KEY_PENDING_PRO = "wxpayPendingPro"
    }
}
