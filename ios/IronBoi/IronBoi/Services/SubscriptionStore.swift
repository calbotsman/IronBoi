import CryptoKit
import Foundation
import Security
import StoreKit

/// MYO Pro: one auto-renewable subscription group, two products.
/// Pricing decided 2026-12-02: 7 days free, then $4.99/month or $39.99/year.
/// The products are created by hand in App Store Connect; their metadata is
/// in docs/launch/app-store-submission.md. `MYO.storekit` mirrors them for
/// local testing.
enum MYOProducts {
    static let monthly = "com.thecombinationrule.ironboi.pro.monthly"
    static let yearly = "com.thecombinationrule.ironboi.pro.yearly"
    /// Yearly first: it's the one the paywall leads with.
    static let all = [yearly, monthly]
}

/// A plan as the paywall shows it: from a StoreKit `Product`, or (DEBUG)
/// sample prices for screenshots and tests where StoreKit can't run.
struct SubscriptionPlan: Identifiable {
    let id: String
    let displayPrice: String
    let price: Decimal
    let format: Decimal.FormatStyle.Currency
    let product: Product?

    var isYearly: Bool { id == MYOProducts.yearly }

    init(_ product: Product) {
        id = product.id
        displayPrice = product.displayPrice
        price = product.price
        format = product.priceFormatStyle
        self.product = product
    }

    #if DEBUG
    init(sampleId id: String, price: Decimal) {
        self.id = id
        format = Decimal.FormatStyle.Currency(code: "USD", locale: Locale(identifier: "en_US"))
        self.price = price
        displayPrice = price.formatted(format)
        product = nil
    }

    static let samples = [
        SubscriptionPlan(sampleId: MYOProducts.yearly, price: Decimal(string: "39.99")!),
        SubscriptionPlan(sampleId: MYOProducts.monthly, price: Decimal(string: "4.99")!),
    ]
    #endif
}

/// The free week. It's MYO's own, not an App Store introductory offer: it
/// needs no card, and it starts the first time this version of the app
/// runs on the device — for a new install that's install day; for someone
/// already on 1.0 it's the day 1.1 lands, not the day they signed up.
///
/// The start date is kept in the Keychain (which outlives a delete and
/// reinstall) and mirrored to UserDefaults.
struct TrialClock {
    static let length: TimeInterval = 7 * 24 * 60 * 60
    static let keychainAccount = "myo.trialStartedAt"
    static let defaultsKey = "myoTrialStartedAt"

    let startedAt: Date

    func endsAt() -> Date { startedAt.addingTimeInterval(Self.length) }
    func isActive(now: Date = Date()) -> Bool { now < endsAt() }

    /// Whole days left, rounded up: 7 on day one, 1 on the last day, 0 after.
    func daysLeft(now: Date = Date()) -> Int {
        let left = endsAt().timeIntervalSince(now)
        guard left > 0 else { return 0 }
        return Int((left / 86_400).rounded(.up))
    }

    /// The stored start, or now (stored) the first time.
    static func loadOrStart(now: Date = Date()) -> TrialClock {
        #if DEBUG
        // MYO_TRIAL_DAYS_LEFT=0: the trial already over (shows the paywall);
        // =3: three days left. Not stored, so the real clock is untouched.
        if let raw = ProcessInfo.processInfo.environment["MYO_TRIAL_DAYS_LEFT"], let days = Double(raw) {
            return TrialClock(startedAt: now.addingTimeInterval(days * 86_400 - length))
        }
        #endif
        if let stored = Keychain.read(account: keychainAccount).flatMap(Double.init) {
            let date = Date(timeIntervalSince1970: stored)
            UserDefaults.standard.set(stored, forKey: defaultsKey)
            return TrialClock(startedAt: date)
        }
        // Keychain unavailable or empty: fall back to the defaults copy.
        let fromDefaults = UserDefaults.standard.double(forKey: defaultsKey)
        let start = fromDefaults > 0 ? Date(timeIntervalSince1970: fromDefaults) : now
        let seconds = start.timeIntervalSince1970
        Keychain.write(String(seconds), account: keychainAccount)
        UserDefaults.standard.set(seconds, forKey: defaultsKey)
        return TrialClock(startedAt: start)
    }
}

/// StoreKit 2: what you've bought, buying, restoring, and the gate on
/// workouts (an active subscription or the free week).
@MainActor
final class SubscriptionStore: ObservableObject {
    static let shared = SubscriptionStore()

    /// Yearly then monthly, once loaded from the App Store.
    @Published private(set) var plans: [SubscriptionPlan] = []
    @Published private(set) var productsFailed = false
    /// The product id you're subscribed to, nil when none.
    @Published private(set) var activeProductID: String?
    /// The current entitlements have been read at least once this launch.
    @Published private(set) var entitlementChecked = false
    /// The product being bought, or "restore".
    @Published private(set) var busy: String?
    @Published var message: String?
    @Published private(set) var trial: TrialClock

    private var updates: Task<Void, Never>?

