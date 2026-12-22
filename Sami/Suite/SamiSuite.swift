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
//  Free tier: the essentials, capped. Anyone can optimize up to
//  `SamiFreeTier.monthlyItemLimit` distinct photos or videos a calendar month
//  (see `SamiItemAllowance`). Everything on the approved gate list below
//  stays behind the unlock, and entitled or grandfathered people are never
//  capped: see `SamiFeature`.
//

import Foundation
import Combine
import SwiftUI
import StoreKit
import Security
import CryptoKit
import MillerSuite

// MARK: - Configuration

/// The value is the first build number that is NOT paid up-front, i.e. the first freemium
/// build. Everyone whose original purchase is a lower build keeps every feature forever. MUST be set to the
/// real number at release (the shipping build today is 85); a wrong value either gives the paid features
/// away or locks out people who paid.
let SamiFreemiumFirstBuild = 86

/// Mac buyers are NOT grandfathered while this is nil (the package fails closed): macOS reports the marketing
/// version of the original purchase, not a build. Set it to the first freemium marketing version before the
/// freemium build ships if Mac buyers are to keep their features.
let SamiFreemiumFirstMacVersion: String? = "2.4.0"

/// When Sami stopped costing money to download: the start of the free price in App Store Connect. Anyone whose
/// original purchase is earlier paid and keeps everything. TestFlight cannot see that purchase, so there the age
/// of the app's own data stands in for it (see `SuiteGrandfather.testerHadAppBefore`).
let SamiFreeSince = Date(timeIntervalSince1970: 1_797_552_000) // 2026-12-18 00:00 UTC, provisional

/// Sami still costs money to download, so every App Store buyer paid and keeps everything. Set to false only in
/// the release that ships with the free price, together with the real `SamiFreeSince`.
let SamiStillPaid = true

