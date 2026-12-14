//
//  SamiSuite.swift
//  Sami
//
//  The Miller Suite freemium layer. One answer to "is this person entitled to
//  Sami's power features?", and helpers to gate an entry point on it.
//
//  Entitled means ANY of:
//    - bought Sami before it went freemium (grandfathered, forever),
//    - owns Sami's own one-time unlock,
//    - holds a Miller Suite / Ultimate subscription that covers Sami.
//
//  Approved gate list (nothing else is ever gated: basic optimize, Quick
//  Optimize and every safety check stay free): see `SamiFeature`.
//

import Foundation
import Combine
import SwiftUI
import StoreKit
import Security
import CryptoKit
import MillerSuite

// MARK: - Configuration

/// PLACEHOLDER. The real value is the first build number that is NOT paid up-front, i.e. the first freemium
/// build. Everyone whose original purchase is a lower build keeps every feature forever. MUST be set to the
/// real number at release (the shipping build today is 85); a wrong value either gives the paid features
/// away or locks out people who paid.
let SamiFreemiumFirstBuild = 9999

/// Mac buyers are NOT grandfathered while this is nil (the package fails closed): macOS reports the marketing
/// version of the original purchase, not a build. Set it to the first freemium marketing version before the
/// freemium build ships if Mac buyers are to keep their features.
let SamiFreemiumFirstMacVersion: String? = nil

nonisolated enum SamiSuiteConfig {
    /// The app's real bundle id (matches the private registry entry).
    static let bundleID = "com.blainemiller.Sami"
    /// The app's own one-time unlock (to be created in App Store Connect): `<bundle id>.lifetime`.
    static let lifetimeProductID = "com.blainemiller.Sami.lifetime"
    /// Shared keychain group (without the team prefix, which is read at runtime).
    static let keychainGroup = "com.blainemiller.suite.entitlement"
    static let keychainService = "suite"
    static let cloudContainer = "iCloud.com.blainemiller.suite"
    static let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!
    static let privacyURL = URL(string: "https://wemiller.com/privacy/")!
}

// MARK: - What is gated

/// The approved gate list. Adding a case here is a product decision.
nonisolated enum SamiFeature: String, CaseIterable, Identifiable, Sendable {
    case tagEditor, livePhotoStudio, swfStudio, backupBrowser, automation, combineImages, webpOutput, av1Video

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tagEditor:       return String(localized: "Tag and metadata editor")
        case .livePhotoStudio: return String(localized: "Live Photo Studio")
        case .swfStudio:       return String(localized: "Flash movie studio")
        case .backupBrowser:   return String(localized: "Backups browser")
        case .automation:      return String(localized: "Watched folders and schedules")
        case .combineImages:   return String(localized: "Combine images")
        case .webpOutput:      return String(localized: "WebP output")
        case .av1Video:        return String(localized: "AV1 video")
        }
    }

    var symbol: String {
        switch self {
        case .tagEditor:       return "tag"
        case .livePhotoStudio: return "livephoto"
        case .swfStudio:       return "play.rectangle.on.rectangle"
        case .backupBrowser:   return "externaldrive.badge.timemachine"
        case .automation:      return "eye"
        case .combineImages:   return "square.stack.3d.down.right"
        case .webpOutput:      return "globe"
        case .av1Video:        return "film.stack"
        }
    }
}

/// Thrown by a programmatic path (App Intent, a scheduled run, an encoder) that reached a gated feature
/// without an entitlement. Shortcuts shows the message; the run log shows `errorDescription`.
nonisolated struct SamiSuiteLockedError: LocalizedError, CustomLocalizedStringResourceConvertible {
    let feature: SamiFeature

    var errorDescription: String? {
        String(localized: "\(feature.title) needs Miller Suite or the Sami unlock. Open Sami and choose Settings, then Miller Suite, to see the options.")
    }

    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource("\(feature.title) needs Miller Suite or the Sami unlock. Open Sami and choose Settings, then Miller Suite, to see the options.")
    }
}

