// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import PDFKit
import LocalAuthentication

// Visual upgrade round 2 (dev-board#2528): every firm sheet has the round X at the leading edge and an inline title,
// fields on the raised surface, and its one action as the kit's primary button pinned at the bottom.

// MARK: - Reply: one sentence to the client, with three starters

struct FirmReplySheet: View {
    let matter: FirmMatter
    let send: (String) async -> Bool
    @State private var text = ""
    @State private var sending = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(matter: FirmMatter, send: @escaping (String) async -> Bool) { self.matter = matter; self.send = send }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: T.Sp.s2) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: T.Sp.s2) {
                        starter("firm.reply.question", "firm.reply.question.text")
                        starter("firm.reply.terms", "firm.reply.terms.text")
                        starter("firm.reply.callTime", "firm.reply.callTime.text")
                    }
                    .padding(.horizontal, T.Sp.s5)
                }
                TextField(tr("firm.reply.placeholder"), text: $text,
                          prompt: Text(tr("firm.reply.placeholder")).foregroundStyle(T.LD.fgFaint), axis: .vertical)
                    .lineLimit(4...12).focused($focused)
                    .fieldBox()
                    .padding(.horizontal, T.Sp.s5)
                    .accessibilityIdentifier("firm.reply.text")
                Spacer(minLength: 0)
            }
            .padding(.top, T.Sp.s2)
            .background(T.LD.page.ignoresSafeArea())
            .pinnedActions(on: T.LD.page) {
                Button {
                    sending = true
                    Task { if await send(trimmed) { dismiss() }; sending = false }
                } label: { BusyLabel(title: tr("firm.reply.send"), busy: sending) }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(sending || trimmed.isEmpty)
                .accessibilityIdentifier("firm.reply.send")
            }
            .sheetTopBar(FirmText.title(matter.client, matter.company, matter.template?.text ?? FirmMarkdown.firstHeading(matter.latest?.markdown)),
                         closeID: "firm.reply.close", closeDisabled: sending) { dismiss() }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(sending)
    }

    private func starter(_ label: String, _ insert: String) -> some View {
        Button(tr(label)) { text = tr(insert) + text; focused = true }
            .buttonStyle(ChipButtonStyle())
    }
}

// MARK: - Small fix: edit the latest text, save as the next version

struct FirmEditSheet: View {
    let version: FirmVersion
    let save: (String, String) async -> Bool
    @State private var markdown: String
    @State private var note = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    init(version: FirmVersion, save: @escaping (String, String) async -> Bool) {
        self.version = version; self.save = save
        _markdown = State(initialValue: version.markdown)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: T.Sp.s3) {
                TextField(tr("firm.edit.note"), text: $note, prompt: Text(tr("firm.edit.note")).foregroundStyle(T.LD.fgFaint))
                    .fieldBox()
                    .accessibilityIdentifier("firm.edit.note")
                TextEditor(text: $markdown)
                    .font(T.F.body()).foregroundStyle(T.LD.fg).tint(T.LD.accentText)
                    .scrollContentBackground(.hidden)
                    .padding(T.Sp.s3)
                    .background(T.LD.raised, in: RoundedRectangle(cornerRadius: T.R.md, style: .continuous))
                    .accessibilityIdentifier("firm.edit.text")
            }
            .padding(.horizontal, T.Sp.s5)
            .padding(.top, T.Sp.s2)
            .background(T.LD.page.ignoresSafeArea())
            .pinnedActions(on: T.LD.page) {
                Button {
                    saving = true
                    Task { if await save(markdown, note) { dismiss() }; saving = false }
                } label: { BusyLabel(title: tr("firm.edit.save", ["n": String(version.n + 1)]), busy: saving) }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(saving || markdown == version.markdown)
                .accessibilityIdentifier("firm.edit.save")
            }
            .sheetTopBar(tr("firm.edit.title"), closeID: "firm.edit.close", closeDisabled: saving) { dismiss() }
        }
        .interactiveDismissDisabled(markdown != version.markdown || saving)
    }
}

