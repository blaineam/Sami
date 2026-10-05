import Foundation
import PDFKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Service for optimizing PDF files by compressing embedded images
actor PDFOptimizer {

    // MARK: - Main Optimization

    /// Maximum number of PDF pages to process (prevents DoS from crafted PDFs)
    private static let maxPageCount = 5000

    /// Optimize a PDF file in place
    func optimizePDF(at url: URL, quality: Double) async throws {
        guard let document = PDFDocument(url: url) else {
            throw PDFOptimizerError.loadFailed
        }

        guard document.pageCount <= Self.maxPageCount else {
            throw PDFOptimizerError.loadFailed
        }

        // Create a new optimized PDF
        let optimizedDocument = PDFDocument()

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }

            // Get page bounds
            let bounds = page.bounds(for: .mediaBox)

            // Create a new PDF page with compressed images
            if let optimizedPage = try await optimizePage(page, quality: quality, bounds: bounds) {
                optimizedDocument.insert(optimizedPage, at: optimizedDocument.pageCount)
            } else {
                // If optimization fails, use original page
                optimizedDocument.insert(page, at: optimizedDocument.pageCount)
            }
        }

        // Write optimized PDF
        guard optimizedDocument.write(to: url) else {
            throw PDFOptimizerError.writeFailed
        }
    }

    /// Optimize a PDF and return the result without modifying the original
    func optimizePDF(data: Data, quality: Double) async throws -> Data {
        guard let document = PDFDocument(data: data) else {
            throw PDFOptimizerError.loadFailed
        }

        guard document.pageCount <= Self.maxPageCount else {
            throw PDFOptimizerError.loadFailed
        }

        let optimizedDocument = PDFDocument()

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let bounds = page.bounds(for: .mediaBox)

            if let optimizedPage = try await optimizePage(page, quality: quality, bounds: bounds) {
                optimizedDocument.insert(optimizedPage, at: optimizedDocument.pageCount)
            } else {
                optimizedDocument.insert(page, at: optimizedDocument.pageCount)
            }
        }

        guard let optimizedData = optimizedDocument.dataRepresentation() else {
            throw PDFOptimizerError.dataConversionFailed
        }

        return optimizedData
    }

    // MARK: - Page Optimization

    /// Optimize a single PDF page
    private func optimizePage(_ page: PDFPage, quality: Double, bounds: CGRect) async throws -> PDFPage? {
        // Signature is `async` but the body is entirely synchronous CoreGraphics work.
        // Wrapping in autoreleasepool drops the intermediate bitmap / NSMutableData /
        // CGImage tree the instant we return — otherwise a multi-page PDF accumulates
        // a full bitmap per page before the caller's outer pool drains at function exit.
        return autoreleasepool {
            let scale: CGFloat = 2.0
            let imageSize = CGSize(
                width: bounds.width * scale,
                height: bounds.height * scale
            )

        #if os(iOS)
        // Scale 1: `imageSize` is already the 2x pixel size wanted. The
        // default format renders at the screen's scale on top of that.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: imageSize, format: format)
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: imageSize))

            context.cgContext.translateBy(x: 0, y: imageSize.height)
            context.cgContext.scaleBy(x: scale, y: -scale)
            context.cgContext.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)

            page.draw(with: .mediaBox, to: context.cgContext)
        }

        // Compress the image
        guard let compressedData = image.jpegData(compressionQuality: quality),
              let compressedImage = UIImage(data: compressedData) else {
            return nil
        }

        // The page keeps the original's size; without a media box it takes
        // the image's pixel size and comes back several times larger.
        return PDFPage(
            image: compressedImage,
            options: [.mediaBox: CGRect(origin: .zero, size: bounds.size)])
        #else
        // macOS implementation
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        guard let context = CGContext(
            data: nil,
            width: Int(imageSize.width),
            height: Int(imageSize.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Fill with white
        context.setFillColor(CGColor.white)
        context.fill(CGRect(origin: .zero, size: imageSize))

        // Draw the page
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)

        page.draw(with: .mediaBox, to: context)

        guard let cgImage = context.makeImage() else {
            return nil
        }

        // Compress the image
        let compressedData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            compressedData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]

        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            return nil
        }

        // Create image from compressed data
        guard let compressedSource = CGImageSourceCreateWithData(compressedData as CFData, nil),
              let compressedCGImage = CGImageSourceCreateImageAtIndex(compressedSource, 0, nil) else {
            return nil
        }

        let nsImage = NSImage(cgImage: compressedCGImage, size: NSSize(width: bounds.width, height: bounds.height))
        return PDFPage(image: nsImage)
        #endif
        }
    }

    // MARK: - Analysis

    /// Analyze a PDF to estimate potential savings
    func analyzePDF(at url: URL) async throws -> PDFAnalysis {
        guard let document = PDFDocument(url: url) else {
            throw PDFOptimizerError.loadFailed
        }

        let fileManager = FileManager.default
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        let currentSize = attributes[.size] as? Int64 ?? 0

        // Estimate based on page count and typical compression ratios
        // PDFs with lots of images typically compress well
        let pageCount = document.pageCount
        let estimatedCompressionRatio = 0.6 // Typically 40% savings

        let estimatedSize = Int64(Double(currentSize) * estimatedCompressionRatio)

        return PDFAnalysis(
            pageCount: pageCount,
            currentSize: currentSize,
            estimatedSize: estimatedSize
        )
    }

    /// Analyze PDF data
    func analyzePDF(data: Data) async throws -> PDFAnalysis {
        guard let document = PDFDocument(data: data) else {
            throw PDFOptimizerError.loadFailed
        }

        let currentSize = Int64(data.count)
        let pageCount = document.pageCount
        let estimatedCompressionRatio = 0.6

        let estimatedSize = Int64(Double(currentSize) * estimatedCompressionRatio)

        return PDFAnalysis(
            pageCount: pageCount,
            currentSize: currentSize,
            estimatedSize: estimatedSize
        )
    }
}

// MARK: - Analysis Result

struct PDFAnalysis {
    let pageCount: Int
    let currentSize: Int64
    let estimatedSize: Int64

    var potentialSavings: Int64 {
        currentSize - estimatedSize
    }

    var savingsPercentage: Double {
        guard currentSize > 0 else { return 0 }
        return Double(potentialSavings) / Double(currentSize) * 100
    }

    var formattedCurrentSize: String {
        ByteCountFormatter.string(fromByteCount: currentSize, countStyle: .file)
    }

    var formattedEstimatedSize: String {
        ByteCountFormatter.string(fromByteCount: estimatedSize, countStyle: .file)
    }

    var formattedSavings: String {
        ByteCountFormatter.string(fromByteCount: potentialSavings, countStyle: .file)
    }
}

// MARK: - Errors

enum PDFOptimizerError: LocalizedError {
    case loadFailed
    case writeFailed
    case dataConversionFailed
    case pageRenderFailed

    var errorDescription: String? {
        switch self {
        case .loadFailed:
            return String(localized: "Failed to load PDF document")
        case .writeFailed:
            return String(localized: "Failed to write optimized PDF")
        case .dataConversionFailed:
            return String(localized: "Failed to convert PDF to data")
        case .pageRenderFailed:
            return String(localized: "Failed to render PDF page")
        }
    }
}

// MARK: - Platform-specific imports

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
