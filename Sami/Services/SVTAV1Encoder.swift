import Foundation
import AVFoundation
import CoreVideo
import VideoToolbox
import os

/// Swift wrapper for SVT-AV1 encoder
/// Requires SVT-AV1 library to be linked (see build instructions)
actor SVTAV1Encoder {

    // MARK: - Encoder Configuration

    struct Configuration {
        var width: Int
        var height: Int
        var frameRate: Float
        var bitrate: Int  // bits per second
        var preset: Int = 6  // 0-13, lower = slower but better quality
        var crf: Int = 30  // 0-63, lower = better quality

        init(width: Int, height: Int, frameRate: Float, bitrate: Int) {
            self.width = width
            self.height = height
            self.frameRate = frameRate
            self.bitrate = bitrate
        }
    }

    // MARK: - Encoding

    /// Encode video file using SVT-AV1
    func encodeVideo(
        inputURL: URL,
        outputURL: URL,
        config: Configuration,
        progressCallback: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        // Step 1: Decode video frames using AVFoundation
        let asset = AVURLAsset(url: inputURL)
        let videoTrack = try await asset.loadTracks(withMediaType: .video).first
        guard let videoTrack = videoTrack else {
            throw SVTAV1EncoderError.noVideoTrack
        }

        // Get video duration for progress tracking
        let duration = try await asset.load(.duration).seconds

        // Step 2: Set up AVAssetReader for frame extraction
        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
        reader.add(videoOutput)

        // Step 3: Set up audio extraction if present
        let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first
        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack = audioTrack {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM
            ]
            audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: audioSettings)
            if let audioOutput = audioOutput {
                reader.add(audioOutput)
            }
        }

        guard reader.startReading() else {
            throw SVTAV1EncoderError.readerStartFailed
        }

        // Step 4: Create temporary raw video file for SVT-AV1 input
        let tempRawURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("yuv")

        let tempAudioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")

        // Step 5: Extract frames to raw YUV file
        try await extractFramesToRawYUV(
            from: videoOutput,
            audioOutput: audioOutput,
            rawVideoURL: tempRawURL,
            rawAudioURL: tempAudioURL,
            config: config,
            duration: duration,
            progressCallback: { progress in
                progressCallback?(progress * 0.5)  // First 50% is extraction
            }
        )

        // Step 6: Encode with SVT-AV1
        try await encodeSVTAV1(
            inputYUV: tempRawURL,
            outputIVF: outputURL,
            audioURL: tempAudioURL,
            config: config,
            duration: duration,
            progressCallback: { progress in
                progressCallback?(0.5 + progress * 0.5)  // Last 50% is encoding
            }
        )

        // Cleanup
        try? FileManager.default.removeItem(at: tempRawURL)
        try? FileManager.default.removeItem(at: tempAudioURL)
    }

    // MARK: - Frame Extraction

    private func extractFramesToRawYUV(
        from videoOutput: AVAssetReaderTrackOutput,
        audioOutput: AVAssetReaderTrackOutput?,
        rawVideoURL: URL,
        rawAudioURL: URL,
        config: Configuration,
        duration: Double,
        progressCallback: (@Sendable (Double) -> Void)?
    ) async throws {
        guard FileManager.default.createFile(atPath: rawVideoURL.path, contents: nil) else {
            throw SVTAV1EncoderError.fileCreationFailed
        }

        let fileHandle = try FileHandle(forWritingTo: rawVideoURL)
        defer { try? fileHandle.close() }

        var frameCount: Int64 = 0
        let expectedFrames = Int64(duration * Double(config.frameRate))

        // Extract video frames
        while let sampleBuffer = videoOutput.copyNextSampleBuffer() {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                continue
            }

            // Convert pixel buffer to raw YUV420 and write
            try writePixelBufferAsYUV(pixelBuffer, to: fileHandle, config: config)

            frameCount += 1
            if let callback = progressCallback, expectedFrames > 0 {
                callback(Double(frameCount) / Double(expectedFrames))
            }
        }

        // Extract audio if present
        if let audioOutput = audioOutput {
            guard FileManager.default.createFile(atPath: rawAudioURL.path, contents: nil) else {
                throw SVTAV1EncoderError.fileCreationFailed
            }

            let audioHandle = try FileHandle(forWritingTo: rawAudioURL)
            defer { try? audioHandle.close() }

            while let audioSample = audioOutput.copyNextSampleBuffer() {
                if let dataBuffer = CMSampleBufferGetDataBuffer(audioSample) {
                    var length: Int = 0
                    var dataPointer: UnsafeMutablePointer<Int8>?
                    let status = CMBlockBufferGetDataPointer(
                        dataBuffer, atOffset: 0, lengthAtOffsetOut: nil,
                        totalLengthOut: &length, dataPointerOut: &dataPointer
                    )

                    guard status == kCMBlockBufferNoErr else {
                        continue  // Skip this sample on error
                    }

                    // Cap at 50MB per sample to prevent excessive memory allocation
                    if let dataPointer = dataPointer, length > 0, length < 50_000_000 {
                        let data = Data(bytes: dataPointer, count: length)
                        audioHandle.write(data)
                    }
                }
            }
        }
    }

    private func writePixelBufferAsYUV(_ pixelBuffer: CVPixelBuffer, to fileHandle: FileHandle, config: Configuration) throws {
        // Validate pixel format is the expected YUV420 biplanar
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
              pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else {
            throw SVTAV1EncoderError.encodingFailed("Unexpected pixel format: \(pixelFormat)")
        }

        // Validate plane count
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 2 else {
            throw SVTAV1EncoderError.encodingFailed("Pixel buffer does not have expected 2 planes")
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        guard width > 0, height > 0 else {
            throw SVTAV1EncoderError.encodingFailed("Invalid pixel buffer dimensions: \(width)x\(height)")
        }

        // Write Y plane with bounds validation
        if let yPlane = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
            let yBytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let yPlaneHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            guard yBytesPerRow >= width, yPlaneHeight >= height else {
                throw SVTAV1EncoderError.encodingFailed("Y plane dimensions too small for buffer")
            }
            for row in 0..<height {
                let rowData = Data(bytes: yPlane.advanced(by: row * yBytesPerRow), count: width)
                fileHandle.write(rowData)
            }
        }

        // Write UV plane (interleaved -> separate U and V) with bounds validation
        if let uvPlane = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
            let uvBytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            let uvPlaneHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
            let uvHeight = height / 2
            let uvWidth = width / 2

            guard uvBytesPerRow >= uvWidth * 2, uvPlaneHeight >= uvHeight else {
                throw SVTAV1EncoderError.encodingFailed("UV plane dimensions too small for buffer")
            }

            var uData = Data(capacity: uvHeight * uvWidth)
            var vData = Data(capacity: uvHeight * uvWidth)

            for row in 0..<uvHeight {
                let rowStart = uvPlane.advanced(by: row * uvBytesPerRow)
                for col in 0..<uvWidth {
                    let offset = col * 2
                    uData.append(rowStart.load(fromByteOffset: offset, as: UInt8.self))
                    vData.append(rowStart.load(fromByteOffset: offset + 1, as: UInt8.self))
                }
            }

            fileHandle.write(uData)
            fileHandle.write(vData)
        }
    }

    // MARK: - SVT-AV1 Encoding via Command Line

    private func encodeSVTAV1(
        inputYUV: URL,
        outputIVF: URL,
        audioURL: URL,
        config: Configuration,
        duration: Double,
        progressCallback: (@Sendable (Double) -> Void)?
    ) async throws {
        #if os(macOS)
        // macOS: Use command line encoder
        try await encodeSVTAV1macOS(
            inputYUV: inputYUV,
            outputIVF: outputIVF,
            audioURL: audioURL,
            config: config,
            duration: duration,
            progressCallback: progressCallback
        )
        #else
        // iOS: Need to link library directly (not implemented yet)
        throw SVTAV1EncoderError.encodingFailed("SVT-AV1 encoding on iOS requires linking libSvtAv1Enc.a directly (not yet implemented)")
        #endif
    }

    #if os(macOS)
    /// Timeout for SVT-AV1 encoding process (10 minutes)
    private static let encodingTimeoutSeconds: Double = 600

    private func encodeSVTAV1macOS(
        inputYUV: URL,
        outputIVF: URL,
        audioURL: URL,
        config: Configuration,
        duration: Double,
        progressCallback: (@Sendable (Double) -> Void)?
    ) async throws {
        // Validate configuration parameters
        guard config.width >= 32, config.width <= 7680 else {
            throw SVTAV1EncoderError.encodingFailed("Invalid width: \(config.width). Must be 32-7680.")
        }
        guard config.height >= 32, config.height <= 4320 else {
            throw SVTAV1EncoderError.encodingFailed("Invalid height: \(config.height). Must be 32-4320.")
        }
        guard config.frameRate > 0, config.frameRate <= 240 else {
            throw SVTAV1EncoderError.encodingFailed("Invalid frame rate: \(config.frameRate). Must be 1-240.")
        }
        guard (0...13).contains(config.preset) else {
            throw SVTAV1EncoderError.encodingFailed("Invalid preset: \(config.preset). Must be 0-13.")
        }
        guard (0...63).contains(config.crf) else {
            throw SVTAV1EncoderError.encodingFailed("Invalid CRF: \(config.crf). Must be 0-63.")
        }
        guard config.bitrate > 0 else {
            throw SVTAV1EncoderError.encodingFailed("Invalid bitrate: \(config.bitrate). Must be positive.")
        }

        // Validate input file exists
        guard FileManager.default.fileExists(atPath: inputYUV.path) else {
            throw SVTAV1EncoderError.encodingFailed("Input file does not exist: \(inputYUV.lastPathComponent)")
        }

        // Set thread count dynamically based on available CPU cores
        // Use 75% of available cores, capped at 12 to avoid overwhelming the device
        let availableCores = ProcessInfo.processInfo.processorCount
        let threadCount = min(max(Int(Double(availableCores) * 0.75), 2), 12)

        // SECURITY: Use Process.arguments array directly instead of shell string
        // interpolation via "sh -c" to prevent command injection through filenames
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "SvtAv1EncApp",
            "-i", inputYUV.path,
            "-b", outputIVF.path,
            "-w", String(config.width),
            "-h", String(config.height),
            "--fps", String(Int(config.frameRate)),
            "--preset", String(config.preset),
            "--crf", String(config.crf),
            "--tbr", String(config.bitrate / 1000),
            "--keyint", "240",
            "--input-depth", "8",
            "--svtav1-params", "lp=\(threadCount)"
        ]

        // Capture output for progress tracking
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()

        // Wait with timeout to prevent indefinite hangs
        let timeoutSeconds = Self.encodingTimeoutSeconds
        let completed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let hasResumed = OSAllocatedUnfairLock(initialState: false)
            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler {
                process.terminate()
                let alreadyResumed = hasResumed.withLock { val -> Bool in
                    let was = val; val = true; return was
                }
                if !alreadyResumed { continuation.resume(returning: false) }
            }
            timer.resume()

            process.terminationHandler = { _ in
                timer.cancel()
                let alreadyResumed = hasResumed.withLock { val -> Bool in
                    let was = val; val = true; return was
                }
                if !alreadyResumed { continuation.resume(returning: true) }
            }
        }

        guard completed else {
            throw SVTAV1EncoderError.encodingFailed("Encoding timed out after \(Int(timeoutSeconds)) seconds")
        }

        guard process.terminationStatus == 0 else {
            let outputData = try pipe.fileHandleForReading.readToEnd() ?? Data()
            let output = String(data: outputData, encoding: .utf8) ?? "Unknown error"
            throw SVTAV1EncoderError.encodingFailed(output)
        }

        // If we have audio, mux it with the encoded video
        if FileManager.default.fileExists(atPath: audioURL.path) {
            try await muxAudioVideo(videoURL: outputIVF, audioURL: audioURL)
        }
    }
    #endif

    private func muxAudioVideo(videoURL: URL, audioURL: URL) async throws {
        // TODO: Implement audio/video muxing
        // Can use MP4Box or a simple container writer
        // For now, just video-only output
    }
}

// MARK: - Errors

enum SVTAV1EncoderError: LocalizedError {
    case noVideoTrack
    case readerStartFailed
    case fileCreationFailed
    case encodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack:
            return String(localized: "Video file does not contain a video track")
        case .readerStartFailed:
            return String(localized: "Failed to start video reader")
        case .fileCreationFailed:
            return String(localized: "Failed to create temporary file")
        case .encodingFailed(let details):
            return String(localized: "SVT-AV1 encoding failed: \(details)")
        }
    }
}
