// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// One matter, in the order a partner reads it: the client's list for the lawyer, how the red flags were
/// settled, what changed, the document; the conversation is one tap away.
struct FirmMatterView: View {
    let ref: FirmMatterRef
    @State private var portal = FirmPortal.shared
    private var id: String { ref.id }
    private var link: FirmLink? { portal.link(ref.portal) }
    @State private var matter: FirmMatter?
    @State private var error: String?
    @State private var sheet: Sheet?
    @State private var toast: String?
    @State private var showConversation = false
    @State private var confirmSendBack = false
    @State private var busy = false
    /// What changed, computed once per loaded matter (the comparison is O(lines²); never in `body`).
    @State private var edits: [FirmDiff.Row] = []

    enum Sheet: Identifiable {
        case reply, edit, signoff, pdf(URL)
        var id: String {
            switch self {
            case .reply: "reply"
            case .edit: "edit"
            case .signoff: "signoff"
            case .pdf(let u): "pdf:" + u.absoluteString
            }
        }
    }

    var body: some View {
        ScrollView {
            if let m = matter {
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    header(m)
                    forLawyer(m)
                    flags(m)
                    changes(m)
                    document(m)
                    GroupCard {
                        NavRow(title: tr("firm.matter.conversation", ["count": String(m.transcript.filter { $0.role != "event" }.count)])) { showConversation = true }
                            .accessibilityIdentifier("firm.conversation")
                    }
                }
                .padding(.horizontal, T.Sp.s4).padding(.top, T.Sp.s2).padding(.bottom, T.Sp.s6)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .transition(.opacity)
            } else if let error {
                StatusLine(text: error, isError: true, retry: { Task { await load() } })
                    .padding(.horizontal, T.Sp.s5).padding(.top, T.Sp.s4)
            } else {
                LoadingSlot().padding(.top, T.Sp.s4)
            }
        }
        .animation(T.A.arrive, value: matter == nil)
        .background(FirmColor.background.ignoresSafeArea())
        .navigationTitle(matter?.template?.text ?? "")
        .navigationBarTitleDisplayMode(.inline)
        // A matter is a focused task: its own action bar replaces the tab bar instead of stacking on it.
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) { if let m = matter, !["signed", "closed"].contains(m.status) { actionBar(m) } }
        .overlay(alignment: .top) {
            if let toast {
                Text(toast).font(T.F.body()).foregroundStyle(T.LD.fg)
                    .padding(.horizontal, T.Sp.s4).frame(minHeight: 40)
                    .background(T.LD.raised, in: Capsule()).padding(.top, T.Sp.s2)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityIdentifier("firm.toast")
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $sheet) { s in
            switch s {
            case .reply:
                if let m = matter { FirmReplySheet(matter: m) { text in await act { try await $0.message(m.id, text: text, lawyer: link?.lawyerName ?? "") } done: { show(tr("firm.reply.sent")) } } }
            case .edit:
                if let m = matter, let v = m.latest { FirmEditSheet(version: v) { md, note in await act { _ = try await $0.saveVersion(m.id, markdown: md, note: note, lawyer: link?.lawyerName ?? "") } } }
            case .signoff:
                if let m = matter, let v = m.latest { FirmSignoffSheet(matter: m, version: v, link: link, onSigned: { url in
                    Task { await load(); await portal.refresh() }
                    if let url { sheet = .pdf(url) }
                }, onStale: { Task { await load() } }) }
            case .pdf(let url):
                FirmPDFSheet(url: url)
            }
        }
        .sheet(isPresented: $showConversation) { if let m = matter { FirmConversationSheet(matter: m) } }
        .confirmationDialog(tr("firm.sendBack"), isPresented: $confirmSendBack, titleVisibility: .visible) {
            Button(tr("firm.sendBack")) { Task { await act { try await $0.setStatus(id, status: "awaiting_client") } } }
        } message: { Text(tr("firm.sendBack.confirm")) }
    }

    // MARK: Sections

    private func header(_ m: FirmMatter) -> some View {
        VStack(alignment: .leading, spacing: T.Sp.s1) {
            Text(FirmText.title(m.client, m.company, m.template?.text ?? FirmMarkdown.firstHeading(m.latest?.markdown))).font(T.F.title()).foregroundStyle(T.LD.fg)
                .fixedSize(horizontal: false, vertical: true)
            if let name = m.lawyerDisplayName {
                Text(tr("firm.matter.requestedLawyer", ["name": name])).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
            }
            if let c = m.consult, c.status == "requested" || c.status == "scheduled" {
                HStack(spacing: T.Sp.s2) {
                    Image(systemName: "phone")
                    Text(c.status == "scheduled" ? tr("firm.matter.callScheduled") : FirmText.callLine(c.times))
                }
                .font(T.F.body()).foregroundStyle(c.status == "requested" ? FirmColor.urgent : FirmColor.accent)
                .padding(.top, T.Sp.s1)
                .accessibilityIdentifier("firm.call")
            }
        }
        .padding(.horizontal, T.Sp.s4)
        .padding(.top, T.Sp.s2)
    }

    private func forLawyer(_ m: FirmMatter) -> some View {
        let items = m.forLawyer ?? []
        return section(tr("firm.matter.forLawyer") + (items.isEmpty ? "" : " · \(items.count)")) {
            if items.isEmpty {
                cardLine { Text(tr("firm.matter.forLawyerEmpty")).font(T.F.body()).foregroundStyle(T.LD.fgMuted) }
            }
            ForEach(Array(items.enumerated()), id: \.offset) { i, q in
                cardLine {
                    HStack(alignment: .firstTextBaseline, spacing: T.Sp.s3) {
                        Text("\(i + 1)").font(T.F.body().weight(.semibold)).monospacedDigit().foregroundStyle(FirmColor.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            if let s = FirmText.section(q.section), !q.text.hasPrefix(q.section ?? "") {
                                Text(s).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                            }
                            Text(q.text).font(T.F.lead()).foregroundStyle(T.LD.fg).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("firm.forLawyer")
    }

    @ViewBuilder private func flags(_ m: FirmMatter) -> some View {
        if let v = m.flagsVersion, let flags = v.notes?.flags, !flags.isEmpty {
            section(tr("firm.matter.flags") + " · " + tr("firm.matter.version", ["n": String(v.n)])) {
                ForEach(flags) { f in cardLine { flagRow(f, settlement: m.settlement(of: f)) } }
                let fresh = m.newFlags
                if !fresh.isEmpty, let latest = m.latest {
                    // Flags the newest draft raised after the client settled the others: never hidden behind them.
                    cardLine {
                        Text(tr("firm.matter.flagsNew", ["n": String(latest.n)])).font(T.F.body().weight(.semibold))
                            .foregroundStyle(FirmColor.urgent)
                            .accessibilityIdentifier("firm.flags.new")
                    }
                    ForEach(fresh) { f in cardLine { flagRow(f, settlement: nil) } }
                }
            }
            .accessibilityIdentifier("firm.flags")
        }
    }

    private func flagRow(_ f: FirmFlag, settlement s: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: T.Sp.s3) {
            Circle().fill(f.level == "high" ? FirmColor.urgent : FirmColor.waiting).frame(width: 8, height: 8)
                .alignmentGuide(.firstTextBaseline) { d in d[.bottom] }
            Text([FirmText.section(f.section), f.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(T.F.lead()).foregroundStyle(T.LD.fg).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: T.Sp.s2)
            FirmChip(text: tr(Self.settlementKey(s)), color: s == "lawyer" ? FirmColor.waiting : s == nil ? T.LD.fgMuted : FirmColor.accent)
        }
    }

    static func settlementKey(_ s: String?) -> String {
        switch s {
        case "noted": "firm.flag.noted"
        case "kept": "firm.flag.kept"
        case "lawyer": "firm.flag.lawyer"
        default: "firm.flag.open"
        }
    }

    @ViewBuilder private func changes(_ m: FirmMatter) -> some View {
        if let v = m.latest {
            section(tr("firm.matter.changes", ["n": String(v.n)])) {
                if m.previous != nil {
                    let notes = v.notes?.changes ?? []
                    cardLine {
                        VStack(alignment: .leading, spacing: T.Sp.s2) {
                            ForEach(notes, id: \.self) { Text("• " + $0).font(T.F.body()).foregroundStyle(T.LD.fg).fixedSize(horizontal: false, vertical: true) }
                            ForEach(Array(edits.enumerated()), id: \.offset) { _, e in
                                switch e {
                                case .removed(let t): Text(Self.whole(tr("firm.change.removed"), t, color: FirmColor.urgent, removed: true)).font(T.F.body()).fixedSize(horizontal: false, vertical: true)
                                case .added(let t): Text(Self.whole(tr("firm.change.added"), t, color: FirmColor.accent, removed: false)).font(T.F.body()).fixedSize(horizontal: false, vertical: true)
                                case .changed(let old, let new):
                                    // Both versions of a reworded sentence, one right under the other, differing words marked.
                                    VStack(alignment: .leading, spacing: T.Sp.s1) {
                                        Text(Self.sentence(tr("firm.change.before"), old, text: T.LD.fgMuted, mark: FirmColor.urgent, removed: true))
                                        Text(Self.sentence(tr("firm.change.after"), new, text: T.LD.fg, mark: FirmColor.accent, removed: false))
                                    }
                                    .font(T.F.body())
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityElement(children: .combine)
                                    .accessibilityIdentifier("firm.change")
                                }
                            }
                        }
                    }
                } else {
                    cardLine { Text(tr("firm.matter.firstVersion")).font(T.F.body()).foregroundStyle(T.LD.fgMuted) }
                }
            }
            .accessibilityIdentifier("firm.changes")
        }
    }

    /// An added or deleted line. The word in front says which: colour alone is not enough.
    static func whole(_ label: String, _ line: String, color: Color, removed: Bool) -> AttributedString {
        var text = AttributedString(FirmMarkdown.plain(line))
        text.foregroundColor = color
        if removed { text.strikethroughStyle = .single }
        return sentence(label, [], text: color, mark: color, removed: removed) + text
    }

    static func sentence(_ label: String, _ pieces: [FirmDiff.Piece], text: Color, mark: Color, removed: Bool) -> AttributedString {
        var out = AttributedString(label + "  ")
        out.foregroundColor = T.LD.fgMuted
        out.inlinePresentationIntent = .stronglyEmphasized
        for p in pieces {
            var run = AttributedString(p.text)
            run.foregroundColor = p.changed ? mark : text
            if p.changed {
                run.inlinePresentationIntent = .stronglyEmphasized
                if removed { run.strikethroughStyle = .single } else { run.underlineStyle = .single }
            }
            out += run
        }
        return out
    }

    @ViewBuilder private func document(_ m: FirmMatter) -> some View {
        if let v = m.latest {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    FirmSectionTitle(text: tr("firm.matter.document") + " · " + tr("firm.matter.version", ["n": String(v.n)]))
                    Spacer()
                    if let s = v.pdfUrl, let url = URL(string: s) {
                        Button(tr("firm.matter.pdf")) { sheet = .pdf(url) }
                            .buttonStyle(TextButtonStyle(font: T.F.body().weight(.semibold)))
                            .accessibilityIdentifier("firm.pdf")
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                GroupCard {
                    FirmMarkdownView(markdown: v.markdown).padding(T.Sp.s4)
                }
            }
        } else {
            section(tr("firm.matter.document")) { cardLine { Text(tr("firm.matter.noDraft")).font(T.F.body()).foregroundStyle(T.LD.fgMuted) } }
        }
    }

    /// A small label, then one card whose lines are divided by hairlines (the kit's grouped section).
    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: T.Sp.s2) {
            FirmSectionTitle(text: title).padding(.horizontal, T.Sp.s4)
            GroupCard { content() }
        }
    }

    /// One line of a section card: row padding, 52 high at least, hairline above (hidden on the first).
    private func cardLine<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(.horizontal, T.Sp.s4).padding(.vertical, T.Sp.s3)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .rowSeparator()
    }

    // MARK: Actions

    private func actionBar(_ m: FirmMatter) -> some View {
        HStack(spacing: T.Sp.s3) {
            // The icon gives way before the word does (long languages, large text).
            Button { sheet = .reply } label: {
                ViewThatFits(in: .horizontal) {
                    Label(tr("firm.action.reply"), systemImage: "arrowshape.turn.up.left")
                    Text(tr("firm.action.reply"))
                    Image(systemName: "arrowshape.turn.up.left")
                }
            }
            .accessibilityLabel(tr("firm.action.reply"))
                .buttonStyle(SecondaryButtonStyle()).accessibilityIdentifier("firm.reply")
            Menu {
                if m.consult?.status == "requested" { Button(tr("firm.call.confirm"), systemImage: "phone.badge.checkmark") { Task { await act { try await $0.consult(id, status: "scheduled") } } } }
                if m.consult?.status == "scheduled" { Button(tr("firm.call.done"), systemImage: "checkmark") { Task { await act { try await $0.consult(id, status: "done") } } } }
                if m.latest != nil { Button(tr("firm.edit.title"), systemImage: "pencil") { sheet = .edit } }
                if m.status != "awaiting_client" { Button(tr("firm.sendBack"), systemImage: "arrow.uturn.backward") { confirmSendBack = true } }
            } label: {
                Image(systemName: "ellipsis")
                    .font(T.F.lead(.semibold)).foregroundStyle(T.LD.fg)
                    .frame(width: 50, height: 50)
                    .background(T.LD.raised, in: Circle())
                    .contentShape(Circle())
            }
                .buttonStyle(PressFeedbackStyle()).accessibilityIdentifier("firm.more").accessibilityLabel(tr("firm.action.more"))
            Button { sheet = .signoff } label: { RingLabel(title: tr("firm.action.signoff"), busy: busy, tint: T.LD.onAccent) }
                .buttonStyle(PrimaryButtonStyle()).disabled(m.latest == nil).accessibilityIdentifier("firm.signoff")
        }
        .disabled(busy)
        .padding(.horizontal, T.Sp.s4).padding(.vertical, T.Sp.s3)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        // The bar sits on the card surface so the raised Reply and More buttons read as buttons in both modes.
        .background(FirmColor.card.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Hairline(color: T.LD.rule) }
    }

    private func load() async {
        guard let client = link?.client else { error = tr("firm.error.access"); return }
        do {
            let m = try await client.matter(id)
            if let v = m.latest, let p = m.previous {
                edits = await Task.detached(priority: .userInitiated) { FirmDiff.rows(from: p.markdown, to: v.markdown) }.value
            } else { edits = [] }
            matter = m; error = nil
        }
        catch { self.error = userFacingMessage(for: error) }
    }

    /// Runs one portal action, then reloads the matter (fresh state before any next step) and the inbox.
    @discardableResult
    private func act(_ work: (FirmPortalClient) async throws -> Void, done: (() -> Void)? = nil) async -> Bool {
        guard let client = link?.client else { return false }
        busy = true; defer { busy = false }
        do {
            try await work(client)
            await load(); await portal.refresh()
            done?()
            return true
        } catch {
            show(userFacingMessage(for: error))
            await load()
            return false
        }
    }

    private func show(_ text: String) {
        withAnimation { toast = text }
        Task { try? await Task.sleep(for: .seconds(2.5)); withAnimation { toast = nil } }
    }
}

// MARK: - Markdown (readable on a phone; headings, lists and emphasis)

enum FirmMarkdown {
    static func plain(_ block: String) -> String {
        block.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces)
    }
    /// Display blocks: every `#` line is its own heading (level = number of #), body lines between them stay
    /// together, so "## 第1条\n本文…" is a heading followed by body text, not one heading block.
    /// The first heading of a draft, as plain text (title fallback for unnamed matters).
    static func firstHeading(_ markdown: String?) -> String? {
        guard let markdown, let h = blocks(markdown).first(where: { $0.level > 0 }) else { return nil }
        let t = plain(h.text)
        return t.isEmpty ? nil : t
    }
    static func blocks(_ markdown: String) -> [(level: Int, text: String)] {
        var out: [(level: Int, text: String)] = []
        for paragraph in FirmDiff.paragraphs(markdown) {
            var body: [String] = []
            func flush() { if !body.isEmpty { out.append((0, body.joined(separator: "\n"))); body = [] } }
            for line in paragraph.components(separatedBy: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("#") {
                    flush()
                    out.append((t.prefix { $0 == "#" }.count, String(t.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
                } else if !t.isEmpty { body.append(line) }
            }
            flush()
        }
        return out
    }
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

struct FirmMarkdownView: View {
    let markdown: String
    var body: some View {
        VStack(alignment: .leading, spacing: T.Sp.s3) {
            ForEach(Array(FirmMarkdown.blocks(markdown).enumerated()), id: \.offset) { _, block in
                if block.level > 0 {
                    Text(FirmMarkdown.inline(block.text))
                        .font(T.F.lead(.semibold))
                        .padding(.top, block.level <= 1 ? 0 : T.Sp.s1)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    Text(FirmMarkdown.inline(block.text)).font(T.F.body()).lineSpacing(4)
                }
            }
        }
        .foregroundStyle(T.LD.fg)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("firm.document")
    }
}

/// Section title in the system style. No letter-spacing or uppercasing: both break CJK text apart.
struct FirmSectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
            .accessibilityAddTraits(.isHeader)
    }
}
