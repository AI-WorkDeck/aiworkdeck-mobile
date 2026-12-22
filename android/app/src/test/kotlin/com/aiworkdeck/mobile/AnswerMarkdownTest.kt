// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.features.assistants.MdBlock
import com.aiworkdeck.mobile.features.assistants.answerBlocks
import com.aiworkdeck.mobile.features.assistants.plainText
import com.aiworkdeck.mobile.features.personal.MdRun
import kotlinx.serialization.json.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** contract/fixtures/markdown.json, every case: the blocks an answer becomes, and what is copied. iOS runs the same file. */
class AnswerMarkdownTest {
    @Test fun everyCase() {
        val cases = Json.parseToJsonElement(File("../../contract/fixtures/markdown.json").readText()).jsonObject["cases"]!!.jsonArray.map { it.jsonObject }
        for (c in cases) {
            val name = c["name"]!!.jsonPrimitive.content
            val blocks = answerBlocks(c["text"]!!.jsonPrimitive.content)
            assertEquals(name, c["expect"], JsonArray(blocks.map(::json)))
            assertEquals(name, c["plain"]!!.jsonPrimitive.content, plainText(blocks))
        }
    }

    /** What no assistant writes on purpose: it must not crash or hang, and falls back to plain text. */
    @Test fun everyStressCase() {
        val cases = Json.parseToJsonElement(File("../../contract/fixtures/markdown.json").readText()).jsonObject["stress"]!!.jsonArray.map { it.jsonObject }
        for (c in cases) {
            val name = c["name"]!!.jsonPrimitive.content
            val text = c["parts"]!!.jsonArray.joinToString("") { it.jsonArray[0].jsonPrimitive.content.repeat(it.jsonArray[1].jsonPrimitive.int) }
            val started = System.nanoTime()
            val blocks = answerBlocks(text)
            val took = (System.nanoTime() - started) / 1_000_000
            assertEquals(name, c["shape"]!!.jsonPrimitive.content, shape(blocks))
            assertEquals(name, c["plainLength"]!!.jsonPrimitive.int, plainText(blocks).length)
            assertTrue("$name took $took ms", took < 1_000)
        }
    }
    /** `item*400,text`, `quote[text]` */
    private fun shape(blocks: List<MdBlock>): String {
        val names = blocks.map { if (it is MdBlock.Quote) "quote[${shape(it.blocks)}]" else json(it)["type"]!!.jsonPrimitive.content }
        val out = mutableListOf<Pair<String, Int>>()
        for (n in names) if (out.lastOrNull()?.first == n) out[out.lastIndex] = n to out.last().second + 1 else out += n to 1
        return out.joinToString(",") { (n, count) -> if (count == 1) n else "$n*$count" }
    }

    private fun json(b: MdBlock): JsonObject = buildJsonObject {
        when (b) {
            is MdBlock.Paragraph -> { put("type", "text"); put("runs", runs(b.runs)) }
            is MdBlock.Heading -> { put("type", "heading"); put("runs", runs(b.runs)) }
            is MdBlock.Item -> { put("type", "item"); put("depth", b.depth); put("marker", b.marker); put("runs", runs(b.runs)) }
            is MdBlock.Quote -> { put("type", "quote"); put("blocks", JsonArray(b.blocks.map(::json))) }
            is MdBlock.Code -> { put("type", "code"); put("text", b.text) }
            is MdBlock.Table -> { put("type", "table"); put("rows", JsonArray(b.rows.map { row -> JsonArray(row.map { buildJsonObject { put("label", runs(it.label)); put("value", runs(it.value)) } }) })) }
            MdBlock.Rule -> put("type", "rule")
        }
    }
    private fun runs(r: List<MdRun>) = JsonArray(r.map { buildJsonObject {
        put("text", it.text)
        if (it.bold) put("bold", true)
        if (it.italic) put("italic", true)
        if (it.code) put("code", true)
        it.link?.let { url -> put("link", url) }
    } })
}
