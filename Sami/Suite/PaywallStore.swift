//
//  PaywallStore.swift
//
//  The app's existing purchases behind the shared paywall. It changes nothing in how anything is bought or shared:
//  `SuitePaywallModel` still buys and restores. This only says what is already owned, so nobody is sold something
//  they have, earlier buyers included.
//

import Foundation
import Observation
import StoreKit
import MillerSuite

/// What this person already has.
struct PaywallOwnership: Equatable, Sendable {
    /// Bought the app before it became free to download.
    var earlierBuyer = false
    /// Products with a current, unrevoked transaction in this app.
    var active: Set<String> = []
    /// The Miller Suite or Ultimate membership that covers this app, wherever it was bought.
    var membership: SuiteTier?
    /// Ultimate Lifetime: every app and game, for good.
    var membershipIsForGood = false

    /// Whether the offer must not be sold. `bundle` is nil for the app's own products.
    func owns(_ id: String, bundle: SuiteTier?, lifetimeID: String) -> Bool {
        if membershipIsForGood || active.contains(id) { return true }
        switch bundle {
        case nil:
            return earlierBuyer || membership != nil || active.contains(lifetimeID)
        case .suite:
            return membership != nil
        case .ultimate:
            // An Ultimate subscription bought in another app must not be bought a second time here. Ultimate Lifetime
            // stays on sale, and so does switching between monthly and yearly for one bought here.
            guard membership == .ultimate, SuiteProductID.parse(id)?.period != .lifetime else { return false }
            return !active.contains { SuiteProductID.parse($0)?.tier == .ultimate }
        case .playerWon:
            return membership == .playerWon || membership == .ultimate
        }
    }

    /// Reads the current transactions and adds what the app already knows about this person.
    static func read(earlierBuyer: Bool, membership: SuiteEntitlement?, covered: Bool) async -> PaywallOwnership {
        var owned = PaywallOwnership(earlierBuyer: earlierBuyer)
        for await result in Transaction.currentEntitlements {
            if case .verified(let tx) = result, tx.revocationDate == nil { owned.active.insert(tx.productID) }
        }
        if covered, let membership {
            owned.membership = membership.tier
            owned.membershipIsForGood = membership.isLifetime
        }
        return owned
    }
}

@MainActor @Observable
final class PaywallStore: SuiteShowcaseStore {
    private let inner: SuiteModelShowcaseStore
    private let lifetimeID: String
    private let readOwnership: @MainActor () async -> PaywallOwnership
    private(set) var ownership = PaywallOwnership()

    init(model: SuitePaywallModel, lifetimeID: String, ownership: @escaping @MainActor () async -> PaywallOwnership) {
        self.inner = SuiteModelShowcaseStore(model: model)
        self.lifetimeID = lifetimeID
        self.readOwnership = ownership
    }

    var offers: [SuiteShowcaseOffer] {
        inner.offers.map { offer in
            var offer = offer
            offer.owned = ownership.owns(offer.id, bundle: offer.bundle, lifetimeID: lifetimeID)
            return offer
        }
    }
    var busy: Bool { inner.busy }
    var message: String? { inner.message }

    func load() async {
        // Ownership first, so nothing that is already owned is ever shown for sale.
        ownership = await readOwnership()
        await inner.load()
    }

    func buy(_ id: String) async -> SuiteShowcaseOutcome {
        let outcome = await inner.buy(id)
        ownership = await readOwnership()
        return outcome
    }

    func restore() async {
        await inner.restore()
        ownership = await readOwnership()
    }
}
