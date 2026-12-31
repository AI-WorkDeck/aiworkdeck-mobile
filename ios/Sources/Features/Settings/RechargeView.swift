import StoreKit
import SwiftUI

/// 充值页 —— App Store 内购（dev-board#426）。
///
/// 五步流程与判定条件的唯一来源是 `docs/specs/2026-09-13-ios-iap-and-four-end-alignment-plan.md` §1：
/// 幂等键先落盘 → 建单拿 appAccountToken → `Product.purchase` → confirm 回 paid → **这时才 finish**。
///
/// 档位只能来自品牌的价格表（pricing.json 的 appstore 段 → `ContractProducts.appstore`），
/// **价格一律用 StoreKit 的 `displayPrice`**：苹果按买家 storefront 定价与本地化，页面里手抄
/// 一份「¥50」在别的地区就是错的，而 amountCents 只是站点币种面值，用于与官网权威表对账。
struct RechargeView: View {
    var onClose: () -> Void

    /// 契约档位 ∩ StoreKit 商品。
    private struct Tier: Identifiable {
        let productId: String
        let amountCents: Int
        let product: Product
        var id: String { productId }
    }

    @State private var tiers: [Tier] = []
    @State private var loading = true
    /// 商品取不回来（离线、沙盒未登录、Paid Applications 协议没签）：页面只剩一句说明，
    /// 不画空档位列表，也不假装还在加载。
    @State private var storeUnavailable = false
    @State private var busy = false
    @State private var buying = false
    @State private var restoring = false
    /// The amount the primary button buys; the smallest one until the user picks another.
    @State private var selectedID: String?
    @State private var hint = ""
    @State private var hintIsError = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    // The amounts as rows of one card with a check on the chosen one (visual upgrade round 2).
                    GroupedSection(label: tr("recharge.pick"), footnote: tr("recharge.desc")) {
                        if loading {
                            LoadingSlot()
                                .accessibilityLabel(tr("recharge.ios.priceLoading"))
                        } else if storeUnavailable || tiers.isEmpty {
                            CardText(text: tr("recharge.ios.storeUnavailable"), font: T.F.lead(), color: T.LD.fg)
                        } else {
                            ForEach(tiers) { tier in
                                // 展示价一律来自 StoreKit：本地化、含税口径都由苹果给，我们不复算
                                SelectRow(title: tr("recharge.tier", ["amount": tier.product.displayPrice]),
                                          selected: selectedID == tier.id) { selectedID = tier.id }
                                    .disabled(busy)
                                    .accessibilityIdentifier("recharge.tier.\(tier.id)")
                            }
                        }
                    }
                    // 钱已经付了但没入账的交易（进程被杀、confirm 失败）留在 Transaction.unfinished 里。
                    // 启动时自动重放一次，这一行是用户手上的那根绳子。
                    GroupedSection {
                        ActionRow(title: tr("recharge.ios.restore"), busy: restoring) { Task { await restore() } }
                            .disabled(busy)
                            .accessibilityIdentifier("recharge.restore")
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
                        .accessibilityIdentifier("recharge.result")
                        .transition(.opacity)
                }
                if !tiers.isEmpty {
                    Button { if let tier = selectedTier { Task { await buy(tier) } } } label: {
                        BusyLabel(title: tr("recharge.entry"), busy: buying)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy || selectedTier == nil)
                    .accessibilityIdentifier("recharge.buy")
                }
            }
            .animation(T.A.arrive, value: hint)
            .sheetTopBar(tr("recharge.title"), closeID: "recharge.close", onClose: onClose)
            .task { await loadTiers() }
        }
    }

    private var selectedTier: Tier? { tiers.first { $0.id == selectedID } }

    // MARK: 行为

    private func loadTiers() async {
        let wanted = ContractProducts.appstore
        guard let products = try? await Product.products(for: wanted.map(\.productId)) else {
            loading = false
            storeUnavailable = true
            return
        }
        let byId = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0) })
        let usable = RechargeTiers.intersect(contract: wanted, storeProductIds: products.map(\.id))
        tiers = usable.compactMap { p in
            byId[p.productId].map { Tier(productId: p.productId, amountCents: p.amountCents, product: $0) }
        }
        selectedID = selectedID ?? tiers.first?.id
        loading = false
        storeUnavailable = tiers.isEmpty
    }

    private func buy(_ tier: Tier) async {
        guard !busy else { return }
        busy = true; buying = true; hint = ""; hintIsError = false
        defer { busy = false; buying = false }
        do {
            try await purchase(tier, retryOnKeyConflict: true)
        } catch let e as API.BillingError {
            // 服务端 message 经 LangText 已是可读话术，原样展示；不按措辞分支
            fail(e.message)
        } catch {
            fail(maintenanceOr(error, "recharge.failed"))
        }
    }

    private func purchase(_ tier: Tier, retryOnKeyConflict: Bool) async throws {
        let key = IAP.takeIdempotencyKey(productId: tier.productId)
        let order: API.RechargeOrder
        do {
            order = try await API.shared.billingRecharge(channel: "appstore", productId: tier.productId,
                                                         amountCents: tier.amountCents, idempotencyKey: key)
        } catch let e as API.BillingError {
            // 这把键上已经有一笔付过的单（ALREADY_PAID）、或同一把键换了金额（IDEMPOTENCY_CONFLICT）：
            // 换新键重来一次，**只重来一次**，避免打转
            if retryOnKeyConflict, e.kind == .alreadyPaid || e.kind == .idempotencyConflict {
                IAP.clearIdempotencyKey()
                return try await purchase(tier, retryOnKeyConflict: false)
            }
            throw e
        }
        // appAccountToken 是这笔单与 StoreKit 交易之间唯一的挂钩，拿不到就别扣钱
        guard order.present == "native",
              let token = order.appAccountToken.flatMap({ UUID(uuidString: $0) }) else {
            throw API.BillingError(message: tr("recharge.failed"), kind: nil, outTradeNo: nil)
        }

        hint = tr("recharge.ios.pending")
        let result = try await tier.product.purchase(options: [.appAccountToken(token)])
        switch result {
        case .success(let verification):
            guard case .verified(let tx) = verification else {
                // StoreKit 自己都不认这份签名，送去服务端也只会被 REJECTED
                fail(tr("recharge.failed"))
                return
            }
            if await IAP.confirm(tx, jws: verification.jwsRepresentation, outTradeNo: order.outTradeNo) {
                IAP.clearIdempotencyKey()
                hint = tr("recharge.success")
            } else {
                // 没确认成功就**没有 finish**：交易留在 Transaction.unfinished 里等下次重放
                hint = tr("recharge.pendingLong")
            }
        case .userCancelled:
            // 取消不清幂等键：同一档再点一次要复用同一把键，不能变成两笔单
            hint = tr("recharge.cancelled")
        case .pending:
            // Ask to Buy 等家长批准：批准后 Transaction.updates 会补发，那条路自己会去 confirm
            hint = tr("recharge.pendingLong")
        @unknown default:
            fail(tr("recharge.failed"))
        }
    }

    /// A purchase that did not go through: the line above the button turns to the danger colour.
    private func fail(_ message: String) { hint = message; hintIsError = true }

    private func restore() async {
        guard !busy else { return }
        busy = true; restoring = true; hintIsError = false
        defer { busy = false; restoring = false }
        hint = tr("recharge.ios.pending")
        let landed = await IAP.replayUnfinished()
        hint = landed > 0 ? tr("recharge.success") : tr("recharge.ios.restoreNone")
    }
}
