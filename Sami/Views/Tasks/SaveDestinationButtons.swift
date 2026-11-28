import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where a quick task's results go: the Photos library, a folder chosen in
/// Files (the Finder on a Mac), or anywhere the share sheet reaches.
///
/// Any of them, and more than one: saving to one place does not close the sheet.
struct SaveDestinationButtons: View {
    let files: [URL]
    var photoAdder: any PhotoLibraryAdding = PHPhotoLibraryAdder()

    @State private var status: String?
    @State private var isSavingToPhotos = false
    @State private var savedToPhotos = false
    #if os(iOS)
    @State private var showingFolderPicker = false
    @State private var showingShareSheet = false
    #endif

    private var photoFiles: [URL] {
        files.filter { QuickSave.canAddToPhotos($0) }
    }

    var body: some View {
        VStack(spacing: 12) {
            if !photoFiles.isEmpty {
                Button {
                    Task { await saveToPhotos() }
                } label: {
                    Label("Save to Photos", systemImage: savedToPhotos ? "checkmark" : "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSavingToPhotos || savedToPhotos)
                .accessibilityIdentifier("export.savePhotos")
            }

            Button {
                saveToFolder()
            } label: {
                Label(folderTitle, systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("export.save")

            #if os(iOS)
            Button {
                showingShareSheet = true
            } label: {
                Label("Share…", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("export.share")
            #endif

            if let status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("export.status")
            }
        }
        #if os(iOS)
        .sheet(isPresented: $showingFolderPicker) {
            FolderExportPicker(files: files) {
                status = String(localized: "Saved to Files.")
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showingShareSheet) {
            ShareSheet(items: files)
        }
        #endif
    }

    private var folderTitle: LocalizedStringKey {
        #if os(macOS)
        "Save to Folder…"
        #else
        "Save to Files…"
        #endif
    }

    private func saveToPhotos() async {
        isSavingToPhotos = true
        defer { isSavingToPhotos = false }
        let result = await QuickSave.addToPhotos(photoFiles, using: photoAdder)
        if result.denied {
            status = String(localized: "Sami isn't allowed to add to Photos. Allow it in Settings, or save to Files instead.")
            return
        }
        savedToPhotos = result.failed.isEmpty
        var lines = [String(localized: "\(result.saved) saved to Photos.")]
        if !result.failed.isEmpty {
            lines.append(String(localized: "Photos didn't accept: \(result.failed.joined(separator: ", "))"))
        }
        if photoFiles.count < files.count {
            lines.append(String(localized: "Some files can't go in Photos. Save those to Files."))
        }
        status = lines.joined(separator: " ")
    }

    private func saveToFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let copied = QuickSave.copy(files, into: folder)
        status = String(localized: "Saved \(copied) of \(files.count) to \(folder.lastPathComponent).")
        #else
        showingFolderPicker = true
        #endif
    }
}

#if os(iOS)
/// The system's "Save to Files" browser: any folder, on the device, in iCloud
/// Drive, on a server or in another app's provider.
private struct FolderExportPicker: UIViewControllerRepresentable {
    let files: [URL]
    let onSaved: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSaved: onSaved) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: files, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onSaved: () -> Void
        init(onSaved: @escaping () -> Void) { self.onSaved = onSaved }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onSaved()
        }
    }
}
#endif
