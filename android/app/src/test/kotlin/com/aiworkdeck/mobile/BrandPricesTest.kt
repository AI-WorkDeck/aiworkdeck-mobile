// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.contract.ContractProducts
import com.aiworkdeck.contract.ContractStrings
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.AccountRegion
import com.aiworkdeck.mobile.services.PostpaidEntry
import com.aiworkdeck.mobile.services.cloudNoticeKey
import com.aiworkdeck.mobile.services.rechargeNoticeKeys
import com.aiworkdeck.mobile.services.recoversPlayPurchases
import com.aiworkdeck.mobile.services.showsExternalRecharge
import com.aiworkdeck.mobile.services.showsPlayRecharge
import com.aiworkdeck.mobile.services.showsSubscriptionRow
import com.aiworkdeck.mobile.services.showsWxpayPro
import com.aiworkdeck.mobile.services.subscriptionNoticeLinksAccount
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** What the app shows, against pricing.json of the brand it is built for. CI runs this for the default brand, acme and onesite. */
class BrandPricesTest {
    private val prices: JsonElement? = File(System.getenv("AWD_BRAND_DIR") ?: "../../.brand-kit/brand/aiworkdeck", "pricing.json")
        .takeIf { it.exists() }?.let { Json.parseToJsonElement(it.readText()) }
    private fun at(path: String): JsonElement? = path.split('.').fold(prices) { v, key -> v?.jsonObject?.get(key) }
    private fun has(path: String): Boolean = at(path) != null
    /** Our own plan goes by the title of its card, any other by the name in the price file. */
    private val planName: String = if ((System.getenv("AWD_BRAND_DIR") ?: "aiworkdeck").trimEnd('/').endsWith("aiworkdeck")) "Personal Pro"
        else at("cn.pro.name.en")?.jsonPrimitive?.content.orEmpty()

    @After fun reset() { L10n.follow(AccountRegion.offered.first()); L10n.locale = "zh-Hans" }

    @Test fun mainlandEdition() {
        val plan = has("cn.pro"); val topUp = has("cn.topUp.amounts")
        val cn = AccountRegion.cn
        assertEquals(plan || topUp, cn.showsBilling("cn"))
        assertEquals(topUp, cn.showsPostpaid("cn"))
        assertEquals(plan, showsWxpayPro("cn", cn, enabled = true))
        assertEquals(plan, showsSubscriptionRow("cn", active = false))
        assertEquals(plan, subscriptionNoticeLinksAccount("cn"))
        assertEquals(topUp, showsExternalRecharge("cn", cn, "external", wxpayAppId = "wx1"))
        // Without WeChat Pay in the app the entry only points at the mini program, so that one has to sell.
        assertEquals(topUp && has("cn.topUp.products.wxvp"), showsExternalRecharge("cn", cn, "external", wxpayAppId = ""))
        assertEquals(topUp, ContractProducts.wxpayApp.isNotEmpty())
    }

    /** Review 12: the sheet always says something, and names the mini program only when that one sells. */
    @Test fun unavailableTopUpIsExplained() {
        assertEquals("recharge.external.title" to "recharge.external.body", rechargeNoticeKeys(miniprogram = true))
        assertEquals("recharge.title" to "recharge.external.unavailable", rechargeNoticeKeys(miniprogram = false))
        for (texts in listOf(true, false).flatMap { rechargeNoticeKeys(it).toList() }.map { ContractStrings.table.getValue(it) }) {
            for (locale in com.aiworkdeck.contract.ContractBrand.supportedLocales) assertEquals(true, texts[locale.code]?.isNotBlank())
        }
        assertEquals(rechargeNoticeKeys(has("cn.topUp.products.wxvp")), rechargeNoticeKeys())
    }

    @Test fun googlePlayEdition() {
        val topUp = has("intl.topUp.products.googleplay")
        for (region in AccountRegion.offered) assertEquals(topUp, region.showsBilling("intl"))
        assertEquals(topUp, showsPlayRecharge("intl", AccountRegion.intl, playEnabled = true))
        assertEquals(topUp, ContractProducts.googleplay.isNotEmpty())
        assertEquals("paid purchases are collected whatever is sold", true, recoversPlayPurchases("intl", AccountRegion.intl))
        if (AccountRegion.cn in AccountRegion.offered) assertEquals(if (has("cn.pro")) "personal.subscription.mainland" else "personal.subscription",
            cloudNoticeKey("personal.subscription", null, null, PostpaidEntry.unknown, "intl", AccountRegion.cn))
    }

    @Test fun textsFollowTheAccountSite() {
        for (region in AccountRegion.offered) {
            L10n.follow(region)
            L10n.locale = "en"
            for ((key, path, suffix) in listOf(
                Triple("personal.subscription", "pro", ".noPlan"), Triple("backup.subscriptionRequired", "pro", ".noPlan"),
                Triple("assistants.chat.noBalance", "topUp", ".noTopUp"),
            )) {
                val shown = if (has("${region.raw}.$path")) key else key + suffix
                assertEquals(ContractStrings.table.getValue(shown).getValue("en").replace("[[plan.full]]", planName), tr(key))
            }
        }
    }
}
