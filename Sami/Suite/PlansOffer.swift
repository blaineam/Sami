//
//  PlansOffer.swift
//  Sami
//
//  Shows Sami's plans on its own, rarely, to someone who keeps optimizing and has bought nothing. The rule is the
//  shared one (MillerSuite, SuiteOffer.swift): the first finished run that saved space earns the first offer, three
//  offers in all, weeks apart, and a quiet week around a review request. The only moments it may appear are when
//  the result of a run is closed or a quick task is put away, never during a run.
//

import Foundation
import MillerSuite

@MainActor
enum PlansOffer {
    static let center = makeCenter()

    private static func makeCenter() -> SuiteOfferCenter {
        let center = SuiteOfferCenter(
            policy: SuiteOfferPolicy(appID: SamiSuiteConfig.bundleID, rules: .utility),
            productIDs: [SamiSuiteConfig.lifetimeProductID] + SamiSuiteConfig.ownSubscriptionIDs,
            ownership: {
                await SamiSuite.shared.refresh()
                if SamiSuite.shared.isPro { return .paid }
                if await SamiOwnEntitlement.earlierPurchase() == .unknown { return .unknown }
                return await .check(alreadyPaid: false)
            })
        center.isEnabled = !SamiDeterministic.isActive
        return center
    }

    /// A run the person started themselves is over. It counts when it saved space.
    static func runFinished(_ results: [OptimizationResult]) {
        if results.contains(where: { $0.success && $0.bytesSaved > 0 }) { center.finishedSomething() }
    }

    /// The review request, kept away from the days around an offer.
    static func askForReviewIfAppropriate() {
        if center.mayAskForReview { AppStoreRatingManager.shared.requestReviewIfAppropriate() }
    }
}
