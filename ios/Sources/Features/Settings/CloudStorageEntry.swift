// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The existing page where this account turns on cloud storage. The entries are shown only while `AppModel.cloudOpening`
/// has an answer.
struct CloudOpeningPage: View {
    let opening: CloudOpening
    @State private var postpaid = PostpaidModel()
    @State private var showRecharge = false

    var body: some View {
        switch opening {
        case .postpaid:
            PostpaidView(model: postpaid, canRepay: true, repay: { showRecharge = true })
                .task { await postpaid.load() }
                .sheet(isPresented: $showRecharge, onDismiss: { Task { await postpaid.load() } }) {
                    RechargeView(onClose: { showRecharge = false })
                }
        case .pro:
            SubscriptionView()
        }
    }
}

extension View {
    /// Presents the page for `opening`, and asks again what the account can do once it closes.
    func cloudOpeningSheet(_ opening: Binding<CloudOpening?>, model: AppModel) -> some View {
        sheet(item: opening, onDismiss: { Task { await model.refreshBackupConsent(promptIfNeeded: false) } }) {
            CloudOpeningPage(opening: $0).environment(model).followsSystemAppearance()
        }
    }
}
