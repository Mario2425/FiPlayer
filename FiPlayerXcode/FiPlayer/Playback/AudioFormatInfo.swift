//
//  AudioFormatInfo.swift
//  FiPlayer
//

import AVFoundation
import AudioToolbox

enum AudioCodingKind: String, Codable, Equatable, Sendable {
    case lossless = "Lossless"
    case lossy = "Lossy"
    case unknown = "Unknown"
}

struct AudioFormatInfo: Equatable, Sendable {
    let formatName: String
    let sampleRate: Double
    let channelCount: AVAudioChannelCount
    let bitDepth: UInt32?
    let isInterleaved: Bool
    let codingKind: AudioCodingKind

    init(format: AVAudioFormat) {
        self.init(format: format, sourceBitDepth: nil)
    }

    init(file: AVAudioFile) {
        let format = file.fileFormat
        let depth = format.streamDescription.pointee.mFormatID == kAudioFormatFLAC
            ? Self.flacBitDepth(at: file.url) : nil
        self.init(format: format, sourceBitDepth: depth)
    }

    private init(format: AVAudioFormat, sourceBitDepth: UInt32?) {
        let description = format.streamDescription.pointee
        formatName = Self.name(for: description.mFormatID)
        sampleRate = description.mSampleRate
        channelCount = description.mChannelsPerFrame
        bitDepth = sourceBitDepth ?? Self.bitDepth(for: description)
        isInterleaved = format.isInterleaved
        codingKind = Self.codingKind(for: description.mFormatID)
    }

    var bitDepthSummary: String {
        bitDepth.map { "\($0)-bit" } ?? "Unknown"
    }

    var summary: String {
        let depth = bitDepth.map { "\($0)-bit" } ?? "bit depth unknown"
        return "\(formatName) / \(depth) / \(Int(sampleRate.rounded())) Hz / \(channelCount) ch"
    }

    private static func name(for formatID: AudioFormatID) -> String {
        switch formatID {
        case kAudioFormatLinearPCM:
            "PCM"
        case kAudioFormatAppleLossless:
            "ALAC"
        case kAudioFormatFLAC:
            "FLAC"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2:
            "AAC"
        case kAudioFormatMPEGLayer3:
            "MP3"
        case kAudioFormatAC3:
            "AC-3"
        default:
            fourCharacterCode(formatID)
        }
    }

    private static func bitDepth(for description: AudioStreamBasicDescription) -> UInt32? {
        if description.mBitsPerChannel > 0 {
            return description.mBitsPerChannel
        }

        guard description.mFormatID == kAudioFormatAppleLossless else {
            return nil
        }
        switch description.mFormatFlags {
        case kAppleLosslessFormatFlag_16BitSourceData:
            return 16
        case kAppleLosslessFormatFlag_20BitSourceData:
            return 20
        case kAppleLosslessFormatFlag_24BitSourceData:
            return 24
        case kAppleLosslessFormatFlag_32BitSourceData:
            return 32
        default:
            return nil
        }
    }

    private static func flacBitDepth(at url: URL) -> UInt32? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 42), header.count == 42,
              header.starts(with: "fLaC".utf8),
              header[4] & 0x7F == 0, header[5..<8].elementsEqual([0, 0, 34]) else { return nil }

        // STREAMINFO packs the five-bit sample depth minus one across these bytes.
        let depth = (UInt32(header[20] & 1) << 4) + UInt32(header[21] >> 4) + 1
        return depth >= 4 ? depth : nil
    }

    private static func codingKind(for formatID: AudioFormatID) -> AudioCodingKind {
        switch formatID {
        case kAudioFormatLinearPCM, kAudioFormatAppleLossless, kAudioFormatFLAC:
            .lossless
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE,
             kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEGLayer3, kAudioFormatAC3:
            .lossy
        default:
            .unknown
        }
    }

    private static func fourCharacterCode(_ value: UInt32) -> String {
        let bytes = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        let text = String(bytes: bytes, encoding: .macOSRoman) ?? "Unknown"
        return text.allSatisfy { $0.isASCII && !$0.isWhitespace } ? text : "Unknown"
    }
}
