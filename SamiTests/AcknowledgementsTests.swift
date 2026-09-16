import Foundation
import Testing
@testable import Sami

/// The licence texts have to be IN the shipped app — an acknowledgements
/// screen that renders "missing" is the same as not having one.
@Suite("Acknowledgements")
struct AcknowledgementsTests {

    @Test("every listed component's licence text is bundled")
    func everyLicenceIsBundled() {
        for component in AcknowledgementsView.components {
            let text = LicenceTextView.text(for: component.resource)
            #expect(!text.contains("is missing from this build"),
                    "\(component.name): \(component.resource).txt is not in the bundle")
            #expect(text.count > 500, "\(component.name)'s licence text looks truncated")
        }
    }

    @Test("LAME is credited with its licence and a way to get the source")
    func lameMeetsTheLGPLNotice() throws {
        let lame = try #require(AcknowledgementsView.components.first { $0.id == "lame" })
        #expect(LicenceTextView.text(for: lame.resource).contains("GNU LIBRARY GENERAL PUBLIC LICENSE"))
        #expect(lame.links.contains { $0.url.absoluteString.contains("releases/tag/lame-3.100") })
        // The replaceability statement is the part the LGPL actually turns on.
        #expect(lame.note?.contains("replace") == true)
    }

    /// Linking LAME and acknowledging it are one decision. Checked through the
    /// app's own report, because this target does not share its compile flags.
    @Test("an app that links LAME acknowledges it")
    func mp3ImpliesTheNotice() {
        if AudioConversion.Format.isMP3Linked {
            #expect(AcknowledgementsView.components.contains { $0.id == "lame" })
        }
    }
}
