// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Copy the conversation to a project (AS9). Visual upgrade round 2: grouped page, the projects as rows of one card
/// (name, then where it lives), the explanation as the card's footnote. Tapping a row copies at once; the row shows
/// a ring while it works.
struct ConversationCopyView: View {
    @Bindable var model: PersonalWorkspaceModel
    let files: any ProjectFilesServing
    let onClose: () -> Void
    let onCloudCopied: () -> Void
    @State private var targets: [PersonalCopyDestination] = []
    @State private var upgrade = false
    @State private var loading = true
    @State private var choosing: String?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s4) {
                    GroupedSection(footnote: tr("personal.copy.hint")) {
                        if loading {
                            LoadingSlot()
                        } else if targets.isEmpty && !upgrade && error == nil {
                            CardText(text: tr("project.emptyTitle"), font: T.F.lead(), color: T.LD.fgMuted)
                        }
                        ForEach(targets) { target in row(target) }
                    }
                    if upgrade {
                        StatusLine(text: tr("personal.copy.upgrade")).padding(.horizontal, T.Sp.s4)
                    }
                    if let error = MaintenanceState.shared.text(error) {
                        StatusLine(text: error, isError: true, retry: targets.isEmpty ? { attempt += 1 } : nil)
                            .padding(.horizontal, T.Sp.s4)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                .padding(.top, T.Sp.s2)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .animation(T.A.arrive, value: loading)
                .animation(T.A.arrive, value: error)
            }
            .background(T.LD.groupedPage.ignoresSafeArea())
            .disabled(choosing != nil)
            .navigationTitle(tr("personal.copy.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    SheetCloseButton(action: onClose).disabled(choosing != nil).accessibilityIdentifier("personal.copy.close")
                }
            }
            .afterMaintenance(loading || choosing != nil || !targets.isEmpty ? nil : error) { attempt += 1 }
            .task(id: attempt) {
                loading = true; error = nil
                defer { loading = false }
                do { let projects = try await files.projects(); targets = PersonalCopyDestination.targets(projects); upgrade = PersonalCopyDestination.needsUpgrade(projects) }
                catch { self.error = userFacingMessage(for: error) }
            }
        }
    }

    private func row(_ target: PersonalCopyDestination) -> some View {
        Button {
            Task {
                choosing = target.id
                defer { choosing = nil }
                error = nil
                do {
                    if target.desktop != nil { try await model.queueDesktopCopy(target) }
                    else {
                        guard let id = model.conversationID, !model.busy else { return }
                        _ = try await model.service.copyConversation(id, to: target.project)
                        onCloudCopied()
                    }
                    onClose()
                } catch { self.error = target.desktop == nil ? userFacingMessage(for: error) : maintenanceOr(error, "personal.copy.unknown") }
            }
        } label: {
            HStack(spacing: T.Sp.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.project.name).font(T.F.lead()).foregroundStyle(T.LD.fg)
                    Text(target.locationName).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: T.Sp.s3)
                if choosing == target.id { ProgressView().controlSize(.small).tint(T.LD.fgFaint) }
            }
            .padding(.horizontal, T.Sp.s4)
            .padding(.vertical, T.Sp.s3)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .rowSeparator()
        .accessibilityIdentifier(target.desktop == nil ? "projectPicker.project.\(target.project.key)" : "personal.copy.desktop.\(target.desktop!.deviceId).\(target.desktop!.key)")
    }
}
