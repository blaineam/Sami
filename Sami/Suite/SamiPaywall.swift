//
//  SamiPaywall.swift
//  Sami
//
//  Sami's face of the Miller Suite: the themed paywall, the lock chip and lock
//  panel shown at gated entry points, the Settings section, and the view
//  modifiers that gate a surface. Prices never appear here; StoreKit supplies
//  them.
//

import SwiftUI
import MillerSuite

// MARK: - Theme and content

enum SamiPaywall {
    /// Derived from Sami's look: the deep-ocean navy the app is drawn on, the green AccentColor (#009051, hue 153
    /// degrees) and glass. Every colour sits outside hue 32-68 (no yellow, gold or amber).
    static let theme = SuiteTheme(
        background: ["#05121C", "#0B2B3A"],
        surface: "#0F2F40",
        surfaceStroke: "#1D4D61",
        accent: ["#19C28A", "#1E9BD7"],
        textPrimary: "#F0FAFF",
        textSecondary: "#A9C9D6",
        onAccent: "#031219",
        cornerRadius: 20,
        surfaceStyle: .glass,
        motion: .full,
        haptics: true,
        titleDesign: .rounded,
        bodyDesign: .standard)

    @MainActor
    static var content: SuitePaywallContent {
        SuitePaywallContent(
            appName: "Sami",
            headline: String(localized: "Sami, with every tool switched on"),
            covers: String(localized: "Included in Ultimate and Miller Suite"),
            features: [
                .init(title: String(localized: "Unlimited optimizing"),
                      detail: String(localized: "Optimize up to \(SamiFreeTier.monthlyItemLimit) photos or videos a month for free. Go unlimited with Miller Suite or the Sami unlock."),
                      symbol: SamiFeature.unlimitedItems.symbol),
                .init(title: String(localized: "Tag and metadata editor"),
                      detail: String(localized: "Tag films and whole seasons at once, with artwork, chapters and TMDb lookup."),
                      symbol: SamiFeature.tagEditor.symbol),
                .init(title: String(localized: "Live Photo Studio"),
                      detail: String(localized: "Make Live Photos from videos and animations, or turn them back."),
                      symbol: SamiFeature.livePhotoStudio.symbol),
                .init(title: String(localized: "Flash movie studio"),
                      detail: String(localized: "Play and record SWF movies and games in up to 4K, and cut thumbnails from them."),
                      symbol: SamiFeature.swfStudio.symbol),
                .init(title: String(localized: "Backups browser"),
                      detail: String(localized: "Browse your backups and restore any photo or video from them."),
                      symbol: SamiFeature.backupBrowser.symbol),
                .init(title: String(localized: "Watched folders and schedules"),
                      detail: String(localized: "Optimize new files the moment they land, or on a schedule."),
                      symbol: SamiFeature.automation.symbol),
                .init(title: String(localized: "Frames, soundtracks and audio conversion"),
                      detail: String(localized: "Pull frames and soundtracks out of videos, and convert audio between formats."),
                      symbol: SamiFeature.conversionTools.symbol),
                .init(title: String(localized: "Combine images, WebP and AV1"),
                      detail: String(localized: "Combine images into one file, and write WebP pictures and AV1 video."),
                      symbol: SamiFeature.combineImages.symbol),
            ],
            hero: AnyViewBox(SamiPaywallHero()),
            termsURL: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"),
            privacyURL: SamiSuiteConfig.privacyURL)
    }
}

/// Sami's own artwork: the shark on a deep-water glass disc with the paid tools orbiting it.
struct SamiPaywallHero: View {
    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                RadialGradient(colors: [Color(red: 0.098, green: 0.76, blue: 0.54).opacity(0.5), Color(red: 0.02, green: 0.07, blue: 0.11).opacity(0)],
                               center: .center, startRadius: 4, endRadius: size * 0.75)
                Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1).frame(width: size * 0.86, height: size * 0.86)
                let symbols = [SamiFeature.tagEditor, .livePhotoStudio, .swfStudio, .backupBrowser, .automation, .combineImages].map(\.symbol)
                ForEach(Array(symbols.enumerated()), id: \.offset) { index, symbol in
                    let angle = Double(index) / Double(symbols.count) * 2 * .pi - .pi / 2
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.09, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: size * 0.17, height: size * 0.17)
                        .background(Circle().fill(.white.opacity(0.12)))
                        .offset(x: cos(angle) * size * 0.43, y: sin(angle) * size * 0.43)
                }
                Image("SamiShark")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
                    .frame(width: size * 0.34, height: size * 0.34)
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Paywall sheet

/// The themed paywall as a sheet. Purchases refresh the entitlement and close it.
@MainActor
struct SamiPaywallSheet: View {
    @State private var model = SuitePaywallModel(bundleID: SamiSuiteConfig.bundleID, family: .utility,
                                                 lifetimeProductID: SamiSuiteConfig.lifetimeProductID,
                                                 ownSubscriptionIDs: SamiSuiteConfig.ownSubscriptionIDs, ownName: "Sami")
    @Environment(\.dismiss) private var dismiss

