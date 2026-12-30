import XCTest
import MillerSuite
@testable import Sami

/// The paywall sells exactly Sami's own purchases and never something the person already has.
final class SamiPaywallTests: XCTestCase {
    private let lifetime = SamiSuiteConfig.lifetimeProductID
    private var monthly: String { SamiSuiteConfig.ownSubscriptionIDs[0] }
    private var yearly: String { SamiSuiteConfig.ownSubscriptionIDs[1] }
    private func suite(_ tier: String, _ period: String) -> String { "com.blainemiller.Sami.suite.\(tier).\(period)" }

    private func owned(_ who: PaywallOwnership, _ id: String, _ bundle: SuiteTier? = nil) -> Bool {
        who.owns(id, bundle: bundle, lifetimeID: lifetime)
    }

    private var bundles: [(String, SuiteTier)] {
        [(suite("suite", "monthly"), .suite), (suite("suite", "yearly"), .suite),
         (suite("ultimate", "monthly"), .ultimate), (suite("ultimate", "yearly"), .ultimate), (suite("ultimate", "lifetime"), .ultimate)]
    }

    func testSomeoneNewCanBuyEverything() {
        let new = PaywallOwnership()
        for id in [monthly, yearly, lifetime] { XCTAssertFalse(owned(new, id), id) }
        for (id, tier) in bundles { XCTAssertFalse(owned(new, id, tier), id) }
    }

    func testAnEarlierBuyerIsNeverSoldTheAppAgain() {
        let earlier = PaywallOwnership(earlierBuyer: true)
        for id in [monthly, yearly, lifetime] { XCTAssertTrue(owned(earlier, id), id) }
        // The bundles open other apps, so they stay on sale.
        for (id, tier) in bundles { XCTAssertFalse(owned(earlier, id, tier), id) }
    }

    func testTheLifetimeUnlockOwnsEveryPlanOfThisApp() {
        let holder = PaywallOwnership(active: [lifetime])
        for id in [monthly, yearly, lifetime] { XCTAssertTrue(owned(holder, id), id) }
    }

    func testASubscriberCanStillSwitchOrBuyLifetime() {
        let subscriber = PaywallOwnership(active: [monthly])
        XCTAssertTrue(owned(subscriber, monthly))
        XCTAssertFalse(owned(subscriber, yearly))
        XCTAssertFalse(owned(subscriber, lifetime))
    }

    func testASuiteMemberIsOnlyOfferedUltimate() {
        let member = PaywallOwnership(membership: .suite)
        for id in [monthly, yearly, lifetime] { XCTAssertTrue(owned(member, id), id) }
        XCTAssertTrue(owned(member, suite("suite", "yearly"), .suite))
        XCTAssertFalse(owned(member, suite("ultimate", "yearly"), .ultimate))
    }

    func testAnUltimateMembershipFromAnotherAppIsNotSoldTwice() {
        let member = PaywallOwnership(membership: .ultimate)
        XCTAssertTrue(owned(member, suite("ultimate", "monthly"), .ultimate))
        XCTAssertTrue(owned(member, suite("ultimate", "yearly"), .ultimate))
        XCTAssertFalse(owned(member, suite("ultimate", "lifetime"), .ultimate))
        let here = PaywallOwnership(active: [suite("ultimate", "monthly")], membership: .ultimate)
        XCTAssertFalse(owned(here, suite("ultimate", "yearly"), .ultimate))
    }

    func testUltimateLifetimeLeavesNothingToBuy() {
        let forGood = PaywallOwnership(membership: .ultimate, membershipIsForGood: true)
        for id in [monthly, yearly, lifetime] { XCTAssertTrue(owned(forGood, id), id) }
        for (id, tier) in bundles { XCTAssertTrue(owned(forGood, id, tier), id) }
    }

    @MainActor
    func testTheScreenFeaturesThisAppsPurchases() {
        let content = SuiteShowcaseContent.sami()
        XCTAssertEqual(Set(content.featured), Set([lifetime] + SamiSuiteConfig.ownSubscriptionIDs))
        XCTAssertEqual(content.preselected, yearly)
        XCTAssertEqual(content.bundles.map(\.tier), [.suite, .ultimate])
    }
}