    init(trial: TrialClock? = nil) {
        self.trial = trial ?? TrialClock.loadOrStart()
    }

    deinit { updates?.cancel() }

    var isSubscribed: Bool { activeProductID != nil }
    var trialActive: Bool { trial.isActive() }
    /// Workouts are open: subscribed, or still in the free week.
    var canTrain: Bool { isSubscribed || trialActive }

    /// Call once at launch: listens for renewals, refunds, Ask to Buy and
    /// purchases made on another device, then reads what you own.
    func start() {
        guard updates == nil else { return }
        updates = Task.detached(priority: .background) { [weak self] in
            for await result in Transaction.updates {
                await self?.handle(result)
            }
        }
        Task {
            await refreshEntitlements()
            await loadProducts()
        }
    }

    /// The gate. Waits for the first entitlement read so a subscriber whose
    /// trial is over isn't shown the paywall while StoreKit answers.
    func canStartWorkout() async -> Bool {
        if canTrain { return true }
        if !entitlementChecked { await refreshEntitlements() }
        return canTrain
    }

    func loadProducts() async {
        #if DEBUG
        if Self.samplePlans { plans = SubscriptionPlan.samples; productsFailed = false; return }
        #endif
        do {
            let loaded = try await Product.products(for: MYOProducts.all)
            plans = MYOProducts.all.compactMap { id in loaded.first { $0.id == id } }.map(SubscriptionPlan.init)
            productsFailed = plans.isEmpty
        } catch {
            productsFailed = true
            print("[store] products failed: \(error)")
        }
    }

    func refreshEntitlements() async {
        var active: String?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  MYOProducts.all.contains(transaction.productID),
                  transaction.revocationDate == nil else { continue }
            if let expires = transaction.expirationDate, expires < Date() { continue }
            // Yearly wins if both somehow show (mid-crossgrade).
            if active == nil || transaction.productID == MYOProducts.yearly { active = transaction.productID }
        }
        #if DEBUG
        if Self.samplePlans, active == nil, let sample = activeProductID { active = sample }
        #endif
        activeProductID = active
        entitlementChecked = true
    }

    /// Buys `product`. True when it went through (not pending, not cancelled).
    @discardableResult
    func purchase(_ plan: SubscriptionPlan, accountId: String? = nil) async -> Bool {
        #if DEBUG
        // MYO_SAMPLE_PLANS: no StoreKit at all; "buying" just unlocks, so the
        // gate and paywall can be walked through on any simulator.
        if plan.product == nil, Self.samplePlans {
            activeProductID = plan.id
            return true
        }
        #endif
        guard busy == nil, let product = plan.product else { return false }
        busy = product.id
        defer { busy = nil }
        message = nil
        var options: Set<Product.PurchaseOption> = []
        if let token = accountId.map(Self.appAccountToken) { options.insert(.appAccountToken(token)) }
        do {
            switch try await product.purchase(options: options) {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    message = "The App Store couldn't verify that purchase. Nothing was unlocked; try Restore."
                    return false
                }
                await transaction.finish()
                await refreshEntitlements()
                return isSubscribed
            case .pending:
                message = "Waiting for approval. MYO unlocks as soon as it's approved."
                return false
            case .userCancelled:
                return false
            @unknown default:
                return false
            }
        } catch {
            message = "Couldn't complete the purchase: \(error.localizedDescription)"
            return false
        }
    }

    /// Restore Purchases: asks the App Store for a fresh copy of what this
    /// Apple ID owns (it may ask you to sign in), then re-reads it.
    func restore() async {
        guard busy == nil else { return }
        busy = "restore"
        defer { busy = nil }
        message = nil
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return
        } catch {
            message = "Couldn't reach the App Store: \(error.localizedDescription)"
            return
        }
        await refreshEntitlements()
        message = isSubscribed ? "Restored. Welcome back." : "No MYO subscription found on this Apple ID."
    }

    private func handle(_ result: VerificationResult<Transaction>) async {
        if case .verified(let transaction) = result { await transaction.finish() }
        await refreshEntitlements()
    }

    /// The Firebase uid as a stable UUID, attached to purchases so a server
    /// can later tie App Store notifications to the account.
    nonisolated static func appAccountToken(_ accountId: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(accountId.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5-style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    #if DEBUG
    /// MYO_SAMPLE_PLANS=1: sample prices and a pretend purchase, for
    /// screenshots and simulator runs where StoreKit can't answer (no App
    /// Store Connect products yet, or a run not started from Xcode).
    static let samplePlans = ProcessInfo.processInfo.environment["MYO_SAMPLE_PLANS"] == "1"

    /// Tests only: a fresh clock without touching the stored one.
    func setTrialForTesting(_ clock: TrialClock) { trial = clock }
    /// Tests and screenshots only: sample plans where StoreKit can't run.
    func setPlansForTesting(_ plans: [SubscriptionPlan]) { self.plans = plans; productsFailed = false }
    #endif
}

/// A generic-password Keychain item, this device only.
enum Keychain {
    private static let service = "com.thecombinationrule.ironboi"

    static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