// MARK: - Sami's own entitlement

/// What Sami contributes to the Suite check: grandfathering or its own lifetime unlock.
nonisolated struct SamiOwnEntitlement: SuiteAppEntitlement {
    var appID: String { SamiSuiteConfig.bundleID }
    var ownProductIDs: [String] { [SamiSuiteConfig.lifetimeProductID] }

    func hasOwnEntitlement() async -> Bool {
        let grandfathered = await SuiteGrandfather.check(
            cutoff: .init(firstFreeBuild: SamiFreemiumFirstBuild, firstFreeMacVersion: SamiFreemiumFirstMacVersion))
        if grandfathered { return true }
        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result,
                  tx.productID == SamiSuiteConfig.lifetimeProductID,
                  tx.revocationDate == nil else { continue }
            return true
        }
        return false
    }
}

/// Refuses every chain. Used when the bundled Apple root is missing, so nothing is ever trusted by accident.
private nonisolated struct SamiDenyAllTrust: SuiteTrust {
    func leafKey(chain: [Data], at date: Date) throws -> P256.Signing.PublicKey { throw SuiteError.untrustedChain }
}

// MARK: - The model

@MainActor
final class SamiSuite: ObservableObject {
    static let shared = SamiSuite()

    /// True when every gated feature is available.
    @Published private(set) var isPro: Bool
    /// Set by `require` / the lock panels; the paywall host presents it.
    @Published var paywallRequestedFor: SamiFeature?

    private static let lastKnownKey = "SamiSuite.lastKnownPro"
    private let access: SuiteAccess
    private var refreshTask: Task<Void, Never>?
    private var updatesTask: Task<Void, Never>?
    private(set) var hasRefreshed = false

    private init() {
        // Start from the last answer so an entitled person never sees a locked flash at launch.
        #if DEBUG
        isPro = UserDefaults.standard.bool(forKey: Self.lastKnownKey) || Self.debugForcesPro
        #else
        isPro = UserDefaults.standard.bool(forKey: Self.lastKnownKey)
        #endif

        let trust: SuiteTrust
        if let url = Bundle.main.url(forResource: "AppleRootCA-G3", withExtension: "cer"),
           let der = try? Data(contentsOf: url) {
            trust = AppleChainTrust(rootCertificateDER: der)
        } else {
            trust = SamiDenyAllTrust()
        }

        let catalog: SuiteCatalog
        if let url = Bundle.main.url(forResource: "MillerSuiteRegistry", withExtension: "json"),
           let data = try? Data(contentsOf: url), let loaded = try? SuiteCatalog(registryJSON: data) {
            catalog = loaded
        } else {
            catalog = SuiteCatalog()   // private registry absent: the Suite covers nothing, own unlock still works
        }

        #if DEBUG
        let environments: Set<SuiteEnvironment> = [.production, .sandbox, .xcode]
        #else
        let environments: Set<SuiteEnvironment> = [.production]
        #endif
        let verifier = SuiteVerifier(trust: trust, allowedBundleIDs: catalog.sellingBundleIDs.union([SamiSuiteConfig.bundleID]),
                                     acceptedEnvironments: environments)

        let keychain = KeychainEntitlementStore(accessGroup: Self.keychainAccessGroup(), service: SamiSuiteConfig.keychainService)
        #if DIRECT_DISTRIBUTION
        let stores: [SuiteEntitlementStore] = [keychain]
        #else
        // CKContainer traps when the container is not provisioned for the running build: never in tests or screenshots.
        let stores: [SuiteEntitlementStore] = Self.skipsLaunchServices
            ? [keychain]
            : [keychain, CloudKitEntitlementStore(containerID: SamiSuiteConfig.cloudContainer)]
        #endif

        access = SuiteAccess(verifier: verifier, stores: stores,
                             own: StoreKitSuiteSource(bundleID: SamiSuiteConfig.bundleID), catalog: catalog)
    }

