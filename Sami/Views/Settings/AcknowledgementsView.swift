import SwiftUI

/// The open-source code inside Sami, and what each licence asks of us.
///
/// # Why this screen is not optional
///
/// Two of these licences require a notice in the shipped product, and one of
/// them — LAME's — requires more than a notice. The LGPL lets a closed app use
/// the library on condition that a user could replace it with their own build.
/// That is why LAME ships here as its own framework rather than compiled into
/// Sami: the app loads `lame.framework` at run time, and a rebuilt copy can be
/// dropped in its place. This screen is where the user is told that, given the
/// licence text, and pointed at the source.
///
/// The texts are the files the libraries were built from, bundled verbatim —
/// not paraphrased, and not fetched at run time.
struct AcknowledgementsView: View {

    struct Component: Identifiable {
        let id: String
        let name: String
        let version: String?
        let licence: String
        let purpose: String
        let resource: String
        let links: [(title: String, url: URL)]
        let note: String?
    }

    static let components: [Component] = [
        Component(
            id: "lame",
            name: "LAME",
            version: "3.100",
            licence: "GNU Library General Public License v2 or later",
            purpose: "MP3 encoding.",
            resource: "LAME-LGPL-2.0",
            links: [
                ("Corresponding source", URL(string: "https://github.com/blaineam/Lathe/releases/tag/lame-3.100")!),
                ("LAME project", URL(string: "https://lame.sourceforge.io")!),
            ],
            note: "Sami loads LAME as a separate library, lame.framework, inside the app bundle. "
                + "You may rebuild LAME from the source above and replace that framework with "
                + "your own build. Sami's terms do not restrict modifying LAME or the reverse "
                + "engineering needed to debug such a replacement."
        ),
        Component(
            id: "libwebp",
            name: "libwebp",
            version: nil,
            licence: "BSD 3-Clause",
            purpose: "WebP encoding, including animated WebP.",
            resource: "libwebp-BSD-3-Clause",
            links: [("WebP project", URL(string: "https://developers.google.com/speed/webp")!)],
            note: nil
        ),
        Component(
            id: "ruffle",
            name: "Ruffle",
            version: "0.6.0",
            licence: "Apache License 2.0 or MIT, at your option",
            purpose: "Playing Flash movies and games, and recording them.",
            resource: "Ruffle-Apache-2.0-OR-MIT",
            links: [("Ruffle project", URL(string: "https://ruffle.rs")!),
                    ("Source", URL(string: "https://github.com/ruffle-rs/ruffle")!)],
            note: "Copyright (c) 2018 Ruffle LLC and Ruffle contributors. Ruffle is a "
                + "reimplementation of the Flash Player and contains no Adobe code."
        ),
        Component(
            id: "svt-av1",
            name: "SVT-AV1",
            version: "4.2.0",
            licence: "BSD 3-Clause Clear, with the Alliance for Open Media Patent License 1.0",
            purpose: "AV1 video encoding.",
            resource: "SVT-AV1-BSD-3-Clause-Clear",
            links: [("SVT-AV1 project", URL(string: "https://gitlab.com/AOMediaCodec/SVT-AV1")!)],
            note: "The AV1 patent licence that comes with SVT-AV1 ends for anyone who brings "
                + "a patent claim over AV1 against its licensors. It grants no other patent rights."
        ),
        Component(
            id: "lathe",
            name: "Lathe",
            version: nil,
            licence: "Apache License 2.0",
            purpose: "The media engine: encoding, conversion, frames, tags, subtitles.",
            resource: "Lathe-Apache-2.0",
            links: [("Source", URL(string: "https://github.com/blaineam/Lathe")!)],
            note: nil
        ),
    ]

    var body: some View {
        List {
            Section {
                Text("Sami is built on open-source software. These are the components it contains, the licences they are under, and where to find their source.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(Self.components) { component in
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(component.name).font(.headline)
                            if let version = component.version {
                                Text(version).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(component.purpose).font(.callout)
                        Text(component.licence).font(.caption).foregroundStyle(.secondary)
                        if let note = component.note {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }

                    ForEach(component.links, id: \.url) { link in
                        Link(link.title, destination: link.url)
                    }

                    NavigationLink("Licence Text") {
                        LicenceTextView(title: component.name, resource: component.resource)
                    }
                }
            }
        }
        .navigationTitle("Acknowledgements")
    }
}

/// One licence, verbatim.
struct LicenceTextView: View {
    let title: String
    let resource: String

    var body: some View {
        ScrollView {
            Text(Self.text(for: resource))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(title)
    }

    /// The bundled text, or a sentence saying it is missing.
    ///
    /// A missing file is a packaging fault, and the fallback names the file so
    /// it is diagnosable instead of rendering an empty page — an empty licence
    /// screen looks exactly like a licence that was never included.
    static func text(for resource: String) -> String {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            return String(localized: "The licence text (\(resource).txt) is missing from this build.")
        }
        return text
    }
}
