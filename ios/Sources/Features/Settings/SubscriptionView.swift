// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import StoreKit
import SwiftUI

/// 订阅页：价格是主角，一个主按钮钉在底部；恢复、管理、条款、隐私是同一组里的行（视觉升级第二轮）。
/// 名称与权益说明直接用 App Store 商品的本地化 displayName / description，
/// 改权益只改 App Store Connect，不用发版。
struct SubscriptionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var product: Product?
    @State private var introOffer: Product.SubscriptionOffer?
    @State private var closed = false
    /// App Store region when sales are open but StoreKit returned no product (e.g. not sold in that storefront).
    @State private var missingRegion: String?
    @State private var loading = true
    @State private var busy = false
    @State private var hint = ""
    @State private var hintIsError = false
    @State private var buying = false
    @State private var restoring = false
    @State private var manage = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    GroupedSection {
                        if loading {
                            LoadingSlot()
                        } else if let product {
                            plan(product)
                        } else {
                            CardText(text: MaintenanceState.shared.line ?? (closed ? tr("subscription.store.closed")
                                     : missingRegion.map { tr("subscription.store.regionUnavailable", ["region": $0]) }
                                     ?? tr("recharge.ios.storeUnavailable")), font: T.F.lead(), color: T.LD.fg)
                                .accessibilityIdentifier("subscription.unavailable")
                        }
                    }
                    // Restore and manage, then the two documents the store requires: one card of rows.
                    GroupedSection {
                        ActionRow(title: tr("subscription.store.restore"), busy: restoring) { Task { await restore() } }
                            .disabled(busy)
                            .accessibilityIdentifier("subscription.restore")
                        NavRow(title: tr("subscription.store.manage")) { manage = true }
                            .disabled(busy)
                        NavRow(title: tr("subscription.store.terms")) { openURL(URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!) }
                        NavRow(title: tr("privacy.policy")) { openURL(AccountRegion.current.privacyURL) }
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                .padding(.top, T.Sp.s2)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .animation(T.A.arrive, value: loading)
            }
            .background(T.LD.groupedPage.ignoresSafeArea())
            .pinnedActions(on: T.LD.groupedPage) {
                if let hint = MaintenanceState.shared.text(hint), !hint.isEmpty {
                    Text(hint).font(T.F.small()).foregroundStyle(hintIsError && !Maintenance.shared.isLine(hint) ? T.LD.danger : T.LD.fgMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, T.Sp.s2)
                        .accessibilityIdentifier("subscription.result")
                        .transition(.opacity)
                }
                if let product {
                    // The store's renewal terms (required wording) stand right at the button, never scrolled away.
                    Text(tr("subscription.store.renewal")).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, T.Sp.s2)
                        .accessibilityIdentifier("subscription.renewal")
                    Button { Task { await buy(product) } } label: {
                        BusyLabel(title: tr("subscription.store.buy", ["price": introOffer?.displayPrice ?? product.displayPrice]), busy: buying)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
                    .accessibilityIdentifier("subscription.buy")
                }
            }
            .animation(T.A.arrive, value: hint)
            .sheetTopBar(tr("subscription.store.title"), closeID: "subscription.close") { dismiss() }
            .manageSubscriptionsSheet(isPresented: $manage)
            // Read again when maintenance is over; a plan already on screen stays.
            .task(id: MaintenanceState.shared.line == nil) {
                guard product == nil else { return }
                loading = true
                defer { loading = false }
                guard let capability = try? await API.shared.subscriptionCapability() else { return }
                // 服务端没开售：说「暂未开放」，不要甩锅给 App Store
                guard capability.available, IAP.isSubscription(productId: capability.productId) else { closed = true; return }
                guard var products = try? await Product.products(for: ContractProducts.appstoreSubscriptions.map(\.productId)) else { return }
#if DEBUG
                if SubscriptionUITestSeed.missingProduct { products = [] }
#endif
                product = products.first(where: { $0.id == capability.productId && $0.type == .autoRenewable && $0.subscription?.subscriptionPeriod.value == 1 && $0.subscription?.subscriptionPeriod.unit == .month })
                if let sub = product?.subscription, await sub.isEligibleForIntroOffer {
                    introOffer = sub.introductoryOffer
                } else {
                    introOffer = nil
                }
                // StoreKit answered but has nothing to sell here: say which App Store region, not "unavailable".
                if product == nil { missingRegion = await Storefront.current?.countryCode }
            }
        }
    }

    /// The plan: its name, the price as the one large number (with what follows an introductory offer
    /// in one line), and the store's own description of what it includes.
    private func plan(_ product: Product) -> some View {
            VStack(alignment: .leading, spacing: T.Sp.s2) {
                Text(product.displayName).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                if let introOffer, introOffer.paymentMode == .payAsYouGo {
                    Text(tr("subscription.store.price", ["price": introOffer.displayPrice]))
                        .font(T.F.figure()).foregroundStyle(T.LD.fg)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(tr("subscription.store.intro", ["months": String(introOffer.periodCount), "price": introOffer.displayPrice,
                                                         "standard": product.displayPrice]))
                        .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(tr("subscription.store.price", ["price": product.displayPrice]))
                        .font(T.F.figure()).foregroundStyle(T.LD.fg)
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                Text(product.description)
                    .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, T.Sp.s1)
            }
            .padding(T.Sp.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    @MainActor private func buy(_ product: Product) async {
        guard !busy else { return }
        busy = true; buying = true; hint = ""; hintIsError = false
        defer { busy = false; buying = false }
        let session = SessionStore.current
        do {
            let purchase = try await API.shared.prepareSubscription()
            guard session != nil, SessionStore.current == session, purchase.productId == product.id else {
                fail(tr("recharge.failed")); return
            }
            switch try await product.purchase(options: [.appAccountToken(purchase.appAccountToken)]) {
            case .success(let result):
                hint = await IAP.confirm(result, outTradeNo: nil) ? tr("common.ok") : tr("recharge.ios.pending")
            case .pending: hint = tr("recharge.ios.pending")
            case .userCancelled: break
            @unknown default: fail(tr("recharge.failed"))
            }
        } catch let error as API.BillingError { fail(error.message) }
        catch {
#if DEBUG
            if SubscriptionUITestSeed.isOn {
                let failure = error as NSError
                print("Subscription fixture purchase failed: \(failure.domain) / \(failure.code)")
            }
#endif
            fail(maintenanceOr(error, "recharge.failed"))
        }
    }

    /// A purchase or restore that did not go through: the line under the price turns to the danger colour.
    private func fail(_ message: String) { hint = message; hintIsError = true }

    @MainActor private func restore() async {
        guard !busy else { return }
        busy = true; restoring = true; hint = ""; hintIsError = false
        defer { busy = false; restoring = false }
        do {
            hint = try await IAP.restoreSubscriptions() > 0 ? tr("common.ok") : tr("recharge.ios.restoreNone")
        } catch let error as API.BillingError { fail(error.message) }
        catch { fail(maintenanceOr(error, "recharge.failed")) }
    }
}
