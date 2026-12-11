package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.model.PersonalName
import kotlinx.serialization.json.*
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** dev-board#2256: the shared fixture contract/fixtures/personal-name.json (same cases as the mini program and desktop). */
class PersonalNameTest {
    private val fixture = Json.parseToJsonElement(File("../../contract/fixtures/personal-name.json").readText()).jsonObject

    @Test fun fixtureCases() {
        for (k in fixture["cases"]!!.jsonArray.map { it.jsonObject }) {
            val input = k["input"]!!.let { if (it is JsonNull) null else it.jsonPrimitive.content }
            assertEquals(k["why"]!!.jsonPrimitive.content, k["expected"]!!.jsonPrimitive.content, PersonalName.of(input))
        }
    }

    @Test fun everyPlaceholderIsNotAName() {
        val placeholders = fixture["placeholders"]!!.jsonArray.map { it.jsonPrimitive.content }
        assertEquals(20, placeholders.size)
        for (p in placeholders) assertEquals(p, "", PersonalName.of(p))
    }
}
