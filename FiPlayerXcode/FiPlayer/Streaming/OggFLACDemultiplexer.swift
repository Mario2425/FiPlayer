//
//  OggFLACDemultiplexer.swift
//  FiPlayer
//

import Foundation

struct OggFLACDemultiplexer {
    private static let capturePattern = Data("OggS".utf8)
    private static let mappingSignature = Data([0x7F]) + Data("FLAC".utf8)
    private static let nativeSignature = Data("fLaC".utf8)

    private var pending = Data()
    private var packet = Data()
    private var streamSerial: UInt32?
    private var hasIdentificationHeader = false

    static func recognizes(_ data: Data) -> Bool {
        var demultiplexer = Self()
        guard let output = try? demultiplexer.consume(data) else { return false }
        return output.starts(with: nativeSignature)
    }

    mutating func consume(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return Data() }
        pending.append(data)
        var output = Data()

        while true {
            guard synchronize() else { break }
            guard pending.count >= 27 else { break }
            guard pending[4] == 0 else { throw OggFLACError.unsupportedOggVersion }

            let segmentCount = Int(pending[26])
            let headerLength = 27 + segmentCount
            guard pending.count >= headerLength else { break }
            let segmentSizes = pending[27..<headerLength].map(Int.init)
            let bodyLength = segmentSizes.reduce(0, +)
            let pageLength = headerLength + bodyLength
            guard pending.count >= pageLength else { break }

            let headerType = pending[5]
            let serial = littleEndianUInt32(at: 14)
            if streamSerial == nil {
                streamSerial = serial
            }

            if serial == streamSerial {
                try processPage(
                    headerType: headerType,
                    segmentSizes: segmentSizes,
                    bodyStart: headerLength,
                    output: &output
                )
            }
            discardPrefix(pageLength)
        }

        return output
    }

    private mutating func processPage(
        headerType: UInt8,
        segmentSizes: [Int],
        bodyStart: Int,
        output: inout Data
    ) throws {
        let continuesPacket = headerType & 0x01 != 0
        if !continuesPacket, !packet.isEmpty {
            packet.removeAll(keepingCapacity: true)
        }
        var discardsUnknownContinuation = continuesPacket && packet.isEmpty
        var offset = bodyStart

        for segmentSize in segmentSizes {
            let end = offset + segmentSize
            if !discardsUnknownContinuation {
                packet.append(pending[offset..<end])
            }
            offset = end

            guard segmentSize < 255 else { continue }
            if discardsUnknownContinuation {
                discardsUnknownContinuation = false
                continue
            }
            try processCompletePacket(output: &output)
            packet.removeAll(keepingCapacity: true)
        }
    }

    private mutating func processCompletePacket(output: inout Data) throws {
        if !hasIdentificationHeader {
            guard packet.starts(with: Self.mappingSignature), packet.count >= 13 else {
                throw OggFLACError.notFLAC
            }
            guard packet[5] == 1 else { throw OggFLACError.unsupportedMappingVersion }
            guard packet[9..<13].elementsEqual(Self.nativeSignature) else {
                throw OggFLACError.invalidIdentificationHeader
            }
            hasIdentificationHeader = true
            output.append(packet.dropFirst(9))
            return
        }

        output.append(packet)
    }

    private mutating func synchronize() -> Bool {
        guard !pending.starts(with: Self.capturePattern) else { return true }
        if let range = pending.range(of: Self.capturePattern) {
            discardPrefix(pending.distance(from: pending.startIndex, to: range.lowerBound))
            return true
        }

        let retainedCount = min(pending.count, Self.capturePattern.count - 1)
        if pending.count > retainedCount {
            discardPrefix(pending.count - retainedCount)
        }
        return false
    }

    private func littleEndianUInt32(at offset: Int) -> UInt32 {
        UInt32(pending[offset])
            | (UInt32(pending[offset + 1]) << 8)
            | (UInt32(pending[offset + 2]) << 16)
            | (UInt32(pending[offset + 3]) << 24)
    }

    private mutating func discardPrefix(_ count: Int) {
        pending = Data(pending.dropFirst(count))
    }
}

enum OggFLACError: LocalizedError, Equatable {
    case unsupportedOggVersion
    case notFLAC
    case unsupportedMappingVersion
    case invalidIdentificationHeader

    var errorDescription: String? {
        switch self {
        case .unsupportedOggVersion:
            "The stream uses an unsupported Ogg container version."
        case .notFLAC:
            "The Ogg stream does not contain FLAC audio."
        case .unsupportedMappingVersion:
            "The stream uses an unsupported Ogg FLAC mapping version."
        case .invalidIdentificationHeader:
            "The Ogg FLAC identification header is invalid."
        }
    }
}
