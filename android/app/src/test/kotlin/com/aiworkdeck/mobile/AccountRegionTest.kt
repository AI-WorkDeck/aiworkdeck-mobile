package com.aiworkdeck.mobile

import com.aiworkdeck.contract.ContractStrings
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.auth.accountFlowUrl
import com.aiworkdeck.mobile.features.auth.Method
import com.aiworkdeck.mobile.features.auth.defaultMethod
import com.aiworkdeck.mobile.features.auth.loginMethods
import com.aiworkdeck.mobile.services.AccountRegion
import com.aiworkdeck.mobile.services.Backend
import com.aiworkdeck.mobile.services.MemorySessionStore
import com.aiworkdeck.mobile.services.RegionPrefs
import com.aiworkdeck.mobile.services.switchAccountRegion
import com.aiworkdeck.mobile.services.showsExternalRecharge
import com.aiworkdeck.mobile.services.showsSubscriptionRow
import com.aiworkdeck.mobile.services.cloudNoticeKey
import com.aiworkdeck.mobile.services.PostpaidEntry
import com.aiworkdeck.mobile.services.postpaidEntry
import com.aiworkdeck.mobile.services.subscriptionNoticeLinksAccount
import com.aiworkdeck.mobile.services.recoversPlayPurchases
import com.aiworkdeck.mobile.services.showsCaseLibrary
import com.aiworkdeck.mobile.services.showsPlayRecharge
import com.aiworkdeck.mobile.services.mobilePrivacyUrl
import com.aiworkdeck.mobile.services.mobileTermsUrl
import com.aiworkdeck.mobile.model.RelayProject
import org.junit.Assert.assertNull
import kotlinx.coroutines.test.runTest
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** dev-board#837：账号区域的解析、主机映射、可用登录方式，以及 Backend 跟着区域换主机。 */
class AccountRegionTest {
    // A phone language the app doesn't support: "Follow system" falls back to the account region's language.
    private val savedTag = L10n.systemTag
    @org.junit.Before fun unsupportedPhoneLanguage() { L10n.systemTag = { "sw-KE" } }
    @After fun resetLocale() { L10n.locale = "zh-Hans"; L10n.systemTag = savedTag; L10n.applyPreference(null, AccountRegion.cn) }

    @Test fun followSystemFollowsThePhoneAndOnlyFallsBackToTheRegion() {
        L10n.systemTag = { "zh-Hant-TW" }
        L10n.applyPreference(null, AccountRegion.intl)
        assertEquals("a zh-TW phone on the Play build opens in zh-Hant", "zh-Hant", L10n.locale)
        L10n.systemTag = { "de-DE" }
        L10n.follow(AccountRegion.cn)
        assertEquals("de", L10n.locale)
        L10n.systemTag = { "sw-KE" }
        L10n.follow(AccountRegion.intl)
        assertEquals("unsupported phone language: the region's language", "en", L10n.locale)
        L10n.systemTag = { "ja-JP" }
        L10n.applyPreference("fr", AccountRegion.cn)
        assertEquals("an explicit choice still wins", "fr", L10n.locale)
    }

    @Test fun languageFollowsRegion() {
        L10n.follow(AccountRegion.intl)
        assertEquals("en", L10n.locale)
        assertEquals("Global", tr("login.region.intl"))
        assertEquals("Sign in", tr("login.title"))
        L10n.follow(AccountRegion.cn)
        assertEquals("zh-Hans", L10n.locale)
        assertEquals("大陆版", tr("login.region.cn"))
    }

    private class FakePrefs(
        override var accountRegion: AccountRegion,
        override var selectedProject: RelayProject?,
    ) : RegionPrefs

    @Test fun switchingRegionClearsSelectedProjectAndFollowsLanguage() {
        val prefs = FakePrefs(AccountRegion.cn, RelayProject("d1", "Mac", "k1", "项目"))
        assertEquals(AccountRegion.intl, switchAccountRegion(prefs))
        assertEquals(AccountRegion.intl, prefs.accountRegion)
        assertNull(prefs.selectedProject)
        assertEquals("en", L10n.locale)

        prefs.selectedProject = RelayProject("d2", "PC", "k2", "Project")
        assertEquals(AccountRegion.cn, switchAccountRegion(prefs))
        assertNull(prefs.selectedProject)
        assertEquals("zh-Hans", L10n.locale)
    }

