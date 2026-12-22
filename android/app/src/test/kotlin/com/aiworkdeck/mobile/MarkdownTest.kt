// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.features.personal.MdRun
import com.aiworkdeck.mobile.features.personal.inlineMarkdown
import org.junit.Assert.assertEquals
import org.junit.Test

/** The Assistant answer's inline Markdown (spec 3): bold, italic, code, links; line breaks kept; the rest literal. */
class MarkdownTest {
    @Test fun inlineStyles() {
        assertEquals(listOf(MdRun("a "), MdRun("b", bold = true), MdRun(" "), MdRun("c", italic = true), MdRun(" "), MdRun("d", code = true),
            MdRun(" "), MdRun("e", link = "https://x.example/p")), inlineMarkdown("a **b** *c* `d` [e](https://x.example/p)"))
        assertEquals(listOf(MdRun("x "), MdRun("y", bold = true), MdRun(" "), MdRun("z", italic = true)), inlineMarkdown("x __y__ _z_"))
        assertEquals(listOf(MdRun("bold ", bold = true), MdRun("both", bold = true, italic = true)), inlineMarkdown("**bold _both_**"))
    }

    @Test fun linesHeadingsAndLists() {
        assertEquals(listOf(MdRun("Title", bold = true), MdRun("\n• one\n• two\n\n1. three")), inlineMarkdown("## Title\n- one\n* two\n\n1. three"))
    }

    @Test fun unclosedAndUnsafeStayLiteral() {
        assertEquals(listOf(MdRun("2 * 3 = 6, snake_case_name, **open")), inlineMarkdown("2 * 3 = 6, snake_case_name, **open"))
        // Only web addresses open; of anything else the label is left.
        assertEquals(listOf(MdRun("x")), inlineMarkdown("[x](javascript:alert(1))"))
        assertEquals(listOf(MdRun("中文 "), MdRun("加粗", bold = true), MdRun("。")), inlineMarkdown("中文 **加粗**。"))
    }
}
