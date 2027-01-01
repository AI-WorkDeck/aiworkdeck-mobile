// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct PersonalAssistantReport: Decodable {
    let id: Int64
    let status: String
    let aiContentReport: Bool?
    let reporterResponse: String?
    let responsePublishedAt: String?
}

@MainActor @Observable
final class PersonalAssistantReportModel: Identifiable {
    var id: String { conversationID }
    var description = ""
    private(set) var reportID: Int64?
    private(set) var progress: PersonalAssistantReport?
    private(set) var busy = false
    private(set) var error: String?
    private let conversationID: String
    private let service: PersonalWorkspaceService
    private let account: String?
    private let host: URL

    init(conversationID: String, service: PersonalWorkspaceService) {
        self.conversationID = conversationID; self.service = service
        account = service.sessionID(); host = service.baseURL()
    }
    private var isCurrent: Bool { account != nil && service.sessionID() == account && service.baseURL() == host }
    var canSubmit: Bool { !busy && !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && description.count <= 2000 }

    func submit() async {
        guard canSubmit, reportID == nil, isCurrent else { return }
        busy = true; error = nil
        do {
            let id = try await service.reportAssistant(conversationID, description: description)
            guard isCurrent else { busy = false; return }
            reportID = id
        } catch is CancellationError {} catch { if isCurrent { self.error = userFacingMessage(for: error) } }
        busy = false
        if reportID != nil { await refresh() }
    }
    func refresh() async {
        guard let id = reportID, !busy, isCurrent else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let result = try await service.assistantReport(id)
            guard isCurrent else { return }
            guard let result else { throw APIError(message: tr("error.badResponse")) }
            progress = result
        } catch is CancellationError {} catch { if isCurrent { self.error = userFacingMessage(for: error) } }
    }
}

/// Report an AI answer (AS9). Visual upgrade round 2: grouped page, the reason in a card with the privacy notice under
/// it, Send as the one primary button; after sending, the status and any human response in a card.
struct PersonalAssistantReportView: View {
    @Bindable var model: PersonalAssistantReportModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    if model.reportID != nil {
                        GroupedSection {
                            CardText(text: tr("personal.report.sent"), font: T.F.lead(), color: T.LD.fg)
                                .accessibilityIdentifier("personal.reportSent")
                            if let progress = model.progress {
                                CardText(text: tr(progress.status == "RESOLVED" ? "personal.report.resolved" : "personal.report.processing"))
                                    .accessibilityIdentifier("personal.reportStatus")
                            }
                        }
                        if let progress = model.progress {
                            if let response = progress.reporterResponse, !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                GroupedSection(label: tr("personal.report.response"),
                                               footnote: progress.responsePublishedAt.map { tr("personal.report.responsePublishedAt", ["time": PersonalDates.display($0) ?? $0]) }) {
                                    CardText(text: response, font: T.F.lead(), color: T.LD.fg)
                                        .accessibilityIdentifier("personal.reportResponse")
                                }
                            } else {
                                Text(tr("personal.report.noResponse")).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                                    .padding(.horizontal, T.Sp.s4)
                            }
                        }
                    } else {
                        GroupedSection(footnote: tr("personal.report.privacy")) {
                            TextField(tr("personal.report.reason"), text: $model.description,
                                      prompt: Text(tr("personal.report.reason")).foregroundStyle(T.LD.fgFaint), axis: .vertical)
                                .lineLimit(4...10)
                                .font(T.F.lead()).foregroundStyle(T.LD.fg).tint(T.LD.accentText)
                                .padding(T.Sp.s4)
                                .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                                .disabled(model.busy)
                                .accessibilityIdentifier("personal.reportReason")
                                .onChange(of: model.description) { _, value in
                                    if value.count > 2000 { model.description = String(value.prefix(2000)) }
                                }
                        }
                    }
                    if let error = MaintenanceState.shared.text(model.error) {
                        HStack(alignment: .firstTextBaseline, spacing: T.Sp.s2) {
                            Text(error).font(T.F.small()).foregroundStyle(Maintenance.shared.isLine(error) ? T.LD.fgMuted : T.LD.danger)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("personal.reportError")
                            Button(tr("project.retry")) { Task { if model.reportID == nil { await model.submit() } else { await model.refresh() } } }
                                .buttonStyle(TextButtonStyle(font: T.F.small().weight(.semibold)))
                                .disabled(model.busy).accessibilityIdentifier("personal.reportRetry")
                        }
                        .padding(.horizontal, T.Sp.s4)
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                .padding(.top, T.Sp.s2)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .animation(T.A.arrive, value: model.reportID)
                .animation(T.A.arrive, value: model.error)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(T.LD.groupedPage.ignoresSafeArea())
            .pinnedActions(on: T.LD.groupedPage) {
                if model.reportID != nil {
                    Button { Task { await model.refresh() } } label: { RingLabel(title: tr("personal.report.refreshProgress"), busy: model.busy) }
                        .buttonStyle(TextButtonStyle())
                        .disabled(model.busy).accessibilityIdentifier("personal.reportRefresh")
                } else {
                    Button { Task { await model.submit() } } label: { BusyLabel(title: tr("personal.send"), busy: model.busy) }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!model.canSubmit).accessibilityIdentifier("personal.reportSend")
                }
            }
            .navigationTitle(tr("personal.report.conversation")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    SheetCloseButton { dismiss() }.disabled(model.busy).accessibilityIdentifier("personal.reportClose")
                }
            }
            .interactiveDismissDisabled(model.busy)
            .task { if model.reportID != nil { await model.refresh() } }
        }
    }
}