    init() {
        #if CAPTURE_STOREKIT
        // Capture rig only (never set in a shipping build): serves product prices from a local StoreKit test file.
        SuiteCaptureStoreKit.start(path: ProcessInfo.processInfo.environment["SUITE_STOREKIT"] ?? "")
        #endif
    }

    var body: some View {
        SuitePaywallView(model: model, content: SamiPaywall.content, theme: SamiPaywall.theme)
            .onAppear { PlansOffer.center.plansOpened() }
            .task {
                model.onPurchased = {
                    await SamiSuite.shared.refresh()
                    if SamiSuite.shared.isPro { dismiss() }
                }
            }
            #if os(macOS)
            // The paywall's regular-width two-column layout needs the wider window.
            .frame(minWidth: 560, idealWidth: 700, minHeight: 640, idealHeight: 760)
            #endif
    }
}

// MARK: - Lock chip and panel

/// The small "Miller Suite" lock chip shown where a locked feature would be.
@MainActor
struct SamiLockChip: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.fill")
            Text(String(localized: "Miller Suite"))
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
        .foregroundStyle(Color.accentColor)
        .accessibilityElement(children: .combine)
    }
}

/// What a locked surface shows in place of the feature.
@MainActor
struct SamiLockedPanel: View {
    let feature: SamiFeature
    var fillsSpace = false
    @State private var showingPaywall = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 10) {
            SamiLockChip()
            Image(systemName: feature.symbol)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(String(localized: "\(feature.title) is included with Miller Suite"))
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(String(localized: "Subscribe once for every Miller app, or unlock Sami on its own with a one-time purchase."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(String(localized: "See options")) { showingPaywall = true }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("suite.seeOptions")
            if fillsSpace {
                // A full-screen cover or a sheet that only holds the lock panel still needs a way out.
                Button(String(localized: "Close")) { dismiss() }
                    .buttonStyle(.borderless)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: fillsSpace ? .infinity : nil)
        .sheet(isPresented: $showingPaywall) { SamiPaywallSheet() }
    }
}

// MARK: - Modifiers

@MainActor
private struct SamiProGate: ViewModifier {
    let feature: SamiFeature
    let fillsSpace: Bool
    @ObservedObject private var suite = SamiSuite.shared

    func body(content: Content) -> some View {
        if suite.isPro {
            content
        } else {
            SamiLockedPanel(feature: feature, fillsSpace: fillsSpace)
                #if os(macOS)
                .frame(minWidth: 380, minHeight: fillsSpace ? 320 : 0)
                #endif
        }
    }
}

@MainActor
private struct SamiPaywallHost: ViewModifier {
    @ObservedObject private var suite = SamiSuite.shared

    func body(content: Content) -> some View {
        content.sheet(item: $suite.paywallRequestedFor) { _ in SamiPaywallSheet() }
    }
}

extension View {
    /// Replaces this surface with the lock panel until the person is entitled. Existing buyers see no change.
    func requiresSamiPro(_ feature: SamiFeature, fillsSpace: Bool = true) -> some View {
        modifier(SamiProGate(feature: feature, fillsSpace: fillsSpace))
    }

    /// Presents the paywall when `SamiSuite.shared.require(_:)` fails. Apply once near the root of a screen.
    func samiSuitePaywallHost() -> some View {
        modifier(SamiPaywallHost())
    }
}

// MARK: - Settings section

/// Settings, "Miller Suite": the status when entitled, otherwise what it unlocks and how to get it.
@MainActor
struct SamiSuiteSettingsContent: View {
    @ObservedObject private var suite = SamiSuite.shared
    @State private var showingPaywall = false
    private let content = SamiPaywall.content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if suite.isPro {
                Label(String(localized: "You have Sami Pro"), systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                Text(String(localized: "Every Sami feature is unlocked on this device."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Link(destination: SamiSuiteConfig.manageSubscriptionsURL) {
                    Label(String(localized: "Manage subscription"), systemImage: "creditcard")
                }
            } else {
                SamiPaywallHero().frame(height: 150)
                Text(content.headline).font(.headline)
                if let line = suite.freeItemsLine {
                    // Quiet and in flow: it takes no space of its own when the person is entitled.
                    Label(line, systemImage: "gauge.with.dots.needle.33percent")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.suite.freeItems")
                }
                Text(content.covers).font(.subheadline).foregroundStyle(.secondary)
                ForEach(content.features) { feature in
                    Label(feature.title, systemImage: feature.symbol).font(.subheadline)
                }
                Button(String(localized: "See options")) { showingPaywall = true }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("settings.suite.seeOptions")
            }
            Text(SuiteCopy.supportNote)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(SuiteCopy.accessibilityID)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showingPaywall) { SamiPaywallSheet() }
        .task { await suite.refresh() }
    }
}
