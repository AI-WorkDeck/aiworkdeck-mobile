// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.model

/**
 * 138****0000, same rule as the mini program's maskPhone (miniprogram/utils/api.ts): exactly 11 ASCII digits
 * are masked, anything else is returned unchanged (no half-masking).
 */
fun maskedPhone(value: String): String =
    if (value.length == 11 && value.all { it in '0'..'9' }) value.take(3) + "****" + value.takeLast(4) else value