nonisolated enum SamiSuiteConfig {
    /// The app's real bundle id (matches the private registry entry).
    static let bundleID = "com.blainemiller.Sami"
    /// The app's own one-time unlock (to be created in App Store Connect): `<bundle id>.lifetime`.
    static let lifetimeProductID = "com.blainemiller.Sami.lifetime"
    /// Sami's own standalone plans, in the same subscription group as the Suite plans.
    static let ownSubscriptionIDs = ["com.blainemiller.Sami.pro.monthly", "com.blainemiller.Sami.pro.yearly"]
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
    /// Optimizing past the free monthly allowance.
    case unlimitedItems
    /// Frame and soundtrack extraction and audio conversion.
    case conversionTools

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
        case .unlimitedItems:  return String(localized: "Unlimited optimizing")
        case .conversionTools: return String(localized: "Frames, soundtracks and audio conversion")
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
        case .unlimitedItems:  return "infinity"
        case .conversionTools: return "waveform"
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

// MARK: - The free tier

nonisolated enum SamiFreeTier {
    /// Distinct photos or videos a person can optimize each calendar month without the unlock.
    static let monthlyItemLimit = 10
    static let quotaKey = "sami.items"
}

/// A stable id for "the same item", so going back to something already counted this month costs nothing.
nonisolated enum SamiItemID {
    /// A Photos library asset.
    static func photo(_ localIdentifier: String) -> String { "photo:" + localIdentifier }

    /// A file in a watched or chosen folder: its path, which a folder task keeps.
    static func folderFile(_ url: URL) -> String { "file:" + url.standardizedFileURL.path }

    /// A copy the app made (quick task, share extension): the path changes with every copy, so the id is the
    /// content: size plus a digest of the first and last 256 KB.
    static func copiedFile(_ url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return folderFile(url) }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let chunk = 256 * 1024
        var hasher = SHA256()
        try? handle.seek(toOffset: 0)
        if let head = try? handle.read(upToCount: chunk) { hasher.update(data: head) }
        if size > UInt64(chunk * 2) {
            try? handle.seek(toOffset: size - UInt64(chunk))
            if let tail = try? handle.read(upToCount: chunk) { hasher.update(data: tail) }
        }
        return "content:\(size):" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Bytes already in memory (an App Intent's file).
    static func data(_ data: Data) -> String {
        let chunk = 256 * 1024
        var hasher = SHA256()
        hasher.update(data: data.prefix(chunk))
        if data.count > chunk * 2 { hasher.update(data: data.suffix(chunk)) }
        return "content:\(data.count):" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// The free-tier decision, pure so it can be tested: who gets in, and who is left for the limit.
nonisolated enum SamiItemAllowance {
    struct Split: Equatable {
        /// Counted, and to be processed.
        var admitted: [String] = []
        /// Not counted: the month's allowance is spent. Reported to the person, never silently dropped.
        var skipped: [String] = []
        var hitLimit: Bool { !skipped.isEmpty }
    }

    /// Counts one item at the commit point. Entitled people are never counted.
    static func admit(_ id: String, entitled: Bool, quota: SuiteMonthlyQuota) -> Bool {
        entitled || quota.consume(id)
    }

    /// Counts and splits a whole batch at once (an App Intent's files, which all start together).
    static func admitAll(_ ids: [String], entitled: Bool, quota: SuiteMonthlyQuota) -> Split {
        var split = Split()
        for id in ids {
            if admit(id, entitled: entitled, quota: quota) { split.admitted.append(id) } else { split.skipped.append(id) }
        }
        return split
    }
}

/// Thrown by an App Intent or scheduled path when none of the work fits the free monthly allowance.
nonisolated struct SamiItemLimitError: LocalizedError, CustomLocalizedStringResourceConvertible {
    var errorDescription: String? {
        String(localized: "You have optimized this month's \(SamiFreeTier.monthlyItemLimit) free items. Open Sami and choose Settings, then Miller Suite, to see the options.")
    }

    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource("You have optimized this month's \(SamiFreeTier.monthlyItemLimit) free items. Open Sami and choose Settings, then Miller Suite, to see the options.")
    }
}

// MARK: - Sami's own entitlement

/// What Sami contributes to the Suite check: grandfathering, its own lifetime unlock or one of its own plans.
nonisolated struct SamiOwnEntitlement: SuiteAppEntitlement {
    var appID: String { SamiSuiteConfig.bundleID }
    var ownProductIDs: [String] { [SamiSuiteConfig.lifetimeProductID] + SamiSuiteConfig.ownSubscriptionIDs }

    /// Whether this person bought Sami before it went freemium. `.unknown` when the record cannot be read.
    static func earlierPurchase() async -> SuiteGrandfather.Answer {
        await SuiteGrandfather.answer(cutoff: .init(firstFreeBuild: SamiFreemiumFirstBuild,
                                                    firstFreeMacVersion: SamiFreemiumFirstMacVersion,
                                                    freeSince: SamiFreeSince, stillPaid: SamiStillPaid))
    }

    func hasOwnEntitlement() async -> Bool {
        if await Self.earlierPurchase() == .yes { return true }
        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result,
                  tx.productID == SamiSuiteConfig.lifetimeProductID || SamiSuiteConfig.ownSubscriptionIDs.contains(tx.productID),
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
    /// Free items left this month, or nil when entitled (no counter is ever shown then).
    @Published private(set) var freeItemsLeft: Int? = nil

    /// The free monthly allowance, counted in distinct items. Views ask `SamiSuite`, never this directly.
    nonisolated let itemQuota = SuiteMonthlyQuota(key: SamiFreeTier.quotaKey, limit: SamiFreeTier.monthlyItemLimit)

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

        // One rule for every app (MillerSuite): sandbox purchases count only in a build installed with a sandbox receipt
        // (TestFlight, App Review), so a Suite bought in another app's TestFlight build unlocks this one too.
        let environments = SuiteEnvironment.forThisBuild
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
        freeItemsLeft = isPro ? nil : itemQuota.remaining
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
        if !pro && isPro, await SamiOwnEntitlement.earlierPurchase() == .unknown {
            // Could not read or verify the purchase record (offline, App Store unreachable): keep what we knew
            // rather than locking out someone who paid.
            pro = true
        }
        setPro(pro)
    }

    private func setPro(_ value: Bool) {
        hasRefreshed = true
        if isPro != value { isPro = value }
        UserDefaults.standard.set(value, forKey: Self.lastKnownKey)
        refreshFreeItems()
    }

    private func refreshFreeItems() {
        let left: Int? = isPro ? nil : itemQuota.remaining
        if freeItemsLeft != left { freeItemsLeft = left }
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

    // MARK: Free monthly items

    /// THE commit point. Call it once per item at the moment its optimize job actually starts (not when the item
    /// is merely selected or previewed). True means go ahead: entitled, already counted this month, or there was
    /// room and it is now counted. False means skipped for the limit.
    func admitItem(_ id: String) -> Bool {
        let allowed = SamiItemAllowance.admit(id, entitled: isPro, quota: itemQuota)
        refreshFreeItems()
        return allowed
    }

    /// Same rule for a path with no view and no loop of its own (an App Intent): waits for the first real
    /// entitlement answer, then counts the whole batch that starts together.
    func admitBatch(_ ids: [String]) async -> SamiItemAllowance.Split {
        let entitled = await isEntitled()
        let split = SamiItemAllowance.admitAll(ids, entitled: entitled, quota: itemQuota)
        refreshFreeItems()
        return split
    }

    /// Shows the paywall for the limit.
    func presentItemLimitPaywall() { paywallRequestedFor = .unlimitedItems }

    /// Localized, one sentence each, for the summary and for Shortcuts.
    nonisolated static func itemLimitNote(skipped: Int) -> String {
        String(localized: "\(skipped) not optimized: this month's \(SamiFreeTier.monthlyItemLimit) free items are used up. Unlock Sami or subscribe to Miller Suite to continue.")
    }

    /// The counter line, or nil when entitled.
    var freeItemsLine: String? {
        guard let left = freeItemsLeft else { return nil }
        return String(localized: "\(left) of \(SamiFreeTier.monthlyItemLimit) free items left this month")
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
