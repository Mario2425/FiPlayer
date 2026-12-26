import AVFoundation
import Foundation
import opus

final class OggOpusDecoder: RadioAudioDecoding {
    var onFormat: ((AVAudioFormat) -> Void)?
    var onPCMBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onPacketTiming: ((Int, Double) -> Void)?

    private var pending = Data()
    private var packet = Data()
    private var serial: UInt32?
    private var nextSequence: UInt32 = 0
    private var decoder: OpaquePointer?
    private var outputFormat: AVAudioFormat?
    private var samples = [Float](repeating: 0, count: 2 * 5_760)
    private var needsTags = true
    private var preSkip = 0
    private var gain: Float = 1
    private var decodedFrames: Int64 = 0
    private var granuleOffset: Int64?
    private var reportedFormat: AVAudioFormat?

    private static let opusHead = Data("OpusHead".utf8)
    private static let ogg = Data("OggS".utf8)
    private static let crcTable = (0..<256).map { index -> UInt32 in
        var value = UInt32(index) << 24
        for _ in 0..<8 {
            value = value & 0x8000_0000 != 0 ? (value << 1) ^ 0x04C1_1DB7 : value << 1
        }
        return value
    }

    deinit {
        if let decoder { opus_decoder_destroy(decoder) }
    }

    static func recognizes(_ data: Data) -> Bool {
        guard data.starts(with: ogg), data.count >= 28 else { return false }
        let bytes = data.prefix(283)
        let start = bytes.startIndex
        let body = 27 + Int(bytes[start + 26])
        return bytes[start + 5] & 0x02 != 0 && data.dropFirst(body).starts(with: opusHead)
    }

    func append(_ data: Data) throws {
        pending.append(data)
        while pending.count >= 27 {
            guard pending.starts(with: Self.ogg), pending[4] == 0 else {
                throw OggOpusError.invalidPage
            }
            let headerLength = 27 + Int(pending[26])
            guard pending.count >= headerLength else { return }
            let lacing = Array(pending[27..<headerLength])
            let pageLength = headerLength + lacing.reduce(0) { $0 + Int($1) }
            guard pending.count >= pageLength else { return }
            let page = pending.prefix(pageLength)
            try process(page, lacing: lacing, headerLength: headerLength)
            pending = Data(pending.dropFirst(pageLength))
        }
    }

    private func process(_ page: Data, lacing: [UInt8], headerLength: Int) throws {
        let flags = page[5]
        let pageSerial = UInt32(littleEndian(page, at: 14, count: 4))
        let sequence = UInt32(littleEndian(page, at: 18, count: 4))
        if serial == nil {
            guard Self.recognizes(page) else { throw OggOpusError.invalidHeader }
            serial = pageSerial
            nextSequence = sequence
            needsTags = true
            decodedFrames = 0
            granuleOffset = nil
        }
        guard serial == pageSerial else { return }
        guard sequence == nextSequence else { throw StreamError.connectionEnded }
        nextSequence &+= 1
        var crc: UInt32 = 0
        for (index, byte) in page.enumerated() {
            let value: UInt8 = (22..<26).contains(index) ? 0 : byte
            crc = (crc << 8) ^ Self.crcTable[Int(UInt8(truncatingIfNeeded: crc >> 24) ^ value)]
        }
        guard crc == littleEndian(page, at: 22, count: 4),
              (flags & 1 != 0) == !packet.isEmpty else { throw OggOpusError.invalidPage }

        let isEnd = flags & 4 != 0
        let granule = Int64(bitPattern: littleEndian(page, at: 6, count: 8))
        let beforePage = decodedFrames
        var buffers: [AVAudioPCMBuffer] = []
        var offset = headerLength
        for size in lacing {
            let end = offset + Int(size)
            guard packet.count + Int(size) <= 1_048_576 else { throw OggOpusError.invalidPacket }
            packet.append(page[offset..<end])
            offset = end
            if size < 255 {
                if let buffer = try decodePacket() {
                    buffers.append(buffer)
                    decodedFrames += Int64(buffer.frameLength)
                }
                packet.removeAll(keepingCapacity: true)
            }
        }

        if !buffers.isEmpty {
            guard granule >= 0 else { throw OggOpusError.invalidPage }
            if granuleOffset == nil {
                guard isEnd || granule >= decodedFrames else { throw OggOpusError.invalidPage }
                granuleOffset = max(0, granule - decodedFrames)
            }
            let pageEnd = granule - (granuleOffset ?? 0)
            guard isEnd ? pageEnd >= beforePage && pageEnd <= decodedFrames : pageEnd == decodedFrames else {
                throw OggOpusError.invalidPage
            }
            var remaining = pageEnd - beforePage
            for buffer in buffers {
                let count = min(Int(remaining), Int(buffer.frameLength))
                remaining -= Int64(count)
                publish(buffer, frameCount: count)
            }
        }
        if isEnd {
            guard packet.isEmpty, !needsTags, preSkip == 0 else { throw OggOpusError.invalidPage }
            serial = nil
            if let decoder { opus_decoder_destroy(decoder) }
            decoder = nil
            outputFormat = nil
        }
    }

