import SwiftUI

/// Cloud file backup consent: first run (cannot be closed undecided) and from Settings.
/// Visual upgrade round 2: a page with the title, the unchanged consent text and one primary action pinned at the bottom.
struct BackupConsentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    /// Which answer is being saved, so only that button shows the ring.
    @State private var saving: Bool?
    @State private var confirmDisable = false
    @State private var showSubscription = false

    private var closable: Bool { model.backupConsent?.decided != false || model.backupError != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s5) {
                    PageHeading(text: tr("backup.title"))
                    Text(tr("backup.message"))
                        .font(T.F.body()).foregroundStyle(T.LD.fg)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let consent = model.backupConsent, !consent.canWriteCloud {
                        let notice = cloudNoticeKey("backup.subscriptionRequired", access: consent.cloudAccess, billing: consent.billing, entry: model.postpaidEntry)
                        StatusLine(text: tr(notice), isError: notice == "postpaid.restricted")
                    }
                    if model.backupError != nil {
                        if let error = MaintenanceState.shared.text(model.backupError) {
                            StatusLine(text: error, isError: true, retry: { Task { await model.refreshBackupConsent(promptIfNeeded: false) } })
                                .disabled(busy)
                                .transition(.opacity)
                        }
                    } else if model.backupConsent == nil {
                        LoadingSlot()
                    }
                }
                .padding(.horizontal, T.Sp.s5)
                .padding(.top, closable ? T.Sp.s2 : T.Sp.s6)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(T.A.arrive, value: model.backupError)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(T.LD.page.ignoresSafeArea())
            .pinnedActions(on: T.LD.page) { actions }
            .toolbar {
                if closable {
                    ToolbarItem(placement: .topBarLeading) {
                        SheetCloseButton { dismiss() }.disabled(busy).accessibilityIdentifier("backup.close")
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .alert(tr("backup.disable"), isPresented: $confirmDisable) {
                Button(tr("common.cancel"), role: .cancel) {}
                Button(tr("backup.disable"), role: .destructive) { save(false) }
            } message: { Text(tr("backup.disableMessage")) }
            .sheet(isPresented: $showSubscription, onDismiss: { Task { await model.refreshBackupConsent(promptIfNeeded: false) } }) { SubscriptionView() }
        }
        .interactiveDismissDisabled(busy || (model.backupConsent?.decided == false && model.backupError == nil))
        .task { await model.refreshBackupConsent(promptIfNeeded: false) }
    }

    /// One primary action as the state decides (enable, or subscribe when backup cannot be written); turning off is a
    /// quiet destructive button; "Not now" is a text button under the primary.
    @ViewBuilder private var actions: some View {
        if let consent = model.backupConsent {
            if !consent.canWriteCloud && offersPro(access: consent.cloudAccess, entry: model.postpaidEntry) {
                Button(tr("subscription.store.title")) { showSubscription = true }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
                    .accessibilityIdentifier("backup.subscribe")
            } else if !consent.enabled && consent.canWriteCloud {
                Button { save(true) } label: { BusyLabel(title: tr("backup.enable"), busy: saving == true) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
                    .accessibilityIdentifier("backup.enable")
            }
            if consent.enabled {
                Button { confirmDisable = true } label: { RingLabel(title: tr("backup.disable"), busy: saving == false, tint: T.LD.danger) }
                    .buttonStyle(DestructiveButtonStyle())
                    .disabled(busy)
                    .accessibilityIdentifier("backup.disable")
            }
            if !consent.decided {
                Button { save(false) } label: { RingLabel(title: tr("backup.decline"), busy: saving == false) }
                .buttonStyle(TextButtonStyle())
                .disabled(busy)
                .accessibilityIdentifier("backup.decline")
            }
        }
    }

    private func save(_ enabled: Bool) {
        busy = true; saving = enabled
        Task {
            if await model.setBackupConsent(enabled: enabled) { dismiss() }
            busy = false; saving = nil
        }
    }
}