// MARK: - Sign off: three confirmations, a name, then the device owner (Face ID / passcode)

struct FirmSignoffSheet: View {
    let matter: FirmMatter
    let version: FirmVersion
    let link: FirmLink?
    let onSigned: (URL?) -> Void
    let onStale: () -> Void
    @State private var conflicts = false
    @State private var engagement = false
    @State private var reviewed = false
    @State private var details: [String: String] = [:]
    @State private var signing = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    static func ready(conflicts: Bool, engagement: Bool, reviewed: Bool, signer: FirmPortal.Signer?) -> Bool {
        conflicts && engagement && reviewed && signer != nil
    }
    private var signer: FirmPortal.Signer? { link?.signer(for: matter) }
    private var ready: Bool { Self.ready(conflicts: conflicts, engagement: engagement, reviewed: reviewed, signer: signer) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    GroupCard {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(FirmText.title(matter.client, matter.company, matter.template?.text ?? FirmMarkdown.firstHeading(matter.latest?.markdown)))
                                .font(T.F.lead(.semibold)).foregroundStyle(T.LD.fg)
                            if let doc = matter.template?.text { Text(doc).font(T.F.body()).foregroundStyle(T.LD.fgMuted) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, T.Sp.s4).padding(.vertical, T.Sp.s3)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    }
                    // The signature is the signed-in identity: shown, not typed.
                    GroupedSection(label: tr("firm.signoff.signer"), footnote: signerFootnote) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(signer?.name ?? "—").font(T.F.lead(.semibold)).foregroundStyle(T.LD.fg)
                            if let detail = signer?.detail { Text(detail).font(T.F.body()).foregroundStyle(T.LD.fgMuted) }
                        }
                        .padding(.horizontal, T.Sp.s4).padding(.vertical, T.Sp.s3)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("firm.signoff.signer")
                        if link?.asksDetails == true {
                            detail("title", tr("firm.signoff.lawyerTitle"), .jobTitle)
                            detail("firm", tr("firm.signoff.firm"), .organizationName)
                            detail("admission", tr("firm.signoff.admission"), nil)
                        }
                    }
                    // Attestations, not settings: checklist rows rather than switches.
                    GroupedSection(footnote: tr("firm.signoff.footer")) {
                        CheckboxRow(title: tr("firm.signoff.conflicts"), isOn: $conflicts).accessibilityIdentifier("firm.signoff.conflicts")
                        CheckboxRow(title: tr("firm.signoff.engagement"), isOn: $engagement).accessibilityIdentifier("firm.signoff.engagement")
                        CheckboxRow(title: tr("firm.signoff.reviewed", ["n": String(version.n)]), isOn: $reviewed).accessibilityIdentifier("firm.signoff.reviewed")
                    }
                    if let error {
                        Text(error).font(T.F.small()).foregroundStyle(T.LD.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, T.Sp.s4)
                            .accessibilityIdentifier("firm.signoff.error")
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                .padding(.top, T.Sp.s2)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .animation(T.A.arrive, value: error)
            }
            .background(T.LD.groupedPage.ignoresSafeArea())
            .pinnedActions(on: T.LD.groupedPage) {
                Button { Task { await sign() } } label: {
                    ZStack {
                        Label(tr("firm.signoff.confirm", ["n": String(version.n)]), systemImage: FirmOwnerCheck.symbol)
                            .opacity(signing ? 0 : 1)
                        if signing { ProgressView().controlSize(.small).tint(T.LD.onAccent) }
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!ready || signing)
                .accessibilityIdentifier("firm.signoff.confirm")
            }
            .sheetTopBar(tr("firm.signoff.title", ["n": String(version.n)]), closeID: "firm.signoff.close", closeDisabled: signing) { dismiss() }
        }
        .interactiveDismissDisabled(signing)
        .onAppear { if details.isEmpty { details = link?.savedDetails ?? [:] } }
    }

    private var signerFootnote: String? {
        if signer?.demo == true { return tr("firm.signoff.demo") }
        if link?.asksDetails == true { return tr("firm.signoff.firmHint") }
        return nil
    }

    private func detail(_ key: String, _ label: String, _ content: UITextContentType?) -> some View {
        TextField(label, text: Binding(get: { details[key] ?? "" }, set: { details[key] = $0 }),
                  prompt: Text(label).foregroundStyle(T.LD.fgFaint))
            .textContentType(content).submitLabel(.done)
            .fieldRow()
            .accessibilityIdentifier("firm.signoff." + key)
    }

    private func sign() async {
        guard ready, let signer, let link, let client = link.client else { return }
        signing = true; defer { signing = false }
        guard await FirmOwnerCheck.confirm(reason: tr("firm.signoff.reason")) else { return }
        do {
            let given = link.asksDetails ? details.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) } : [:]
            let pdf = try await client.signoff(matter.id, version: version.n, name: signer.name, details: given)
            if link.asksDetails { link.savedDetails = given }
            dismiss()
            onSigned(pdf.flatMap(URL.init(string:)))
        } catch let e as FirmPortalError where e.code == "version_changed" {
            error = e.errorDescription
            reviewed = false
            onStale()
        } catch {
            self.error = userFacingMessage(for: error)
        }
    }
}

