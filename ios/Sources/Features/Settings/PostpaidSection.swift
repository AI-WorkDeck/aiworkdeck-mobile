// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// 设置页里的一行：名称 + 一个词的状态，点进去才是授信、费率与条款。
/// 大多数人从没开通过后付费，不该在设置首屏读一整段扣费条款。
struct PostpaidSection: View {
    let canRepay: Bool
    let repay: () -> Void
    @State private var model = PostpaidModel()
    @State private var open = false

    var body: some View {
        NavRow(title: tr("postpaid.title"), value: status, valueColor: statusColor) { open = true }
            .accessibilityIdentifier("settings.postpaid")
            .task { await model.load() }
            .afterMaintenance(model.busy ? nil : model.error) { await model.load() }
            .sheet(isPresented: $open, onDismiss: { Task { await model.load() } }) {
                PostpaidView(model: model, canRepay: canRepay, repay: { open = false; repay() })
            }
    }

    private var status: String? {
        if model.error != nil { return "—" }
        guard let state = model.state else { return nil }
        let b = state.billing
        if b.debtCents > 0 { return PostpaidModel.amount(b.debtCents, b.cashCurrency) }
        guard b.accepted else { return tr("postpaid.status.off") }
        return state.cloudAccess.canUse ? tr("postpaid.status.on") : tr("postpaid.status.restricted")
    }

    private var statusColor: Color {
        guard let b = model.state?.billing else { return T.LD.fgMuted }
        return b.debtCents > 0 || (b.accepted && model.state?.cloudAccess.canUse == false) ? T.LD.danger : T.LD.fgMuted
    }
}

@MainActor @Observable
final class PostpaidModel {
    var state: PostpaidState?
    var busy = false
    var error: String?
    private let accountSession = SessionStore.current
    private let accountBase = Backend.baseURL

#if DEBUG
    /// Synthetic state for screenshots: accepted, a small debt, both rates. Never reaches a server.
    static let seed: PostpaidState? = try? JSONDecoder().decode(PostpaidState.self, from: Data("""
    {"billing":{"policyVersion":"2026-11-04","accepted":true,"acceptEnabled":true,"unit":"credit_cent","cashCurrency":"CNY",
    "creditLimitCents":14900,"debtCents":1280,"reservedCreditCents":0,"availableCreditCents":13620,
    "remindAt":"2026-12-21T00:00:00Z","cleanupAt":"2026-12-23T00:00:00Z",
    "storagePrice":{"cashCentsPerGiBMonth":20,"cashCurrency":"CNY","periodSeconds":2592000,"gibBytes":1073741824},
    "egressPrice":{"cashCentsPerGiB":60,"cashCurrency":"CNY","gibBytes":1073741824}},
    "cloudAccess":{"canUse":true,"canWrite":true,"canRead":true,"reason":"ready","epoch":1,"includedStorageBytes":0,
    "cleanupEligible":false,"notificationStatus":"none","frozen":false,"cleanupState":"none"}}
    """.utf8))
#endif

    static func amount(_ cents: Int64, _ currency: String) -> String {
        (Decimal(cents) / 100).formatted(.currency(code: currency))
    }

    func load(accept: Bool = false, resume: Bool = false) async {
#if DEBUG
        // UI-test seeds have no session: the row shows no status instead of a failed one,
        // or, with -AWDPostpaidSeed, a made-up account with a small debt (pictures of the detail only).
        if WorkspaceUITestSeed.isOn {
            if ProcessInfo.processInfo.arguments.contains("-AWDPostpaidSeed") { state = Self.seed }
            return
        }
#endif
        guard !busy, accountSession == SessionStore.current, accountBase == Backend.baseURL else { return }
        busy = true; error = nil
        do {
            // Asked first: under maintenance nothing may be paused, because the resume that undoes it is refused.
            if resume { _ = try await API.shared.cloudBillingState() }
            guard accountSession == SessionStore.current, accountBase == Backend.baseURL else { throw APIError(message: tr("files.error.closed")) }
            if resume { await CloudEpoch.shared.invalidate(); try await UploadQueue.shared.pauseCloudUploads() }
            guard accountSession == SessionStore.current, accountBase == Backend.baseURL else { throw APIError(message: tr("files.error.closed")) }
            state = try await API.shared.cloudBillingState(policyVersion: (accept || (resume && state?.cloudAccess.frozen == true)) ? state?.billing.policyVersion : nil, resume: resume)
            if accept || resume {
                if let accountSession { try await CloudEpoch.shared.reconnect(base: accountBase, token: accountSession) }
            }
        }
        catch { self.error = maintenanceOr(error, "balance.unavailable") }
        busy = false
    }
}

