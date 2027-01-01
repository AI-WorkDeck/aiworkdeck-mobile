// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// One assistant: the conversation, its instructions, and what waits for a decision.
struct AssistantPageView: View {
    private enum Tab { case chat, tasks, decisions }
    let area: AssistantsModel
    let page: AssistantPageModel
    @State private var tab = Tab.chat

    var body: some View {
        VStack(spacing: 0) {
            Picker(page.name, selection: $tab) {
                Text(tr("assistants.tab.chat")).tag(Tab.chat)
                Text(tr("assistants.tab.tasks")).tag(Tab.tasks)
                decisionsLabel.tag(Tab.decisions)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, T.Sp.s5)
            .padding(.vertical, T.Sp.s2)
            .accessibilityIdentifier("assistants.tabs")
            switch tab {
            case .chat: AssistantChatView(chat: page.chat, matter: page.recentMatter, visible: area.visible)
            case .tasks: tasks
            case .decisions: decisions
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(T.LD.page.ignoresSafeArea())
        .navigationTitle(page.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if tab == .chat, !page.chat.messages.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { page.chat.newConversation() } label: { Label(tr("personal.newChat"), systemImage: "square.and.pencil") }
                        .disabled(page.chat.busy || !page.chat.loaded)
                        .tint(T.LD.fg)
                        .accessibilityIdentifier("assistants.newChat")
                }
            }
        }
        // Read with the page, so the other tabs and the count are ready when they are looked at.
        .task(id: [area.visible, MaintenanceState.shared.line == nil]) {
            while area.visible, !Task.isCancelled {
                await page.refreshInbox()
                await page.refreshTasks()
                if MaintenanceState.shared.line != nil { return }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    @ViewBuilder private var decisionsLabel: some View {
        if let pending = page.pending {
            Text(tr("assistants.tab.decisions") + " " + String(pending))
                .accessibilityLabel(tr("assistants.pendingCount", ["count": String(pending)]))
        } else {
            Text(tr("assistants.tab.decisions"))
        }
    }

    // MARK: Instructions (read only)

    private var tasks: some View {
        let away = page.tasksProblem?.desktopAway == true
        return List {
            top(page.tasksProblem, loaded: page.tasks != nil, empty: page.tasks?.isEmpty == true ? "assistants.tasks.empty" : nil) { await page.refreshTasks() }
            ForEach(AssistantTask.Group.allCases, id: \.self) { group in
                let rows = (page.tasks ?? []).filter { $0.group == group }
                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { AssistantTaskRow(task: $0, dimmed: away).assistantsLine().assistantsRow(padded: false) }
                    } header: {
                        Text(tr(Self.title(group))).font(T.F.small()).foregroundStyle(T.LD.fgMuted).textCase(nil)
                            .padding(.top, T.Sp.s2)
                            .listRowInsets(EdgeInsets(top: T.Sp.s2, leading: T.Sp.s5, bottom: T.Sp.s1, trailing: T.Sp.s5))
                    }
                    .listSectionSeparator(.hidden, edges: .top)
                }
            }
        }
        .flatList()
        .animation(T.A.arrive, value: page.tasks)
        .refreshable { await page.refreshTasks() }
        // Something may just have been set up in the conversation.
        .task { await page.refreshTasks() }
        .accessibilityIdentifier("assistants.tasks")
    }

    private static func title(_ group: AssistantTask.Group) -> String {
        switch group {
        case .running: "firm.inbox.inProgress"
        case .waiting: "assistants.tasks.waiting"
        case .done: "assistants.tasks.done"
        }
    }

    // MARK: Decisions

    private var decisions: some View {
        let away = page.inboxProblem?.desktopAway == true
        return List {
            top(page.inboxProblem, loaded: page.inbox != nil, empty: page.inbox?.isEmpty == true ? "assistants.decisions.empty" : nil) { await page.refreshInbox() }
            ForEach(page.inbox ?? []) { entry in
                NavigationLink(value: AssistantsRoute.entry(assistant: page.key, entry: entry.id)) { AssistantEntryRow(entry: entry, dimmed: away).assistantsLink() }
                    .navigationLinkIndicatorVisibility(.hidden)
                    .accessibilityIdentifier("assistants.entry.\(entry.id)")
                    .assistantsRow(padded: false)
            }
        }
        .flatList()
        .animation(T.A.arrive, value: page.inbox)
        .refreshable { await page.refreshInbox(); await area.refresh() }
        .accessibilityIdentifier("assistants.decisions")
    }

    /// Above the rows, at most one of: why nothing newer is shown, loading, or that there is nothing.
    @ViewBuilder private func top(_ problem: AssistantsProblem?, loaded: Bool, empty: String?, refresh: @escaping () async -> Void) -> some View {
        if let problem {
            AssistantsNotice(problem: problem) { Task { await refresh() } }.assistantsRow()
        } else if !loaded {
            LoadingSlot().assistantsRow()
        } else if let empty {
            Text(tr(empty)).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                .fixedSize(horizontal: false, vertical: true)
                .assistantsRow()
        }
    }
}

private struct AssistantTaskRow: View {
    let task: AssistantTask
    let dimmed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: T.Sp.s1) {
            Text(task.title).font(T.F.lead()).foregroundStyle(dimmed ? T.LD.fgFaint : T.LD.fg)
            let about = [task.projectName, AssistantsText.trigger(of: task)].compactMap { $0 }.filter { !$0.isEmpty }
            if !about.isEmpty {
                let line = about.joined(separator: " · ")
                Text(line).font(T.F.body()).foregroundStyle(quiet).accessibilityLabel(line.replacingOccurrences(of: "\u{2060}", with: ""))
            }
            if let third = AssistantsText.third(task) {
                Text(AssistantsText.text(third)).font(T.F.small()).monospacedDigit()
                    .foregroundStyle(task.problemKey == nil || dimmed ? quiet : T.LD.warning)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("assistants.task.\(task.id)")
    }

    private var quiet: Color { dimmed ? T.LD.fgFaint : T.LD.fgMuted }
}

private struct AssistantEntryRow: View {
    let entry: AssistantEntry
    let dimmed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: T.Sp.s1) {
            Text(entry.title).font(T.F.lead()).foregroundStyle(dimmed ? T.LD.fgFaint : T.LD.fg)
            let detail = [entry.projectName, AssistantsText.costText(entry.cost)].compactMap { $0 }.filter { !$0.isEmpty }
            if !detail.isEmpty {
                Text(detail.joined(separator: " · ")).font(T.F.body()).monospacedDigit().foregroundStyle(dimmed ? T.LD.fgFaint : T.LD.fgMuted)
            }
            if entry.failed {
                Text(tr("assistants.entry.failed")).font(T.F.small()).foregroundStyle(dimmed ? T.LD.fgFaint : T.LD.danger)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - One decision

struct AssistantEntryView: View {
    let page: AssistantPageModel
    let id: Int64
    @State private var confirming = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            if let entry = page.entry(id) {
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    VStack(alignment: .leading, spacing: T.Sp.s1) {
                        Text(entry.heading).font(T.F.title()).foregroundStyle(T.LD.fg).accessibilityAddTraits(.isHeader)
                        if let matter = entry.projectName, !matter.isEmpty { Text(matter).font(T.F.body()).foregroundStyle(T.LD.fgMuted) }
                    }
                    if entry.failed { section("assistants.entry.failed", entry.failureText ?? "", color: T.LD.danger) }
                    section("assistants.entry.did", entry.did)
                    section("assistants.entry.needs", entry.needs)
                    section("assistants.entry.remarks", entry.remarks)
                    section("assistants.entry.draft", entry.outputFile?.name, note: "assistants.entry.draftOnDesktop")
                    section("assistants.entry.cost", AssistantsText.costText(entry.cost))
                    section("assistants.entry.finished", AssistantsText.moment(entry.finishedAt))
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, T.Sp.s5)
                .padding(.vertical, T.Sp.s4)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(T.LD.page.ignoresSafeArea())
        .navigationTitle(page.entry(id).map { $0.decision == "PENDING" } ?? true ? tr("assistants.tab.decisions") : page.name)
        .navigationBarTitleDisplayMode(.inline)
        .pinnedActions(on: T.LD.page) { if let entry = page.entry(id) { actions(entry) } }
        .sensoryFeedback(.success, trigger: page.entry(id)?.decision) { _, now in now == "ACCEPTED" }
        .alert(tr(hasDraft ? "assistants.entry.acceptDraft" : "assistants.entry.markDone"), isPresented: $confirming) {
            Button(tr("assistants.entry.accept")) { decide(.accept) }
            Button(tr("common.cancel"), role: .cancel) {}
        } message: {
            Text(tr(hasDraft ? "assistants.entry.acceptDraftNote" : "assistants.entry.markDoneNote"))
        }
        .task { await page.refreshEntry(id) }
    }

    private var hasDraft: Bool { page.entry(id)?.outputFile != nil }

    @ViewBuilder private func section(_ key: String, _ text: String?, note: String? = nil, color: Color = T.LD.fgMuted) -> some View {
        if let text, !text.isEmpty || key == "assistants.entry.failed" {
            VStack(alignment: .leading, spacing: T.Sp.s1) {
                Text(tr(key)).font(T.F.small()).foregroundStyle(color)
                if !text.isEmpty {
                    Text(text).font(T.F.lead()).lineSpacing(4).monospacedDigit().foregroundStyle(T.LD.fg).textSelection(.enabled)
                }
                if let note { Text(tr(note)).font(T.F.body()).foregroundStyle(T.LD.fgMuted) }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func actions(_ entry: AssistantEntry) -> some View {
        let away = page.inboxProblem?.desktopAway == true
        let locked = away || page.deciding.contains(entry.id)
        VStack(alignment: .leading, spacing: T.Sp.s2) {
            if away {
                note(page.inboxProblem?.key("") ?? "")
            } else if let reason = page.failedEntries[entry.id].flatMap({ MaintenanceState.shared.words($0) }) {
                StatusLine(text: reason, isError: true).accessibilityIdentifier("assistants.saveFailed")
            }
            if entry.decision == "PENDING" {
                if entry.openOnDesktop { note("assistants.entry.openOnDesktop", color: T.LD.fg) }
                // Side by side, the main one at the end; too large for that, one under the other.
                let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: T.Sp.s2)) : AnyLayout(HStackLayout(spacing: T.Sp.s2))
                row {
                    Button(tr("assistants.entry.ignore")) { decide(.ignore) }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(locked)
                        .accessibilityIdentifier("assistants.ignore")
                    if !entry.failed {
                        Button(tr("assistants.entry.accept")) { confirming = true }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(locked || !entry.actions.contains(.accept))
                            .accessibilityIdentifier("assistants.accept")
                    }
                }
            } else if let key = entry.statusKey {
                HStack(spacing: T.Sp.s3) {
                    Text(tr(key)).font(T.F.lead()).foregroundStyle(T.LD.fgMuted).accessibilityIdentifier("assistants.decided")
                    Spacer(minLength: 0)
                    if entry.actions.contains(.undo) {
                        Button(tr("assistants.entry.undo")) { decide(.undo) }
                            .buttonStyle(TextButtonStyle(font: T.F.lead(.semibold)))
                            .disabled(locked)
                            .accessibilityIdentifier("assistants.undo")
                    }
                }
                .frame(minHeight: T.touchMin)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(T.A.arrive, value: entry.decision)
    }

    private func note(_ key: String, color: Color = T.LD.fgMuted) -> some View {
        Text(tr(key)).font(T.F.body()).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private func decide(_ action: AssistantEntry.Action) {
        guard let entry = page.entry(id) else { return }
        Task { await page.decide(entry, action) }
    }
}