    /// UI tests, screenshot captures and unit-test hosts never touch CloudKit.
    private static var skipsLaunchServices: Bool {
        SamiDeterministic.isActive || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    // MARK: Refresh

    /// Call at launch. Also starts the StoreKit update listener (once).
    func start() {
        if updatesTask == nil {
            updatesTask = Task { [weak self] in
                for await update in Transaction.updates {
                    if case .verified(let tx) = update { await tx.finish() }
                    await self?.refresh()
                }
            }
        }
        Task { await refresh() }
    }

    /// Re-reads every source. Concurrent callers share one pass.
    func refresh() async {
        if let refreshTask { await refreshTask.value; return }
        let task = Task { await self.performRefresh() }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private func performRefresh() async {
        #if DEBUG
        if Self.debugForcesPro { setPro(true); return }
        #endif
        _ = await access.refresh()
        var pro = await access.isUnlocked(for: SamiOwnEntitlement())
        if !pro && isPro, (try? await AppTransaction.shared) == nil {
            // Could not read the purchase record (offline, App Store unreachable): keep what we knew rather
            // than locking out someone who paid.
            pro = true
        }
        setPro(pro)
    }

    private func setPro(_ value: Bool) {
        hasRefreshed = true
        if isPro != value { isPro = value }
        UserDefaults.standard.set(value, forKey: Self.lastKnownKey)
    }

    #if DEBUG
    /// UI tests and local runs: `SAMI_SUITE_FORCE_PRO=1` in the environment or `-SAMI_SUITE_FORCE_PRO` as an
    /// argument. UI-test and screenshot launches are pro as well. Compiled out of release builds.
    static var debugForcesPro: Bool {
        let info = ProcessInfo.processInfo
        if info.environment["SAMI_SUITE_FORCE_PRO"] == "1" { return true }
        if info.arguments.contains("-SAMI_SUITE_FORCE_PRO") { return true }
        // Unit-test hosts exercise the gated paths directly.
        if info.environment["XCTestConfigurationFilePath"] != nil { return true }
        return SamiDeterministic.isActive
    }
    #endif

    // MARK: Gate

    /// True when the feature is available. Otherwise presents the paywall and returns false.
    @discardableResult
    func require(_ feature: SamiFeature) -> Bool {
        if isPro { return true }
        paywallRequestedFor = feature
        return false
    }

    /// Same check for a plain async path (a repaint, a connection, a scheduled run). Waits for the first real
    /// answer so a grandfathered buyer is never refused during the first seconds after launch.
    func isEntitled() async -> Bool {
        if !hasRefreshed { await refresh() }
        return isPro
    }

    /// Picker helpers: WebP output and AV1 video are Miller Suite features, everything else stays free.
    func isLocked(_ format: OutputFormat) -> Bool { !isPro && format == .webp }
    func isLocked(_ codec: VideoCodec) -> Bool { !isPro && codec == .av1 }

    /// For App Intents, scheduled and watched runs and encoders: throws `SamiSuiteLockedError` when locked.
    nonisolated static func requireEntitled(_ feature: SamiFeature) async throws {
        guard await shared.isEntitled() else { throw SamiSuiteLockedError(feature: feature) }
    }

    // MARK: Keychain group

    /// The shared keychain group needs the team prefix. It is read from the app's own default group by writing one
    /// probe item, so no build setting has to be threaded through. Sami's own group is listed first in its
    /// entitlements, which keeps it the default group (and every existing item reachable).
    private static func keychainAccessGroup() -> String? {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "SamiSuitePrefixProbe",
            kSecAttrAccount as String: "probe",
        ]
        var query = base
        query[kSecReturnAttributes as String] = true
        var out: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound {
            var add = base
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            add[kSecReturnAttributes as String] = true
            status = SecItemAdd(add as CFDictionary, &out)
        }
        guard status == errSecSuccess, let attrs = out as? [String: Any],
              let group = attrs[kSecAttrAccessGroup as String] as? String,
              let team = group.split(separator: ".").first, !team.isEmpty else { return nil }
        return "\(team).\(SamiSuiteConfig.keychainGroup)"
    }
}
