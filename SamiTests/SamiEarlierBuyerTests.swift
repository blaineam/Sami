//
//  SamiEarlierBuyerTests.swift
//  SamiTests
//
//  People who bought Sami while it cost money keep every feature. Uses Sami's real cutoffs, so a wrong
//  number here fails before it ships.
//

import XCTest
import MillerSuite
@testable import Sami

final class SamiEarlierBuyerTests: XCTestCase {
    private let cutoff = SuiteGrandfather.Cutoff(firstFreeBuild: SamiFreemiumFirstBuild,
                                                 firstFreeMacVersion: SamiFreemiumFirstMacVersion, freeSince: SamiFreeSince)

    private func paid(_ version: String, bought: Date? = nil, _ env: SuiteGrandfather.Environment = .production) -> Bool {
        SuiteGrandfather.isGrandfathered(originalAppVersion: version, originalPurchaseDate: bought, environment: env, cutoff: cutoff)
    }

    func testEveryPaidReleaseKeepsEverything() {
        // Phone purchases report the build, Mac purchases the version; either can be read on either device.
        for v in ["3", "10", "66", "85", "1.0.0", "1.4.3", "2.3.4", "86", "2.4.0"] {
            XCTAssertTrue(paid(v), v)
        }
    }

    func testFreeDownloadsAreNotEarlierBuyers() {
        for v in ["87", "90", "2.4.1", "2.10.0", "3.0.0"] {
            XCTAssertFalse(paid(v, bought: SamiFreeSince.addingTimeInterval(86_400)), v)
        }
    }

    func testAPurchaseBeforeTheFreePriceCountsWhateverTheVersion() {
        XCTAssertTrue(paid("87", bought: SamiFreeSince.addingTimeInterval(-1)))
    }

    func testNobodyWhoPaysMeetsThePaywallWhileTheDownloadHasAPrice() {
        let now = SuiteGrandfather.Cutoff(firstFreeBuild: SamiFreemiumFirstBuild, firstFreeMacVersion: SamiFreemiumFirstMacVersion,
                                          freeSince: SamiFreeSince, stillPaid: true)
        for v in ["9999", "99.0.0"] {
            XCTAssertTrue(SuiteGrandfather.isGrandfathered(originalAppVersion: v, originalPurchaseDate: SamiFreeSince.addingTimeInterval(864_000), environment: .production, cutoff: now), v)
        }
    }

    func testTestFlightUsesTheAgeOfTheAppsData() {
        XCTAssertFalse(paid("1.0", bought: Date(timeIntervalSince1970: 0), .sandbox))
        XCTAssertTrue(SuiteGrandfather.testerHadAppBefore(appDataCreated: SamiFreeSince.addingTimeInterval(-86_400), environment: .sandbox, cutoff: cutoff))
        XCTAssertFalse(SuiteGrandfather.testerHadAppBefore(appDataCreated: SamiFreeSince.addingTimeInterval(86_400), environment: .sandbox, cutoff: cutoff))
    }
}
