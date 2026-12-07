import StoreKitTest
import XCTest
@testable import IronBoi

/// The purchase flow against MYO.storekit, with no App Store and no dialogs:
/// load the plans, buy one, see workouts unlock, expire it, restore it.
@MainActor
final class SubscriptionStoreTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        session = try SKTestSession(configurationFileNamed: "MYO")
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
    }

    /// iOS 26.0–26.5 simulators driven by `xcodebuild` from the command
    /// line never get the .storekit file into storekitd ("not installed for
    /// development"; Apple says fixed in 26.6). Run these from Xcode there.
    private func requireStoreKitTesting() async throws {
        let probe = try await Product.products(for: MYOProducts.all)
        if probe.isEmpty {
            throw XCTSkip("StoreKit testing unavailable in this simulator run (see comment); run from Xcode or on iOS 26.6+.")
        }
    }

    private func expiredTrialStore() -> SubscriptionStore {
        SubscriptionStore(trial: TrialClock(startedAt: Date().addingTimeInterval(-8 * 86_400)))
    }

    func testLoadsBothPlansYearlyFirst() async throws {
        try await requireStoreKitTesting()
        let store = expiredTrialStore()
        await store.loadProducts()
        XCTAssertEqual(store.plans.map(\.id), [MYOProducts.yearly, MYOProducts.monthly])
        XCTAssertEqual(store.plans.map(\.displayPrice), ["$39.99", "$4.99"])
        XCTAssertEqual(store.plans.first?.product?.subscription?.subscriptionPeriod.unit, .year)
    }

    func testBuyingMonthlyUnlocksWorkouts() async throws {
        try await requireStoreKitTesting()
        let store = expiredTrialStore()
        await store.refreshEntitlements()
        XCTAssertFalse(store.canTrain, "free week over, nothing bought")
        let started = await store.canStartWorkout()
        XCTAssertFalse(started)

        await store.loadProducts()
        let monthly = try XCTUnwrap(store.plans.first { $0.id == MYOProducts.monthly })
        let bought = await store.purchase(monthly, accountId: "firebase-uid-123")
        XCTAssertTrue(bought)
        XCTAssertEqual(store.activeProductID, MYOProducts.monthly)
        XCTAssertTrue(store.canTrain)
        let startsNow = await store.canStartWorkout()
        XCTAssertTrue(startsNow)
    }

    func testExpiredSubscriptionLocksAgain() async throws {
        try await requireStoreKitTesting()
        let store = expiredTrialStore()
        await store.loadProducts()
        let yearly = try XCTUnwrap(store.plans.first { $0.id == MYOProducts.yearly })
        _ = await store.purchase(yearly)
        XCTAssertTrue(store.isSubscribed)

        try session.expireSubscription(productIdentifier: MYOProducts.yearly)
        await store.refreshEntitlements()
        XCTAssertFalse(store.isSubscribed)
        XCTAssertFalse(store.canTrain)
    }

    func testRestoreFindsAPurchaseMadeElsewhere() async throws {
        try await requireStoreKitTesting()
        // Bought outside this store instance (another device, a reinstall).
        try await session.buyProduct(identifier: MYOProducts.yearly)
        let store = expiredTrialStore()
        XCTAssertFalse(store.isSubscribed)
        await store.restore()
        XCTAssertEqual(store.activeProductID, MYOProducts.yearly)
    }

    func testTrialClock() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = TrialClock(startedAt: start)
        XCTAssertEqual(clock.daysLeft(now: start), 7)
        XCTAssertEqual(clock.daysLeft(now: start.addingTimeInterval(6.5 * 86_400)), 1)
        XCTAssertTrue(clock.isActive(now: start.addingTimeInterval(7 * 86_400 - 1)))
        XCTAssertFalse(clock.isActive(now: start.addingTimeInterval(7 * 86_400)))
        XCTAssertEqual(clock.daysLeft(now: start.addingTimeInterval(8 * 86_400)), 0)
        // An active trial opens workouts without any purchase.
        XCTAssertTrue(SubscriptionStore(trial: TrialClock(startedAt: Date())).canTrain)
    }

    func testAccountTokenIsStable() {
        let a = SubscriptionStore.appAccountToken("uid-1")
        XCTAssertEqual(a, SubscriptionStore.appAccountToken("uid-1"))
        XCTAssertNotEqual(a, SubscriptionStore.appAccountToken("uid-2"))
    }
}

