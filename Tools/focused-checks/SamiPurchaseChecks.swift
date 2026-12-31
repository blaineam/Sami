import XCTest
import StoreKit
import MillerSuite
@testable import Sami

/// Every purchase the paywall sells, bought and restored through the paywall's own store against a local StoreKit file.
/// Not part of the test target: copied into it for a focused check in the QA guest, with `TEST_RUNNER_SUITE_STOREKIT`.
/// Suite and Ultimate plans can be bought here but their unlock cannot: a local purchase is not signed by Apple, so that
/// half is covered by the MillerSuite package tests.
final class SamiPurchaseChecks: XCTestCase {
    @MainActor
    func testEveryPurchaseUnlocksAndRestores() async throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["SUITE_STOREKIT"], "SUITE_STOREKIT not set")
        let session = try LocalStoreKit(path: path)
        let lifetime = SamiSuiteConfig.lifetimeProductID
        let own = [lifetime] + SamiSuiteConfig.ownSubscriptionIDs
        let bundles = ["suite.monthly", "suite.yearly", "ultimate.monthly", "ultimate.yearly", "ultimate.lifetime"].map { "com.blainemiller.Sami.suite." + $0 }
        func store() -> PaywallStore {
            let model = SuitePaywallModel(bundleID: SamiSuiteConfig.bundleID, family: .utility, lifetimeProductID: lifetime,
                                          ownSubscriptionIDs: SamiSuiteConfig.ownSubscriptionIDs, ownName: "Sami")
            return PaywallStore(model: model, lifetimeID: lifetime) { await SamiSuite.shared.paywallOwnership() }
        }
        for id in own + bundles {
            session.clear()
            var unlocked = await SamiOwnEntitlement().hasOwnEntitlement()
            XCTAssertFalse(unlocked, "nothing bought yet, before " + id)
            let paywall = store()
            await paywall.load()
            XCTAssertEqual(Set(paywall.offers.map(\.id)), Set(own + bundles), "every purchase is for sale")
            XCTAssertEqual(paywall.offers.filter(\.owned).map(\.id), [], "nothing is shown as owned before " + id)
            let outcome = await paywall.buy(id)
            XCTAssertEqual(outcome, .bought, id + " " + (paywall.message ?? ""))
            XCTAssertEqual(paywall.offers.first { $0.id == id }?.owned, true, id + " is owned after buying")
            unlocked = await SamiOwnEntitlement().hasOwnEntitlement()
            XCTAssertEqual(unlocked, own.contains(id), id + " unlocks the app")
            // A fresh paywall, as after a reinstall, finds it again.
            let again = store()
            await again.restore()
            await again.load()
            XCTAssertEqual(again.offers.first { $0.id == id }?.owned, true, id + " comes back with Restore")
            unlocked = await SamiOwnEntitlement().hasOwnEntitlement()
            XCTAssertEqual(unlocked, own.contains(id), id + " still unlocks after Restore")
        }
        session.clear()
    }
}

/// Run on its own, before the purchase checks: on a simulator that has never run a StoreKit test, the first process gets
/// its products but `Product.purchase()` can hang there. This one opens the local store and buys nothing.
final class SamiStoreKitPrimeTests: XCTestCase {
    @MainActor
    func testOpenTheLocalStore() async throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["SUITE_STOREKIT"], "SUITE_STOREKIT not set")
        let session = try LocalStoreKit(path: path)
        let products = try await Product.products(for: [SamiSuiteConfig.lifetimeProductID])
        XCTAssertEqual(products.count, 1, "the local store is open")
        session.clear()
    }
}

/// `SKTestSession` loaded at run time: importing StoreKitTest does not build here, its headers use a deprecated type
/// and the project treats that warning as an error.
private struct LocalStoreKit {
    private let session: NSObject
    init(path: String) throws {
        // The install name, which the simulator resolves inside its own runtime; a test run also has that folder on its
        // framework path.
        if dlopen("/Developer/Library/Frameworks/StoreKitTest.framework/StoreKitTest", RTLD_NOW) == nil {
            _ = dlopen("StoreKitTest.framework/StoreKitTest", RTLD_NOW)
        }
        let why = dlerror().map { String(cString: $0) } ?? ""
        let cls = try XCTUnwrap(NSClassFromString("SKTestSession") as? NSObject.Type, "StoreKitTest did not load " + why)
        let blank = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject
        let made = blank?.perform(NSSelectorFromString("initWithContentsOfURL:error:"), with: URL(fileURLWithPath: path), with: nil)?
            .takeUnretainedValue() as? NSObject
        session = try XCTUnwrap(made, "the StoreKit file did not load")
        session.setValue(true, forKey: "disableDialogs")
        clear()
    }
    func clear() { _ = session.perform(NSSelectorFromString("clearTransactions")) }
}