    private func decodePacket() throws -> AVAudioPCMBuffer? {
        guard let decoder, let outputFormat else {
            try configure()
            return nil
        }
        if needsTags {
            guard packet.starts(with: Data("OpusTags".utf8)), packet.count >= 16 else {
                throw OggOpusError.invalidHeader
            }
            needsTags = false
            return nil
        }
        guard !packet.isEmpty else { throw OggOpusError.invalidPacket }
        let frames = packet.withUnsafeBytes { bytes in
            opus_decode_float(decoder, bytes.bindMemory(to: UInt8.self).baseAddress,
                              Int32(bytes.count), &samples, 5_760, 0)
        }
        guard frames > 0,
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames)),
              let channels = output.floatChannelData else {
            throw OggOpusError.invalidPacket
        }
        let count = Int(outputFormat.channelCount)
        for channel in 0..<count {
            for frame in 0..<Int(frames) {
                channels[channel][frame] = samples[frame * count + channel]
            }
        }
        output.frameLength = AVAudioFrameCount(frames)
        onPacketTiming?(packet.count, Double(frames) / outputFormat.sampleRate)
        return output
    }

    private func configure() throws {
        guard packet.count >= 19, packet.starts(with: Self.opusHead), packet[8] == 1 else {
            throw OggOpusError.invalidHeader
        }
        let channels = UInt32(packet[9])
        guard (1...2).contains(channels), packet[18] == 0 else {
            throw OggOpusError.unsupportedChannels
        }
        preSkip = Int(littleEndian(packet, at: 10, count: 2))
        let gainQ8 = Int16(bitPattern: UInt16(littleEndian(packet, at: 16, count: 2)))
        gain = pow(10, Float(gainQ8) / (20 * 256))
        guard let output = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: channels),
              let decoder = opus_decoder_create(48_000, Int32(channels), nil) else {
            throw OggOpusError.unsupportedDecoder
        }
        self.decoder = decoder
        outputFormat = output
    }

    private func publish(_ buffer: AVAudioPCMBuffer, frameCount: Int) {
        let skipped = min(preSkip, frameCount)
        preSkip -= skipped
        let audible = frameCount - skipped
        guard audible > 0, let channels = buffer.floatChannelData else { return }
        if skipped > 0 || gain != 1 {
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = channels[channel]
                for frame in 0..<audible {
                    samples[frame] = samples[frame + skipped] * gain
                }
            }
        }
        buffer.frameLength = AVAudioFrameCount(audible)
        if reportedFormat != buffer.format {
            reportedFormat = buffer.format
            onFormat?(buffer.format)
        }
        onPCMBuffer?(buffer)
    }

    private func littleEndian(_ data: Data, at offset: Int, count: Int) -> UInt64 {
        (0..<count).reduce(0) { $0 | (UInt64(data[offset + $1]) << ($1 * 8)) }
    }
}

enum OggOpusError: LocalizedError, Equatable {
    case invalidPage, invalidHeader, unsupportedChannels, unsupportedDecoder, invalidPacket

    var errorDescription: String? {
        switch self {
        case .invalidPage: "The Ogg Opus stream contains an invalid page."
        case .invalidHeader: "The Ogg Opus stream is missing a valid identification or tags header."
        case .unsupportedChannels: "FiPlayer supports mono and stereo Ogg Opus streams."
        case .unsupportedDecoder: "FiPlayer could not open the Opus decoder."
        case .invalidPacket: "An Opus packet could not be decoded."
        }
    }
}
