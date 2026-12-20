//
//  ICYAudioDemultiplexer.swift
//  FiPlayer
//

import Foundation

struct ICYDemultiplexedChunk: Equatable {
    let audio: Data
    let metadataBlocks: [Data]
}

/// Separates interleaved ICY metadata without assuming URLSession chunk boundaries.
struct ICYAudioDemultiplexer {
    private enum Phase {
        case audio
        case metadataLength
        case metadata(remaining: Int)
    }

    private let metadataInterval: Int?
    private var phase: Phase = .audio
    private var audioBytesRemaining: Int
    private var metadataBuffer = Data()

    init(metadataInterval: Int?) {
        let validInterval = metadataInterval.flatMap { $0 > 0 ? $0 : nil }
        self.metadataInterval = validInterval
        audioBytesRemaining = validInterval ?? .max
    }

    mutating func extractAudio(from data: Data) -> Data {
        consume(data).audio
    }

    mutating func consume(_ data: Data) -> ICYDemultiplexedChunk {
        guard metadataInterval != nil else {
            return ICYDemultiplexedChunk(audio: data, metadataBlocks: [])
        }

        var output = Data()
        var metadataBlocks: [Data] = []
        output.reserveCapacity(data.count)
        var offset = data.startIndex

        while offset < data.endIndex {
            switch phase {
            case .audio:
                let count = min(audioBytesRemaining, data.distance(from: offset, to: data.endIndex))
                let end = data.index(offset, offsetBy: count)
                output.append(contentsOf: data[offset..<end])
                offset = end
                audioBytesRemaining -= count
                if audioBytesRemaining == 0 {
                    phase = .metadataLength
                }

            case .metadataLength:
                let metadataBytes = Int(data[offset]) * 16
                offset = data.index(after: offset)
                if metadataBytes == 0 {
                    beginNextAudioBlock()
                } else {
                    metadataBuffer.removeAll(keepingCapacity: true)
                    metadataBuffer.reserveCapacity(metadataBytes)
                    phase = .metadata(remaining: metadataBytes)
                }

            case let .metadata(remaining):
                let count = min(remaining, data.distance(from: offset, to: data.endIndex))
                let end = data.index(offset, offsetBy: count)
                metadataBuffer.append(contentsOf: data[offset..<end])
                offset = end
                let newRemaining = remaining - count
                if newRemaining == 0 {
                    metadataBlocks.append(metadataBuffer)
                    metadataBuffer.removeAll(keepingCapacity: true)
                    beginNextAudioBlock()
                } else {
                    phase = .metadata(remaining: newRemaining)
                }
            }
        }

        return ICYDemultiplexedChunk(audio: output, metadataBlocks: metadataBlocks)
    }

    private mutating func beginNextAudioBlock() {
        audioBytesRemaining = metadataInterval ?? .max
        phase = .audio
    }
}
