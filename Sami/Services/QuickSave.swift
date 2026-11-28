import Foundation

/// Saving a quick task's results, apart from the buttons that ask for it.
enum QuickSave {

    nonisolated static func canAddToPhotos(_ file: URL) -> Bool {
        let kind = QuickOptimizer.kind(of: file)
        switch kind {
        case .raw, .still, .png, .gif, .webp: return true
        case .video: return OutputDestinationPolicy.isVideo(filename: file.lastPathComponent)
        case .audio, .pdf, .unsupported: return false
        }
    }

    struct PhotosResult: Equatable {
        var saved = 0
        var failed: [String] = []
        var denied = false
    }

    static func addToPhotos(_ files: [URL], using adder: any PhotoLibraryAdding) async -> PhotosResult {
        var result = PhotosResult()
        for file in files {
            do {
                try await adder.addToPhotoLibrary(
                    fileURL: file,
                    isVideo: QuickOptimizer.kind(of: file) == .video)
                result.saved += 1
            } catch OutputDeliveryError.photosAccessDenied {
                result.denied = true
                break
            } catch {
                result.failed.append(file.lastPathComponent)
            }
        }
        return result
    }

    /// Copies `files` into `folder`, numbering any whose name is taken: the
    /// chosen folder may well be where the originals are.
    nonisolated static func copy(_ files: [URL], into folder: URL) -> Int {
        let manager = FileManager.default
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        var copied = 0
        for file in files {
            var destination = folder.appendingPathComponent(file.lastPathComponent)
            var number = 2
            while manager.fileExists(atPath: destination.path) {
                destination = folder
                    .appendingPathComponent("\(file.deletingPathExtension().lastPathComponent) \(number)")
                    .appendingPathExtension(file.pathExtension)
                number += 1
            }
            if (try? manager.copyItem(at: file, to: destination)) != nil { copied += 1 }
        }
        return copied
    }
}
