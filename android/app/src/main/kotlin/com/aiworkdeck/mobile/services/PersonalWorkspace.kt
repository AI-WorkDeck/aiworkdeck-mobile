// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.services

import com.aiworkdeck.mobile.design.tr
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.UUID

@Serializable data class PersonalStatus(val enabled: Boolean, val subscriptionActive: Boolean, val backupEnabled: Boolean, val summaryCount: Int, val reason: String? = null, val consentEnabled: Boolean? = null, val cloudAccess: CloudAccess? = null, val billing: JsonElement? = null, val reconfirmRequired: Boolean = false) { val canUseCloud: Boolean get() = cloudAccess?.canUse ?: subscriptionActive }
@Serializable data class PersonalSettings(val enabled: Boolean, val subscriptionActive: Boolean)
@Serializable data class AssistantReport(val id: Long, val status: String, val aiContentReport: Boolean = false,
    val reporterResponse: String? = null, val responsePublishedAt: String? = null, val resolvedAt: String? = null) {
    val resolved: Boolean get() = status == "RESOLVED"
}
@Serializable data class PersonalSource(val deviceId: String, val projectKey: String, val projectName: String, val sourceUpdatedAt: String? = null)
@Serializable data class PersonalReply(val conversationId: String, val requestId: String, val answer: String, val sources: List<PersonalSource> = emptyList(), val status: String = "completed")
@Serializable data class PersonalHistoryMessage(val role: String, val content: String, val requestId: String? = null, val sources: List<PersonalSource> = emptyList())
@Serializable data class PersonalHistory(val conversationId: String, val messages: List<PersonalHistoryMessage> = emptyList())
@Serializable data class PersonalConversation(val conversationId: String? = null, val pending: PersonalQuestion? = null, val desktopCopy: PersonalDesktopCopy? = null)
@Serializable data class PersonalQuestion(val conversationId: String? = null, val message: String, val requestId: String = UUID.randomUUID().toString())
@Serializable data class PersonalCalendarFile(val fileId: JsonElement, val fileName: String)
@Serializable data class PersonalCalendarEvent(val id: String, val deviceId: String, val projectKey: String, val projectUid: String? = null,
    val projectName: String, val title: String, val dueDate: String, val dueTime: String? = null, val timeZone: String,
    val remindAt: String? = null, val status: String, val updatedAt: String? = null, val files: List<PersonalCalendarFile> = emptyList()) {
    val projectIdentity: String get() = projectUid ?: "$deviceId:$projectKey"
    val reminder: Instant? get() = runCatching { Instant.parse(remindAt) }.getOrNull()
    fun within(days: Int, now: Instant = Instant.now()): Boolean = runCatching {
        val date = LocalDate.parse(dueDate)
        val today = now.atZone(ZoneId.of(timeZone)).toLocalDate()
        status == "OPEN" && !date.isBefore(today) && date.isBefore(today.plusDays(days.toLong()))
    }.getOrDefault(false)
}
// truncated (R1 D8): over 5,000 tasks on a desktop the server syncs 5,000 of them and says so. Kept as raw JSON so a
// wrong type reads as false instead of failing the whole calendar.
@Serializable data class PersonalCalendar(val enabled: Boolean, val subscriptionActive: Boolean, val events: List<PersonalCalendarEvent> = emptyList(), val syncedAt: String? = null, val cloudAccess: CloudAccess? = null, val truncated: JsonElement? = null, val billing: JsonElement? = null) { val canReadCloud: Boolean get() = cloudAccess?.canRead ?: subscriptionActive; val canWriteCloud: Boolean get() = cloudAccess?.canWrite ?: subscriptionActive
    val isTruncated: Boolean get() = (truncated as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull == true }

/** Reminder notification text: the event title, then project and due date, so it reads without opening the app. */
fun reminderText(event: PersonalCalendarEvent): Pair<String, String> {
    val title = event.title.ifBlank { tr("personal.reminders") }
    val due = listOfNotNull(event.dueDate.ifBlank { null }, event.dueTime?.ifBlank { null }).joinToString(" ")
    return title to listOf(event.projectName, due).filter { it.isNotBlank() }.joinToString(" · ")
}

fun reminderEvents(events: List<PersonalCalendarEvent>, now: Instant = Instant.now()): List<PersonalCalendarEvent> =
    events.filter { it.status == "OPEN" && it.reminder?.isAfter(now) == true }.sortedBy { it.reminder }.take(50)

@Serializable data class PersonalCopyResult(val mode: String, val sourcePreserved: Boolean,
    val sourceConversationId: String, val conversationId: String, val targetProjectId: Long,
    val messageCount: Int, val filesCopied: Boolean)

fun personalCopyTarget(project: com.aiworkdeck.mobile.model.RelayProject): Long? {
    if (project.isDefault || project.projectType == "SCRATCH" || project.projectType == "LOOSE_FILES") return null
    return project.locations?.firstOrNull { it.kind == "cloud" && it.archiveOnly != true }?.key?.toLongOrNull()?.takeIf { it > 0 }
}