/// Device-owner confirmation before an irreversible professional act. Falls back to the passcode;
/// a device without any owner authentication relies on the explicit confirmations alone.
enum FirmOwnerCheck {
    nonisolated(unsafe) static var override: ((String) async -> Bool)?
    /// The glyph for the check that will follow (Face ID, Touch ID, Optic ID, or the passcode).
    @MainActor static var symbol: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        switch ctx.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock"
        }
    }
    @MainActor static func confirm(reason: String) async -> Bool {
        if let override { return await override(reason) }
#if DEBUG
        if FirmUITestSeed.isOn { return true }
#endif
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return true }
        return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

// MARK: - PDF

struct FirmPDFSheet: View {
    let url: URL
    @State private var document: PDFDocument?
    @State private var failed = false
    @State private var attempt = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let document { FirmPDFKitView(document: document).ignoresSafeArea(edges: .bottom) }
                else {
                    VStack(alignment: .leading) {
                        if failed {
                            StatusLine(text: tr("firm.error.network"), isError: true, retry: { attempt += 1 })
                        } else {
                            LoadingSlot()
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, T.Sp.s5)
                    .padding(.top, T.Sp.s4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(T.LD.page.ignoresSafeArea())
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SheetCloseButton { dismiss() }.accessibilityIdentifier("firm.pdf.close") }
                if document != nil { ToolbarItem(placement: .primaryAction) { ShareLink(item: url).tint(T.LD.accentText) } }
            }
        }
        .task(id: attempt) {
            failed = false
            guard FirmPortalLink.isPortalURL(url) else { failed = true; return }
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                if let d = PDFDocument(data: data) { document = d } else { failed = true }
            } catch { failed = true }
        }
    }
}

private struct FirmPDFKitView: UIViewRepresentable {
    let document: PDFDocument
    func makeUIView(context: Context) -> PDFView {
        let v = PDFView(); v.autoScales = true; v.displayDirection = .vertical; v.document = document; return v
    }
    func updateUIView(_ v: PDFView, context: Context) { if v.document !== document { v.document = document } }
}

// MARK: - Conversation

struct FirmConversationSheet: View {
    let matter: FirmMatter
    @Environment(\.dismiss) private var dismiss
    private var entries: [FirmTranscriptEntry] { matter.transcript.filter { $0.role != "event" } }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
                        VStack(alignment: .leading, spacing: T.Sp.s1) {
                            Text(who(e)).font(T.F.small()).foregroundStyle(e.role == "lawyer" ? FirmColor.accent : T.LD.fgMuted)
                            Text(FirmMarkdown.inline(e.content)).font(T.F.body()).foregroundStyle(T.LD.fg)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, T.Sp.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .bottom) { Hairline(color: T.LD.rule) }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, T.Sp.s5)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(T.LD.page.ignoresSafeArea())
            .sheetTopBar(tr("firm.matter.conversation", ["count": String(entries.count)]), closeID: "firm.conversation.close") { dismiss() }
        }
    }
    private func who(_ e: FirmTranscriptEntry) -> String {
        switch e.role {
        case "user": tr("firm.who.client")
        case "lawyer": e.name.flatMap { $0.isEmpty ? nil : $0 } ?? tr("firm.tab")
        default: tr("firm.who.assistant")
        }
    }
}