/// 后付费详情：数字一行一项（名称左、值右）放在一张卡里，费率与条款是卡下的脚注，动作按钮只在能做时出现。
/// Visual upgrade round 2: grouped page, rows from the kit, one primary action pinned at the bottom. Every billing
/// figure, condition and notice is as before; only the presentation changed.
struct PostpaidView: View {
    @Environment(\.dismiss) private var dismiss
    let model: PostpaidModel
    let canRepay: Bool
    let repay: () -> Void
    @State private var confirm = false
    @State private var confirmResume = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    if let state = model.state {
                        let b = state.billing
                        let money = { (c: Int64) in PostpaidModel.amount(c, b.cashCurrency) }
                        if state.cloudAccess.cleanupState == "complete" { StatusLine(text: tr("postpaid.cleared"), isError: true).padding(.horizontal, T.Sp.s4) }
                        else if b.accepted && !state.cloudAccess.canUse { StatusLine(text: tr("postpaid.restricted"), isError: true).padding(.horizontal, T.Sp.s4) }

                        GroupedSection {
                            ValueRow(title: tr("postpaid.limit"), value: money(b.creditLimitCents))
                            ValueRow(title: tr("postpaid.available"), value: money(b.availableCreditCents))
                            RowLabel(title: tr("postpaid.debt"), value: money(b.debtCents), valueColor: b.debtCents > 0 ? T.LD.danger : T.LD.fgMuted)
                                .rowSeparator().accessibilityElement(children: .combine)
                            if let value = PersonalDates.display(b.remindAt) { ValueRow(title: tr("postpaid.remind"), value: value) }
                            if let value = PersonalDates.display(b.cleanupAt) { ValueRow(title: tr("postpaid.cleanup"), value: value) }
                        }
                        // Rates, then the terms: the same words as before, as the group's footnote.
                        VStack(alignment: .leading, spacing: T.Sp.s2) {
                            Text(tr("postpaid.storageRate", ["amount": PostpaidModel.amount(b.storagePrice.cashCentsPerGiBMonth, b.storagePrice.cashCurrency)]))
                            if let egress = b.egressPrice {
                                Text(tr("postpaid.egressRate", ["amount": PostpaidModel.amount(egress.cashCentsPerGiB, egress.cashCurrency)]))
                            }
                            Text(tr("postpaid.notice")).foregroundStyle(T.LD.fgFaint).padding(.top, T.Sp.s1)
                            if !canRepay { Text(tr("postpaid.channelUnavailable")).foregroundStyle(T.LD.fgFaint) }
                        }
                        .font(T.F.small())
                        .monospacedDigit()
                        .foregroundStyle(T.LD.fgMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, T.Sp.s4)
                        .padding(.top, T.Sp.s2 - T.Sp.s6)
                    } else if model.busy {
                        GroupCard { LoadingSlot() }
                    }
                    if let error = MaintenanceState.shared.text(model.error) {
                        StatusLine(text: error, isError: true, retry: { Task { await model.load() } })
                            .disabled(model.busy)
                            .padding(.horizontal, T.Sp.s4)
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                .padding(.top, T.Sp.s2)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(T.LD.groupedPage.ignoresSafeArea())
            .pinnedActions(on: T.LD.groupedPage) { actions }
            .sheetTopBar(tr("postpaid.title"), closeID: "postpaid.close") { dismiss() }
            .alert(tr("postpaid.accept"), isPresented: $confirm) {
                Button(tr("common.cancel"), role: .cancel) {}
                Button(tr("postpaid.accept")) { Task { await model.load(accept: true) } }
            } message: { Text(tr("postpaid.notice")) }
            .alert(tr("postpaid.resume"), isPresented: $confirmResume) {
                Button(tr("common.cancel"), role: .cancel) {}
                Button(tr("postpaid.resume")) { Task { await model.load(resume: true) } }
            } message: { Text(tr("postpaid.resumeNotice")) }
        }
    }

    /// Repay is the primary when there is debt; accepting is the primary otherwise (secondary when both apply);
    /// restoring the cloud connection is a text button. Same conditions as before.
    @ViewBuilder private var actions: some View {
        if let state = model.state {
            let b = state.billing
            let canPay = canRepay && b.debtCents > 0
            let canAccept = canRepay && !b.accepted && b.acceptEnabled && b.egressPrice != nil
            VStack(spacing: T.Sp.s2) {
                if canPay {
                    Button(tr("postpaid.repay"), action: repay).buttonStyle(PrimaryButtonStyle())
                        .accessibilityIdentifier("postpaid.repay")
                }
                if canAccept {
                    Group {
                        if canPay { Button(tr("postpaid.accept")) { confirm = true }.buttonStyle(SecondaryButtonStyle()) }
                        else { Button(tr("postpaid.accept")) { confirm = true }.buttonStyle(PrimaryButtonStyle()) }
                    }
                    .accessibilityIdentifier("postpaid.accept")
                }
                if b.accepted && (state.cloudAccess.frozen != true || b.debtCents == 0) {
                    Button { confirmResume = true } label: { RingLabel(title: tr("postpaid.resume"), busy: model.busy) }
                        .buttonStyle(TextButtonStyle())
                        .accessibilityIdentifier("postpaid.resume")
                }
            }
            .disabled(model.busy)
        }
    }
}
