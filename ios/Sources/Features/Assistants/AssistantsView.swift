// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The Assistant tab (dev-board#2588): the assistants on the user's computer, then the cloud assistant that was the
/// whole tab before. Where the area is not available the tab is that cloud assistant, exactly as it was.
struct AssistantsTab: View {
    @Bindable var area: AssistantsModel
    let personal: PersonalWorkspaceModel

    var body: some View {
        if area.shown == false {
            AssistantView(model: personal)
        } else {
            NavigationStack(path: $area.path) {
                AssistantsListView(area: area, personal: personal)
                    .navigationDestination(for: AssistantsRoute.self) { route in
                        switch route {
                        case .assistant(let key): AssistantPageView(area: area, page: area.page(key))
                        case .entry(let assistant, let entry): AssistantEntryView(page: area.page(assistant), id: entry)
                        case .personal: AssistantView(model: personal, embedded: true)
                        }
                    }
            }
            .task(id: [area.visible, MaintenanceState.shared.line == nil]) {
                while area.visible, !Task.isCancelled {
                    await area.refresh()
                    // Asked again when maintenance is over; until then only the one probe goes out.
                    if MaintenanceState.shared.line != nil { return }
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }
    }
}

private struct AssistantsListView: View {
    let area: AssistantsModel
    let personal: PersonalWorkspaceModel
    @State private var showSettings = false
    @Environment(AppModel.self) private var account

    private var list: AssistantsListState { area.list ?? AssistantsListState(known: []) }

    var body: some View {
        List {
            if area.gone {
                Text(tr("assistants.gone")).font(T.F.body()).foregroundStyle(T.LD.fgMuted).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("assistants.gone").assistantsRow()
            }
            if let problem = list.problem {
                AssistantsNotice(problem: problem) { Task { await area.refresh() } }
                    .assistantsRow()
            } else if list.rows.isEmpty, area.loading || area.list == nil {
                LoadingSlot().assistantsRow()
            }
            ForEach(list.rows) { row in
                NavigationLink(value: AssistantsRoute.assistant(row.assistant.key)) { AssistantRow(row: row, dimmed: list.dimmed).assistantsLink() }
                    .navigationLinkIndicatorVisibility(.hidden)
                    .accessibilityIdentifier("assistants.row.\(row.id)")
                    .assistantsRow(padded: false)
            }
            NavigationLink(value: AssistantsRoute.personal) {
                HStack(spacing: T.Sp.s3) {
                    AssistantAvatar(tone: .ink) { Image(systemName: "iphone") }
                    Text(tr("assistants.personal")).font(T.F.lead()).foregroundStyle(T.LD.fg)
                }
                .assistantsLink()
            }
            .navigationLinkIndicatorVisibility(.hidden)
            .accessibilityIdentifier("assistants.personal")
            .assistantsRow(padded: false)
        }
        .flatList()
        .environment(\.defaultMinListRowHeight, 64)
        .animation(T.A.arrive, value: list)
        .animation(T.A.arrive, value: area.gone)
        .refreshable { await area.refresh() }
        .navigationTitle(tr("assistants.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { AccountToolbarItem { showSettings = true } }
        .sheet(isPresented: $showSettings, onDismiss: { Task { await personal.load() } }) {
            SettingsView(onClose: { showSettings = false }).environment(account)
        }
    }
}

private struct AssistantRow: View {
    let row: AssistantsListState.Row
    let dimmed: Bool

    var body: some View {
        let badge = AssistantBadge(row.assistant)
        HStack(spacing: T.Sp.s3) {
            AssistantAvatar(tone: badge.tone) { Text(badge.glyph) }.opacity(dimmed ? 0.5 : 1)
            Text(row.assistant.name).font(T.F.lead()).foregroundStyle(dimmed ? T.LD.fgFaint : T.LD.fg)
                .lineLimit(2)
            Spacer(minLength: T.Sp.s2)
            if let pending = row.pending {
                Text(String(pending)).font(T.F.lead(.semibold)).monospacedDigit().foregroundStyle(T.LD.accentText)
                    .contentTransition(.numericText())
                    .accessibilityLabel(tr("assistants.pendingCount", ["count": String(pending)]))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A round soft tone with one letter.
struct AssistantAvatar<Glyph: View>: View {
    let tone: AssistantBadge.Tone
    @ViewBuilder var glyph: Glyph
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 40

    var body: some View {
        glyph
            .font(T.F.lead(.semibold))
            .foregroundStyle(colors.text)
            .frame(width: size, height: size)
            .background(colors.fill, in: Circle())
            .accessibilityHidden(true)
    }

    private var colors: (fill: Color, text: Color) {
        switch tone {
        case .pine: (T.LD.pair(T.AvL.pineBg, T.AvD.pineBg), T.LD.pair(T.AvL.pineFg, T.AvD.pineFg))
        case .slate: (T.LD.pair(T.AvL.slateBg, T.AvD.slateBg), T.LD.pair(T.AvL.slateFg, T.AvD.slateFg))
        case .sand: (T.LD.pair(T.AvL.sandBg, T.AvD.sandBg), T.LD.pair(T.AvL.sandFg, T.AvD.sandFg))
        case .plum: (T.LD.pair(T.AvL.plumBg, T.AvD.plumBg), T.LD.pair(T.AvL.plumFg, T.AvD.plumFg))
        case .ink: (T.LD.pair(T.AvL.inkBg, T.AvD.inkBg), T.LD.pair(T.AvL.inkFg, T.AvD.inkFg))
        }
    }
}

// MARK: - Shared pieces of the area

/// The one line that says why nothing newer is shown. Only a failure offers Retry; the rest is settled on the computer.
struct AssistantsNotice: View {
    let problem: AssistantsProblem
    let retry: () -> Void

    var body: some View {
        Group {
            if problem == .maintenance {
                if let line = MaintenanceState.shared.line { StatusLine(text: line, retry: retry, retryID: "assistants.retry") }
            } else if problem.desktopAway {
                Text(tr(problem.key(""))).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                StatusLine(text: tr(problem.key("assistants.loadFailed")), isError: true, retry: retry, retryID: "assistants.retry")
            }
        }
        .accessibilityIdentifier("assistants.notice")
    }
}

extension View {
    /// A row of a flat list at the page margin. `padded: false`: the content brings its own room (`assistantsLine`).
    func assistantsRow(padded: Bool = true) -> some View {
        listRowInsets(EdgeInsets(top: padded ? T.Sp.s3 : 0, leading: T.Sp.s5, bottom: padded ? T.Sp.s3 : 0, trailing: T.Sp.s5))
            .listRowSeparator(.hidden)
            .listRowBackground(T.LD.page)
    }

    /// The row's content with the line under it, drawn here because the list's own line does not end at the margin:
    /// beside the foldable's status column, or right to left, it runs on past the text and under that column.
    func assistantsLine() -> some View {
        padding(.vertical, T.Sp.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Hairline(color: T.LD.rule) }
    }

    /// The same for a row that opens something: its arrow is inside, so the line reaches the margin under it. The link
    /// itself hides the list's own arrow (`navigationLinkIndicatorVisibility`); from in here that has no effect.
    func assistantsLink() -> some View {
        HStack(spacing: T.Sp.s2) {
            self.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.forward").font(T.F.small().weight(.semibold)).foregroundStyle(T.LD.fgFaint).accessibilityHidden(true)
        }
        .assistantsLine()
    }
}
