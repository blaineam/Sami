import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A still's HDR gain maps — Apple's and the ISO 21496-1 one.
///
/// A gain-map photo is an ordinary SDR picture plus a small second image that
/// says how much brighter each part is on an HDR display. Decoding the picture
/// and encoding it again leaves the second image behind, so anything that
/// rewrites a still has to carry it across by hand.
///
/// HEIF, JPEG and AVIF can hold a gain map. PNG and TIFF drop it, and the
/// WebP encoder here writes a single picture.
///
/// A map has no orientation of its own: it is stored on the same axes as the
/// picture's pixels, and the picture's orientation tag turns both. So a map is
/// copied untouched while the pixels stay as stored, and has to be turned with
/// them when they are not (see ``transformed(for:)``).
///
/// The maps are written with ImageIO's auxiliary data calls. Core Image's
/// `heifRepresentation(options: [.hdrGainMapImage:])` left the map out on the
/// iOS 27.2 Simulator.
nonisolated struct GainMaps {
    private var maps: [(type: CFString, info: [CFString: Any])]

    var isEmpty: Bool { maps.isEmpty }

    /// No maps: what a picture gets with Preserve HDR off.
    static var noMaps: GainMaps { GainMaps() }

    private init() { maps = [] }

    init(source: CGImageSource, index: Int = 0) {
        maps = [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap]
            .compactMap { type in
                (CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, type) as? [CFString: Any])
                    .map { (type, $0) }
            }
    }

    enum WriteError: Error {
        case noDestination
        case finalizeFailed
        /// The picture has HDR that this system would not write.
        case mapNotWritable
    }

    /// One picture with these maps, encoded as `type`.
    ///
    /// A system can refuse to write a map it was able to read: the iOS 27.0
    /// and 27.2 Simulators hand back an ISO map without its tone map and then
    /// will not finalize a file that has it. A photo that also has an Apple map
    /// keeps its HDR through that one. With no map left to write this throws,
    /// rather than quietly producing an SDR copy.
    ///
    /// - Parameter addPicture: adds the picture itself; called once per try.
    func encode(
        as type: CFString, addPicture: (CGImageDestination) -> Void
    ) throws -> Data {
        var attempts = [maps]
        let apple = maps.filter { $0.type == kCGImageAuxiliaryDataTypeHDRGainMap }
        if !apple.isEmpty, apple.count < maps.count { attempts.append(apple) }

        for attempt in attempts {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output as CFMutableData, type, 1, nil
            ) else { throw WriteError.noDestination }
            addPicture(destination)
            for map in attempt {
                CGImageDestinationAddAuxiliaryDataInfo(destination, map.type, map.info as CFDictionary)
            }
            if CGImageDestinationFinalize(destination) { return output as Data }
        }
        throw isEmpty ? WriteError.finalizeFailed : WriteError.mapNotWritable
    }

    /// The maps to go with pixels that were turned upright from `orientation`,
    /// each with an even width and height, which AVIF needs: an odd map loses
    /// its last column or row, under a pixel of the map's own scale.
    ///
    /// Nil when a map that has to change is in a pixel layout this cannot
    /// rearrange, so the caller can choose an output that leaves it alone.
    func transformed(for orientation: CGImagePropertyOrientation) -> GainMaps? {
        var result = self
        for position in result.maps.indices {
            let info = result.maps[position].info
            guard let description = info[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any],
                  let width = description["Width"] as? Int,
                  let height = description["Height"] as? Int
            else { return nil }
            if orientation == .up, width.isMultiple(of: 2), height.isMultiple(of: 2) { continue }

            guard let bytesPerRow = description["BytesPerRow"] as? Int,
                  let format = (description["PixelFormat"] as? NSNumber)?.uint32Value,
                  let bytesPerPixel = Self.bytesPerPixel(of: format),
                  let data = info[kCGImageAuxiliaryDataInfoData] as? Data,
                  width > 1, height > 1,
                  bytesPerRow >= width * bytesPerPixel,
                  data.count >= bytesPerRow * (height - 1) + width * bytesPerPixel
            else { return nil }

            let turned = Self.upright(
                data, width: width, height: height, bytesPerRow: bytesPerRow,
                bytesPerPixel: bytesPerPixel, from: orientation)
            var newDescription = description
            newDescription["Width"] = turned.width
            newDescription["Height"] = turned.height
            newDescription["BytesPerRow"] = turned.width * bytesPerPixel
            result.maps[position].info[kCGImageAuxiliaryDataInfoData] = turned.data
            result.maps[position].info[kCGImageAuxiliaryDataInfoDataDescription] = newDescription
        }
        return result
    }

    /// For the packed layouts, one plane of whole pixels. Nil for the rest.
    private static func bytesPerPixel(of format: OSType) -> Int? {
        switch format {
        case kCVPixelFormatType_OneComponent8: return 1
        case kCVPixelFormatType_OneComponent16, kCVPixelFormatType_OneComponent16Half: return 2
        case kCVPixelFormatType_32BGRA, kCVPixelFormatType_32ARGB, kCVPixelFormatType_32RGBA,
             kCVPixelFormatType_OneComponent32Float:
            return 4
        default: return nil
        }
    }

    /// The stored bytes turned the way `orientation` says to show them, cut to
    /// even dimensions at the shown picture's right and bottom edges, with no
    /// padding between rows.
    private static func upright(
        _ data: Data, width: Int, height: Int, bytesPerRow: Int, bytesPerPixel: Int,
        from orientation: CGImagePropertyOrientation
    ) -> (data: Data, width: Int, height: Int) {
        let swapsAxes = orientation.rawValue >= 5
        let outWidth = (swapsAxes ? height : width) & ~1
        let outHeight = (swapsAxes ? width : height) & ~1
        var output = Data(count: outWidth * outHeight * bytesPerPixel)
        data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                for y in 0..<outHeight {
                    for x in 0..<outWidth {
                        let (sx, sy): (Int, Int)
                        switch orientation {
                        case .up: (sx, sy) = (x, y)
                        case .upMirrored: (sx, sy) = (width - 1 - x, y)
                        case .down: (sx, sy) = (width - 1 - x, height - 1 - y)
                        case .downMirrored: (sx, sy) = (x, height - 1 - y)
                        case .leftMirrored: (sx, sy) = (y, x)
                        case .right: (sx, sy) = (y, height - 1 - x)
                        case .rightMirrored: (sx, sy) = (width - 1 - y, height - 1 - x)
                        case .left: (sx, sy) = (width - 1 - y, x)
                        }
                        let from = sy * bytesPerRow + sx * bytesPerPixel
                        let to = (y * outWidth + x) * bytesPerPixel
                        for byte in 0..<bytesPerPixel { out[to + byte] = input[from + byte] }
                    }
                }
            }
        }
        return (output, outWidth, outHeight)
    }
}