    @Test fun toggleFlipsToOtherRegion() {
        assertEquals(AccountRegion.intl, AccountRegion.cn.other)
        assertEquals(AccountRegion.cn, AccountRegion.intl.other)
    }

    @Test fun appLanguageHeaderSentPerRequest() = runTest {
        val server = MockWebServer().apply { start() }
        try {
            var region = AccountRegion.intl
            val backend = Backend(
                baseUrlProvider = { server.url("/").toString().trimEnd('/') },
                session = MemorySessionStore(),
                languageProvider = { region.appLanguage },
            )
            server.enqueue(MockResponse().setBody("""{"code":0}"""))
            server.enqueue(MockResponse().setBody("""{"code":0}"""))
            backend.sendMailLoginCode("x@example.com")
            region = AccountRegion.cn
            backend.sendMailLoginCode("x@example.com")
            assertEquals("en-US", server.takeRequest().getHeader("X-App-Language"))
            assertEquals("zh-CN", server.takeRequest().getHeader("X-App-Language"))
        } finally {
            server.shutdown()
        }
    }

    @Test fun httpErrorUsesDictionaryInCurrentLanguage() = runTest {
        val server = MockWebServer().apply { start() }
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore())
            server.enqueue(MockResponse().setResponseCode(502))
            L10n.follow(AccountRegion.intl)
            val e = runCatching { backend.sendMailLoginCode("x@example.com") }.exceptionOrNull()
            assertEquals("Server error (502). Try again shortly.", e?.message)
        } finally {
            server.shutdown()
        }
    }

    @Test fun hostMapping() {
        assertEquals("https://addin.aiworkdeck.com", AccountRegion.cn.baseUrl)
        assertEquals("https://addin.workdeck.ai", AccountRegion.intl.baseUrl)
    }

    @Test fun missingKeyFallsBackToFlavorDefault() {
        // 老用户/全新安装没有 accountRegion 键：走 flavor 缺省值，零迁移
        assertEquals(AccountRegion.cn, AccountRegion.resolve(null, AccountRegion.cn))
        assertEquals(AccountRegion.intl, AccountRegion.resolve(null, AccountRegion.intl))
    }

    @Test fun storedValueWinsOverDefault() {
        assertEquals(AccountRegion.intl, AccountRegion.resolve("intl", AccountRegion.cn))
        assertEquals(AccountRegion.cn, AccountRegion.resolve("cn", AccountRegion.intl))
    }

    @Test fun unknownStoredValueFallsBackToDefault() {
        assertEquals(AccountRegion.intl, AccountRegion.resolve("eu", AccountRegion.intl))
        assertEquals(AccountRegion.cn, AccountRegion.resolve("", AccountRegion.cn))
    }

    @Test fun flavorDefaultParsing() {
        assertEquals(AccountRegion.cn, AccountRegion.ofDefault("cn"))
        assertEquals(AccountRegion.intl, AccountRegion.ofDefault("intl"))
        assertEquals(AccountRegion.cn, AccountRegion.ofDefault("garbage"))
    }

    @Test fun currentFlavorDefaultMatchesSpec() {
        // intl flavor → intl，cn flavor → cn
        val expected = if (BuildConfig.FLAVOR == "intl") AccountRegion.intl else AccountRegion.cn
        assertEquals(expected, AccountRegion.ofDefault(BuildConfig.DEFAULT_REGION))
    }

    @Test fun websiteFlowPreservesLegacyEmailIntentWithoutIdentityInUrl() {
        for (flow in listOf("register", "reset")) {
            assertEquals("https://aiworkdeck.com/zh/account?flow=$flow&legacyEmail=1&site=cn", accountFlowUrl(AccountRegion.cn, Method.Email, flow, "cn"))
            assertEquals("https://aiworkdeck.com/zh/account?flow=$flow&site=cn", accountFlowUrl(AccountRegion.cn, Method.Phone, flow, "cn"))
            assertEquals("https://workdeck.ai/en/account?flow=$flow&site=intl", accountFlowUrl(AccountRegion.intl, Method.Email, flow, "cn"))
        }
        assertEquals("https://aiworkdeck.com/zh/account?flow=register&legacyEmail=1&site=cn",
            accountFlowUrl(AccountRegion.cn, Method.Email, "reset&email=private@example.invalid", "cn"))
    }

    @Test fun loginMethodsPerRegion() {
        assertEquals(listOf(Method.Phone, Method.Email), loginMethods(AccountRegion.cn))
        assertEquals(listOf(Method.Email), loginMethods(AccountRegion.intl))
        assertEquals(Method.Phone, defaultMethod(AccountRegion.cn))
        assertEquals(Method.Email, defaultMethod(AccountRegion.intl))
    }

    @Test fun billingAvailableInBothRegions() {
        for (flavor in listOf("cn", "intl")) for (region in AccountRegion.entries) {
            assertTrue(region.showsBilling(flavor))
            assertTrue(region.showsPostpaid(flavor))
        }
    }

    @Test fun rechargeRoutingRespectsFlavorAndRegion() {
        assertFalse(showsExternalRecharge("intl", AccountRegion.cn, "external"))
        assertFalse(showsExternalRecharge("intl", AccountRegion.intl, "external"))
        assertTrue(showsExternalRecharge("cn", AccountRegion.cn, "external"))
        assertFalse(showsExternalRecharge("cn", AccountRegion.intl, "external"))
        assertFalse(showsExternalRecharge("cn", AccountRegion.cn, "false"))

        assertTrue(showsPlayRecharge("intl", AccountRegion.intl, true))
        assertFalse(showsPlayRecharge("intl", AccountRegion.cn, true))
        assertFalse(showsPlayRecharge("cn", AccountRegion.intl, true))
        assertFalse(showsPlayRecharge("cn", AccountRegion.cn, true))
        assertFalse(showsPlayRecharge("intl", AccountRegion.intl, false))
        // Paid purchases are collected without looking at the switch.
        assertTrue(recoversPlayPurchases("intl", AccountRegion.intl))
        assertFalse(recoversPlayPurchases("intl", AccountRegion.cn))
        assertFalse(recoversPlayPurchases("cn", AccountRegion.intl))
    }

    @Test fun privacyPolicyMatchesDistributionPublisher() {
        assertEquals("https://workdeck.ai/mobile-account/en/privacy?site=intl", mobilePrivacyUrl("intl"))
        assertEquals("https://www.aiworkdeck.com/zh/legal/mobile-privacy?site=cn", mobilePrivacyUrl("cn"))
        assertEquals("https://workdeck.ai/mobile-account/en/terms?site=intl", mobileTermsUrl("intl"))
        assertEquals("https://www.aiworkdeck.com/zh/legal/terms?site=cn", mobileTermsUrl("cn"))
    }

    /** An update installs over the store build only while the application ids stay the same. */
    @Test fun applicationIdNeverChanges() {
        val id = if (BuildConfig.FLAVOR == "intl") "com.aiworkdeck.mobile" else "com.aiworkdeck.mobile.cn"
        assertEquals(id, BuildConfig.APPLICATION_ID.removeSuffix(".dev"))
        assertEquals(listOf(AccountRegion.cn, AccountRegion.intl), AccountRegion.offered)
    }

    /** Without a case library in the brand there is no address to open, so there is no entry. */
    @Test fun caseLibraryNeedsAnAddress() {
        assertTrue(showsCaseLibrary("cn", AccountRegion.cn, "https://library.example/client/"))
        assertFalse(showsCaseLibrary("cn", AccountRegion.cn, ""))
        assertFalse(showsCaseLibrary("intl", AccountRegion.cn, "https://library.example/client/"))
    }

    @Test fun labelKeysExistInContract() {
        for (r in AccountRegion.entries) assertTrue(r.labelKey, ContractStrings.table.containsKey(r.labelKey))
    }

    @Test fun backendReadsHostPerRequest() = runTest {
        val a = MockWebServer().apply { start() }
        val b = MockWebServer().apply { start() }
        try {
            var host = a.url("/").toString().trimEnd('/')
            val backend = Backend({ host }, MemorySessionStore())
            a.enqueue(MockResponse().setBody("""{"code":0}"""))
            b.enqueue(MockResponse().setBody("""{"code":0}"""))

            backend.sendMailLoginCode("x@example.com")
            host = b.url("/").toString().trimEnd('/')
            backend.sendMailLoginCode("x@example.com")

            assertEquals(1, a.requestCount)
            assertEquals(1, b.requestCount)
            assertEquals("/api/auth/mail-login/send-code", b.takeRequest().path)
        } finally {
            a.shutdown(); b.shutdown()
        }
    }
    @Test fun `Play account flows stay on a page without payment promotion in either region`() {
        for (flow in listOf("register", "reset")) {
            assertEquals("https://workdeck.ai/mobile-account/en?flow=$flow&site=intl", accountFlowUrl(AccountRegion.intl, Method.Email, flow, "intl"))
            assertEquals("https://www.aiworkdeck.com/mobile-account/zh?flow=$flow&legacyEmail=1&site=cn", accountFlowUrl(AccountRegion.cn, Method.Email, flow, "intl"))
        }
    }

    @Test fun payAsYouGoIsNamedOnlyWhereThisAppCanTurnItOn() {
        fun billing(raw: String) = kotlinx.serialization.json.Json.parseToJsonElement(raw)
        val offer = """{"accepted":false,"acceptEnabled":true,"egressPrice":{"cashCentsPerGiB":60}}"""
        fun key(base: String, raw: String?, flavor: String, region: AccountRegion, frozen: Boolean = false, entry: PostpaidEntry = PostpaidEntry.available) = cloudNoticeKey(base,
            com.aiworkdeck.mobile.services.CloudAccess(false, false, false, "policy_required", frozen = frozen), raw?.let(::billing), entry, flavor, region, "external")
        for (base in listOf("backup.subscriptionRequired", "personal.subscription")) {
            assertEquals("$base.postpaid", key(base, offer, "cn", AccountRegion.cn))
            for (raw in listOf(null, "null", "\"x\"", "{}", offer.replace("true", "false"), offer.replace("true", "\"true\""), offer.replace("egressPrice", "other"))) {
                assertEquals("$raw", base, key(base, raw, "cn", AccountRegion.cn))
                assertEquals("$raw", "$base.intl", key(base, raw, "intl", AccountRegion.intl))
            }
            assertEquals("no way to accept in the Play build", "$base.intl", key(base, offer, "intl", AccountRegion.intl))
            assertEquals("postpaid.restricted", key(base, offer.replace("\"accepted\":false", "\"accepted\":true"), "cn", AccountRegion.cn))
            assertEquals("postpaid.restricted", key(base, null, "intl", AccountRegion.intl, frozen = true))
        }
        assertEquals("personal.subscription.mainland", key("personal.subscription", offer, "intl", AccountRegion.cn))
        // dev-board#2911: Settings has no entry for a BQT account, so neither pay as you go nor Pro is named, in any build.
        fun balance(line: String?) = com.aiworkdeck.mobile.services.BillingBalance(0, "CNY", billingLine = line)
        val bqt = postpaidEntry(balance("bqt"))
        assertEquals(PostpaidEntry.bqt, bqt)
        for (line in listOf(null, "standard", "circle")) assertEquals("$line", PostpaidEntry.available, postpaidEntry(balance(line)))
        assertEquals(PostpaidEntry.unknown, postpaidEntry(null))
        for (base in listOf("backup.subscriptionRequired", "personal.subscription")) {
            for (flavor in listOf("cn", "intl")) assertEquals(flavor, "$base.intl", key(base, offer, flavor, AccountRegion.cn, entry = bqt))
            assertEquals("account kind not known yet", base, key(base, offer, "cn", AccountRegion.cn, entry = PostpaidEntry.unknown))
            assertEquals("postpaid.restricted", key(base, offer.replace("\"accepted\":false", "\"accepted\":true"), "cn", AccountRegion.cn, entry = bqt))
        }
    }

    @Test fun playBuildExplainsProIsMainlandOnlyInsteadOfADeadEnd() {
        assertEquals("personal.subscription.mainland", cloudNoticeKey("personal.subscription", null, null, PostpaidEntry.available, "intl", AccountRegion.cn, "external"))
        assertEquals("personal.subscription", cloudNoticeKey("personal.subscription", null, null, PostpaidEntry.available, "cn", AccountRegion.cn, "external"))
        assertFalse(subscriptionNoticeLinksAccount("intl"))
        assertTrue(subscriptionNoticeLinksAccount("cn"))
        assertFalse("no read-only 'not subscribed' row in the Play build", showsSubscriptionRow("intl", active = false))
        assertTrue(showsSubscriptionRow("intl", active = true))
        assertTrue(showsSubscriptionRow("cn", active = false))
    }
}
