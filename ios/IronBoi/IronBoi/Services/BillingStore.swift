import Foundation
import StoreKit

/// What the backend says this account may use: the free week, then the
/// subscription (functions/src/billing/entitlement.ts).
struct EntitlementModel: Decodable, Equatable {
    /// trial | subscribed | expired
    let state: String
    /// False while the paywall is switched off on the server.
    let enforced: Bool
    let trialEndsAt: String
    let trialDaysLeft: Int
    let expiresAt: String?
    let productId: String?

    var isSubscribed: Bool { state == "subscribed" }
    var isTrial: Bool { state == "trial" }
    /// The free week is over and nothing has been bought: the paywall shows.
    var blocksApp: Bool { enforced && state == "expired" }
}

struct EntitlementResponse: Decodable {
    let entitlement: EntitlementModel
}

/// The App Store side of the subscription: the two products, buying,
/// restoring, and telling the backend what the phone holds. The backend
/// decides access; this never unlocks anything by itself.
@MainActor
final class BillingStore: ObservableObject {
    static let shared = BillingStore()

    /// False while MYO ships free: hides the plans row in Settings and the
    /// "free for 7 days" line at sign-up. Turn on together with the server's
    /// MYO_BILLING_ENFORCED, in the update that submits the subscriptions,
    /// once the developer account belongs to the LLC.
    static let sellingEnabled = false

    static let monthlyId = "com.thecombinationrule.ironboi.sub.monthly"
    static let yearlyId = "com.thecombinationrule.ironboi.sub.yearly"
    static let productIds = [yearlyId, monthlyId]

    /// Yearly first.
    @Published private(set) var products: [Product] = []
    @Published private(set) var loadingProducts = false
    @Published private(set) var isBusy = false
    @Published var message: String?

    private var updates: Task<Void, Never>?
    private weak var appModel: AppModel?

    /// Once per launch: renewals, refunds and purchases approved elsewhere
    /// (Ask to Buy, another device) arrive here.
    func start(_ appModel: AppModel) {
        self.appModel = appModel
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await update in Transaction.updates {
                var revoked: String?
                if case .verified(let transaction) = update {
                    await transaction.finish()
                    // A refund: it has left the current entitlements, so
                    // this is the only time the backend can be shown it.
                    if transaction.revocationDate != nil, Self.productIds.contains(transaction.productID) {
                        revoked = update.jwsRepresentation
                    }
                }
                await self?.refresh(also: revoked)
            }
        }
    }

    /// Sends the phone's current App Store entitlements to the backend and
    /// takes back what the account may use. With nothing bought it just
    /// reads the free-week state.
    func refresh(also extra: String? = nil) async {
        guard let appModel, appModel.user != nil else { return }
        var signed: [String] = extra.map { [$0] } ?? []
        for await entitlement in Transaction.currentEntitlements {
            guard Self.productIds.contains(entitlement.unsafePayloadValue.productID) else { continue }
            signed.append(entitlement.jwsRepresentation)
        }
        await appModel.refreshEntitlement(signedTransactions: signed)
    }

    /// The paywall opened: an old result (or another account's) isn't news.
    func clearMessage() { message = nil }

    func loadProducts() async {
        guard products.isEmpty, !loadingProducts else { return }
        loadingProducts = true
        defer { loadingProducts = false }
        do {
            let loaded = try await Product.products(for: Self.productIds)
            products = loaded.sorted { Self.productIds.firstIndex(of: $0.id) ?? 9 < Self.productIds.firstIndex(of: $1.id) ?? 9 }
        } catch {
            // The paywall says "Plans didn't load" and offers Try again.
        }
    }

    func purchase(_ product: Product) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        do {
            switch try await product.purchase() {
            case .success(let result):
                if case .verified(let transaction) = result { await transaction.finish() }
                await refresh()
                if appModel?.entitlement?.isSubscribed != true {
                    message = "The purchase went through, but MYO couldn't confirm it yet. Tap Restore purchases in a moment."
                }
            case .pending:
                message = "Waiting for approval. MYO unlocks as soon as it's approved."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            message = "The purchase didn't go through. You haven't been charged."
        }
    }

    func restore() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        // Asks the App Store afresh (may ask for the Apple Account password).
        try? await AppStore.sync()
        await refresh()
        if appModel?.entitlement?.isSubscribed != true {
            message = "No active MYO subscription found on this Apple Account."
        }
    }
}

private extension VerificationResult where SignedType == Transaction {
    /// Only to read the product id for filtering; the backend does the real
    /// signature check on the JWS.
    var unsafePayloadValue: Transaction {
        switch self {
        case .verified(let transaction), .unverified(let transaction, _): return transaction
        }
    }
}
