// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.contract.ContractProducts
import com.aiworkdeck.contract.ContractStrings
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.AccountRegion
import com.aiworkdeck.mobile.services.showsExternalRecharge
import com.aiworkdeck.mobile.services.showsPlayRecharge
import com.aiworkdeck.mobile.services.showsSubscriptionRow
import com.aiworkdeck.mobile.services.showsWxpayPro
import com.aiworkdeck.mobile.services.subscriptionNoticeKey
import com.aiworkdeck.mobile.services.subscriptionNoticeLinksAccount
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** What the app shows, against pricing.json of the brand it is built for. CI runs this for the default brand, acme and onesite. */
class BrandPricesTest {
    private val prices: JsonElement? = File(System.getenv("AWD_BRAND_DIR") ?: "../../.brand-kit/brand/aiworkdeck", "pricing.json")
        .takeIf { it.exists() }?.let { Json.parseToJsonElement(it.readText()) }
    private fun has(path: String): Boolean =
        path.split('.').fold(prices) { v, key -> v?.jsonObject?.get(key) } != null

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

    @Test fun googlePlayEdition() {
        val topUp = has("intl.topUp.products.googleplay")
        for (region in AccountRegion.offered) assertEquals(topUp, region.showsBilling("intl"))
        assertEquals(topUp, showsPlayRecharge("intl", AccountRegion.intl, playEnabled = true))
        assertEquals(topUp, ContractProducts.googleplay.isNotEmpty())
        assertEquals(if (has("cn.pro")) "personal.subscription.mainland" else "personal.subscription", subscriptionNoticeKey("intl"))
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
                assertEquals(ContractStrings.table.getValue(shown)["en"], tr(key))
            }
        }
    }
}
