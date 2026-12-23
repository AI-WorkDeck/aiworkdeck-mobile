// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.services.firm

import com.aiworkdeck.contract.ContractBrand
import com.aiworkdeck.mobile.BuildConfig
import okhttp3.Request

/**
 * Debug builds, screenshot mode only (`--ez awdScreenshot true --ez awdFirmFixture true`): the firm portal answered
 * in-process with a fictional firm and synthetic matters, the same data as the iOS `FirmUITestFixture`, so the Reviews
 * tab, a matter and its layers can be shot without a portal server. Nothing leaves the device; writes answer
 * `{"ok":true}` and change nothing. Release builds never build this portal ([portal] returns null).
 */
object FirmFixture {
    private const val BASE = "https://firm-fixture.invalid"
    private const val USER_ID = 1L
    val portalID: String = ContractBrand.firmPortals.firstOrNull().orEmpty()

    fun portal(debug: Boolean = BuildConfig.DEBUG): FirmPortal? {
        if (!debug) return null
        val settings = MemoryFirmSettings()
        // The account's linked portal, saved under the scope the portal computes for this session.
        settings.setLinks("firm.links." + FirmIdentity.accountScope(USER_ID, BASE), listOf(portalID))
        return FirmPortal(MemoryFirmTrialStore(), settings, identity = { BASE to "fixture-session" }, verifiedUserId = { USER_ID },
            transport = Transport)
    }

    private object Transport : FirmTransport {
        override suspend fun send(request: Request): Pair<String, Int> {
            val path = request.url.encodedPath
            return when {
                path.endsWith("/api/portal/me") -> ME to 200
                path.endsWith("/api/portal/matters") -> MATTERS to 200
                path.endsWith("/api/portal/matter") && request.method == "GET" ->
                    (if (request.url.queryParameter("id") == "mtr-review") REVIEW else plain(request.url.queryParameter("id").orEmpty())) to 200
                request.method == "POST" -> """{"ok":true,"n":3}""" to 200
                else -> """{"error":"not_found"}""" to 404
            }
        }
    }

    private const val ME = """{"kind":"lawyer","name":"Morgan Lee","status":"approved","scope":"demo",
     "firm":{"en":"Harbor & Pine LLP"},"lawyerName":{"en":"Morgan Lee"},
     "lawyerTitle":{"en":"Partner"},"lawyerOffice":{"en":"Seattle"}}"""
    private const val MATTERS = """{"serverTime":"2026-11-26T09:00:00Z","matters":[
     {"id":"mtr-review","status":"review","updatedAt":"2026-11-26T08:10:00Z","template":{"en":"SAFE"},
      "client":"Ada Park","company":"Northwind Robotics","versions":2,"lawyerName":"Morgan Lee","forLawyerCount":2,"attention":"review_requested"},
     {"id":"mtr-call","status":"drafting","updatedAt":"2026-11-26T07:40:00Z","template":{"en":"Mutual NDA"},
      "client":"Leo Grant","company":"Bluefin Studio","versions":1,"lawyerName":"Morgan Lee","attention":"call_requested",
      "consult":{"status":"requested","times":"Thu 10:00-12:00","note":"About the term"}},
     {"id":"mtr-wait","status":"awaiting_client","updatedAt":"2026-11-25T16:20:00Z","template":{"en":"Consulting agreement"},
      "client":"Mia Chen","versions":3,"lawyerName":"Morgan Lee"},
     {"id":"mtr-done","status":"signed","updatedAt":"2026-11-24T11:05:00Z","template":{"en":"Offer letter"},
      "client":"Sam Ortiz","company":"Cedar Labs","versions":2,"lawyerName":"Morgan Lee"}]}"""
    private val REVIEW = """{"id":"mtr-review","status":"review","updatedAt":"2026-11-26T08:10:00Z","template":{"en":"SAFE"},
     "client":"Ada Park","company":"Northwind Robotics","lawyerName":"Morgan Lee",
     "transcript":[{"role":"user","content":"Is a ${'$'}10M post-money cap reasonable for a seed robotics company?","name":"Ada Park","at":"2026-11-26T08:00:00Z","version":2}],
     "versions":[
      {"n":1,"markdown":"# SAFE\n\n## 1. Valuation cap\n\nThe valuation cap is ${'$'}8M, with no discount.","by":"client"},
      {"n":2,"markdown":"# SAFE\n\n## 1. Valuation cap\n\nThe valuation cap is ${'$'}10M post-money, with no discount.\n\n## 2. Pro rata\n\nThe investor may join the next priced round pro rata.","by":"client",
       "notes":{"changes":["Raised the valuation cap to ${'$'}10M"],"flags":[{"id":"f1","level":"high","section":"1","title":"Cap above recent seed comparables","risk":"Dilution for later rounds"}]}}],
     "flagState":{"2":{"f1":"lawyer"}},
     "forLawyer":[{"text":"Is a ${'$'}10M post-money cap reasonable for a seed robotics company?","section":"1","version":2},
                  {"text":"Should the pro rata right be in a side letter?","section":"2","version":2}]}"""
    private fun plain(id: String) = """{"id":"$id","status":"awaiting_client","updatedAt":"2026-11-25T16:20:00Z","client":"Mia Chen","transcript":[],""" +
        """"versions":[{"n":1,"markdown":"# Consulting agreement\n\n## 1. Services\n\nThe consultant advises on product strategy.","by":"lawyer"}]}"""
}