// MARK: - Join (Settings → Firm review)

struct FirmJoinView: View {
    @State private var portal = FirmPortal.shared
    @State private var link = ""
    @State private var trial = ""
    @State private var showTrial = false
    @State private var error: String?
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    // Every linked portal stays visible, including one that can't be reached right now, so it can be retried or removed.
                    ForEach(portal.links.filter { $0.access != .none }, id: \.portalID) { l in
                        GroupedSection {
                            CardText(text: Self.status(l), font: T.F.lead(), color: T.LD.fg)
                                .accessibilityIdentifier("firm.join.status")
                            if l.access == .failed {
                                CardText(text: tr("firm.error.network"), color: T.LD.danger)
                            }
                            if let until = l.me?.trialUntil {
                                CardText(text: tr("firm.trial.until", ["date": String(until.prefix(10))]))
                            }
                            if [.pending, .checking, .failed].contains(l.access) {
                                ActionRow(title: tr("firm.status.check"), busy: l.access == .checking) { Task { await l.check() } }
                            }
                            DestructiveRow(title: tr("firm.leave")) { portal.disconnect(l.portalID) }
                                .accessibilityIdentifier("firm.leave")
                        }
                    }
                    GroupedSection(label: portal.links.isEmpty ? nil : tr("firm.join.title"), footnote: tr("firm.join.body")) {
                        TextField(tr("firm.join.link"), text: $link, prompt: Text(tr("firm.join.link")).foregroundStyle(T.LD.fgFaint))
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .fieldRow()
                            .accessibilityIdentifier("firm.join.link")
                        if showTrial {
                            SecureField(tr("firm.trial.code"), text: $trial, prompt: Text(tr("firm.trial.code")).foregroundStyle(T.LD.fgFaint))
                                .fieldRow()
                                .accessibilityIdentifier("firm.join.trial")
                        } else {
                            ActionRow(title: tr("firm.trial.use")) { withAnimation(T.A.arrive) { showTrial = true } }
                        }
                    }
                    if let error {
                        Text(error).font(T.F.small()).foregroundStyle(T.LD.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, T.Sp.s4)
                            .accessibilityIdentifier("firm.join.error")
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                .padding(.top, T.Sp.s2)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .animation(T.A.arrive, value: error)
                .animation(T.A.arrive, value: portal.links.count)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(T.LD.groupedPage.ignoresSafeArea())
            .pinnedActions(on: T.LD.groupedPage) {
                Button { Task { await join() } } label: { BusyLabel(title: tr("firm.join.connect"), busy: working) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(working || link.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("firm.join.connect")
            }
            .sheetTopBar(tr("firm.settings.title"), closeID: "firm.join.close", closeDisabled: working) { dismiss() }
        }
        .interactiveDismissDisabled(working)
    }

    static func status(_ l: FirmLink) -> String {
        switch l.access {
        case .pending, .checking: tr("firm.status.pending", ["firm": l.firmName])
        case .revoked: tr("firm.status.revoked", ["firm": l.firmName])
        case .failed, .none: l.firmName
        default: tr("firm.status.approved", ["firm": l.firmName])
        }
    }

    private func join() async {
        error = nil
        guard let id = FirmPortalLink.portal(from: link) else { error = tr("firm.join.badHost"); return }
        working = true; defer { working = false }
        if portal.scope == nil { await portal.restore(userID: nil) }
        error = await portal.connect(portal: id, trialCode: showTrial ? trial : nil)
        if error == nil { link = ""; trial = ""; showTrial = false }
    }
}
