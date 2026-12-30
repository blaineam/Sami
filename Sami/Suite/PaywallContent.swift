//
//  PaywallContent.swift
//  Sami
//
//  What Sami's paywall shows. Buying stays in the app's own store.
//

import SwiftUI
import MillerSuite

extension SuiteShowcaseStyle {
    static let sami = SuiteShowcaseStyle(always: .dark, SuiteTheme(background: ["#05121C", "#0B2B3A"], surface: "#0F2F40", surfaceStroke: "#314C5B", accent: ["#0A7F5A", "#1573B5"],
                                  textPrimary: "#ffffff", textSecondary: "#A9C9D6", titleDesign: .rounded))
}

extension SuiteShowcaseContent {
    /// - Parameters:
    ///   - thanks: takes the place of the "free for everyone" line, for example for someone who bought the app before it went free.
    ///   - freePick: only for an app that gives one pack away, and only until it is used.
    @MainActor static func sami(thanks: String? = nil, freePick: FreePick? = nil) -> SuiteShowcaseContent {
        func picture(_ name: String, from: CGFloat = 520) -> AnyViewBox { AnyViewBox(PaywallPicture(narrow: "Paywall-\(name)", wide: "Paywall-\(name)-wide", from: from)) }
        return SuiteShowcaseContent(
            appName: "Sami",
            headline: String(localized: "Same photos,\nfar less space"),
            subheadline: String(localized: "Optimize all of them, tag whole seasons and let it run by itself."),
            hero: picture("hero"),
            sections: [
                .card(.init(title: String(localized: "Your whole library, not just ten"),
                            detail: String(localized: "Free optimizes 10 photos or videos a month. Unlock it and there is no limit."),
                            artHeight: 196, art: picture("your-whole-library--not-just-ten"))),
                .card(.init(title: String(localized: "Tag a whole season at once"),
                            detail: String(localized: "Artwork, chapters and lookups for films and shows."),
                            artHeight: 190, art: picture("tag-a-whole-season-at-once"))),
                .pair(.init(title: String(localized: "Live Photo Studio"), detail: String(localized: "Make Live Photos from videos, or turn them back."), artHeight: 168, art: picture("live-photo-studio", from: 300)),
                      .init(title: String(localized: "Flash movies"), detail: String(localized: "Play and record SWF movies and games in up to 4K."), artHeight: 168, art: picture("flash-movies", from: 300))),
                .card(.init(title: String(localized: "Works while you’re away"),
                            detail: String(localized: "New files are optimized as they land, or on a schedule."),
                            artHeight: 176, art: picture("works-while-you-re-away"))),
                .pair(.init(title: String(localized: "Browse your backups"), detail: String(localized: "Restore any photo or video from them."), artHeight: 168, art: picture("browse-your-backups", from: 300)),
                      .init(title: String(localized: "Convert and combine"), detail: String(localized: "Frames, soundtracks, WebP and AV1."), artHeight: 168, art: picture("convert-and-combine", from: 300))),
            ],
            featured: ["com.blainemiller.Sami.pro.monthly", "com.blainemiller.Sami.pro.yearly", "com.blainemiller.Sami.lifetime"],
            preselected: "com.blainemiller.Sami.pro.yearly",
            bundlesTitle: String(localized: "Or unlock every app I make"),
            bundles: [
                .init(tier: .suite, title: String(localized: "Miller Suite"), detail: String(localized: "Sami and every utility."),
                      art: AnyViewBox(PaywallBundles.wall(.suite, own: "com.blainemiller.Sami", colors: [Color(red: 0.247, green: 0.420, blue: 1.000), Color(red: 0.059, green: 0.639, blue: 0.780)]))),
                .init(tier: .ultimate, title: String(localized: "Ultimate"), detail: String(localized: "Every app and every game."),
                      art: AnyViewBox(PaywallBundles.wall(.ultimate, own: "com.blainemiller.Sami", colors: [Color(red: 0.247, green: 0.420, blue: 1.000), Color(red: 0.627, green: 0.169, blue: 0.878)]))),
            ],
            freeNote: thanks ?? String(localized: "Free for everyone: 10 photos or videos a month, fully optimized."),
            freePick: freePick,
            termsURL: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!,
            privacyURL: URL(string: "https://wemiller.com/privacy/")!)
    }
}
