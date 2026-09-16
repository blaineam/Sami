//
//  AV1EncodeTests.swift
//  SamiTests
//
//  AV1 is encoded in software by the linked SVT-AV1, so these run a real
//  encode and then *decode the result*. A file that AVAssetWriter accepted is
//  not evidence of anything: a track without a correct `av1C` box finishes
//  writing cleanly and decodes to nothing.
//

import AVFoundation
import CoreMedia
import Foundation
import Testing

@testable import Sami

@Suite("AV1 encoding", .serialized)
struct AV1EncodeTests {

    private func settings(maxResolution: VideoResolution = .fhd1080) -> OptimizationSettings {
        var settings = OptimizationSettings()
        settings.videoCodec = .av1
        settings.maxVideoResolution = maxResolution
        settings.autoVideoQuality = true
        return settings
    }

    @Test("A clip encodes to AV1 that decodes frame for frame, with its audio")
    func encodesAndDecodes() async throws {
        let directory = try MediaFixtures.directory("av1")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = try await MediaFixtures.encodedClip(.init(), in: directory)

        let started = Date()
        let output = try await VideoOptimizer().optimizeVideo(
            at: clip, settings: settings(), outputDirectory: directory)
        let elapsed = Date().timeIntervalSince(started)

        #expect(output.pathExtension == "mp4")
        let back = try await MediaFixtures.readBack(output)
        #expect(back.codec == kCMVideoCodecType_AV1)
        #expect(back.sampleCount == 60)
        // Decoded where this machine can decode AV1 (M3 / A17 Pro and later;
        // not the Simulator). Where it can, every frame must come back.
        #expect(back.decodedFrames == nil || back.decodedFrames == 60)
        #expect(abs(back.duration - 2.0) < 0.1, "duration \(back.duration)")
        #expect(back.naturalSize == CGSize(width: 320, height: 240))
        #expect(back.hasAudio)
        // Reported rather than asserted tightly: this is the number the
        // conversion-time estimate is built from.
        print("AV1 320x240 60 frames: \(String(format: "%.2f", elapsed))s")
    }

    @Test("Scaling applies to the coded size and the rotation is carried across")
    func portraitScales() async throws {
        let directory = try MediaFixtures.directory("av1-portrait")
        defer { try? FileManager.default.removeItem(at: directory) }
        // Stored landscape 640x360 with a 90° rotation: displayed 360x640.
        let clip = try await MediaFixtures.encodedClip(
            .init(width: 640, height: 360, frames: 30, audio: false, portrait: true),
            in: directory)

        // A 480p cap (854x480) must shrink the *displayed* 640 height to 480,
        // so the coded landscape frame becomes 480x270.
        let output = try await VideoOptimizer().optimizeVideo(
            at: clip, settings: settings(maxResolution: .sd480), outputDirectory: directory)

        let back = try await MediaFixtures.readBack(output)
        #expect(back.codec == kCMVideoCodecType_AV1)
        #expect(back.sampleCount == 30)
        #expect(back.decodedFrames == nil || back.decodedFrames == 30)
        #expect(back.naturalSize == CGSize(width: 480, height: 270))
        // A quarter turn, compared with tolerance: the file stores exact
        // integers and `rotationAngle(.pi / 2)` does not quite produce them.
        #expect(abs(back.transform.b - 1) < 0.001 && abs(back.transform.c + 1) < 0.001)
        #expect(!back.hasAudio)
    }

    @Test("HLG HDR stays 10-bit HLG")
    func hdrStaysHDR() async throws {
        let directory = try MediaFixtures.directory("av1-hdr")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = try await MediaFixtures.encodedClip(
            .init(width: 320, height: 180, frames: 20, audio: false, hdr: true),
            in: directory)

        let output = try await VideoOptimizer().optimizeVideo(
            at: clip, settings: settings(), outputDirectory: directory)

        let back = try await MediaFixtures.readBack(output)
        #expect(back.codec == kCMVideoCodecType_AV1)
        #expect(back.sampleCount == 20)
        #expect(back.decodedFrames == nil || back.decodedFrames == 20)
        #expect(back.transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String))
        // high_bitdepth in the av1C box.
        let config = try #require(back.av1Config)
        #expect(config.count > 4 && config[config.startIndex + 2] & 0x40 != 0)
    }

    // MARK: - The bitstream details, without an encoder

    @Test("Temporal delimiters are stripped and everything else is kept, in order")
    func stripsTemporalDelimiters() {
        // TD (type 2, size 0), sequence header (type 1, 2 bytes), frame (type 6, 3 bytes)
        let td: [UInt8] = [0x12, 0x00]
        let seq: [UInt8] = [0x0A, 0x02, 0xAA, 0xBB]
        let frame: [UInt8] = [0x32, 0x03, 0x01, 0x02, 0x03]
        let stripped = AV1Bitstream.strippingTemporalDelimiters(Data(td + seq + frame))
        #expect(stripped == Data(seq + frame))
        #expect(AV1Bitstream.obus(in: stripped).map(\.type) == [1, 6])
    }

    @Test("av1C carries profile, level and 10-bit flag from the sequence header")
    func configurationRecord() {
        // seq_profile 0, still 0, reduced 0, timing 0, display_delay 0,
        // op count 0, idc 0 (12 bits), level 8 (5 bits), tier 1.
        // Bits: 000 0 0 0 0 00000 000000000000 01000 1
        var bits = "000" + "0" + "0" + "0" + "0" + "00000" + String(repeating: "0", count: 12) + "01000" + "1"
        while bits.count % 8 != 0 { bits += "0" }
        var payload: [UInt8] = []
        var index = bits.startIndex
        while index < bits.endIndex {
            let next = bits.index(index, offsetBy: 8)
            payload.append(UInt8(bits[index..<next], radix: 2)!)
            index = next
        }
        let header = Data([0x0A, UInt8(payload.count)] + payload)

        let info = AV1Bitstream.sequenceInfo(from: header)
        #expect(info == .init(profile: 0, level: 8, tier: 1))

        let record = AV1Bitstream.configurationRecord(sequenceHeader: header, tenBit: true)
        #expect(record[0] == 0x81)
        #expect(record[1] == 8)
        #expect(record[2] == 0x80 | 0x40 | 0x08 | 0x04)
        #expect(record.suffix(from: 4) == header)
    }

    @Test("The codec is offered, and says it is slow")
    func av1IsOffered() {
        #expect(VideoCodec.availableCases.contains(.av1))
        #expect(VideoCodec.av1.description.localizedCaseInsensitiveContains("slow"))
    }
}
