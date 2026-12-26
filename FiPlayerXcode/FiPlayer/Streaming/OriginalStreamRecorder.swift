//
//  OriginalStreamRecorder.swift
//  FiPlayer
//

import Foundation

// Open-panel URLs arrive with security-scoped access already started by macOS.
final class RecordingFolderAccess: Sendable {
    let url: URL

    init(_ url: URL) {
        self.url = url
    }

    deinit {
        url.stopAccessingSecurityScopedResource()
    }
}

enum StreamRecordingMode: String, Equatable, Sendable {
    case original = "Original stream"
    case cleanConversion = "Clean conversion"
    case processedOutput = "Processed output"
}

struct StreamRecordingProgress: Equatable, Sendable {
    let mode: StreamRecordingMode
    let destinationURL: URL
    let startedAt: Date
    let bytesWritten: Int64
    let discardedPartialBytes: Int64
    let errorMessage: String?
    let isClippingDetected: Bool

    var elapsed: TimeInterval {
        max(Date().timeIntervalSince(startedAt), 0)
    }
}

struct StreamRecordingResult: Equatable, Sendable {
    let mode: StreamRecordingMode
    let audioURL: URL
    let sidecarURL: URL
    let bytesWritten: Int64
    let discardedPartialBytes: Int64
    let duration: TimeInterval
    let isClippingDetected: Bool
}

enum StreamRecordingState: Equatable, Sendable {
    case idle
    case recording(StreamRecordingProgress)
    case finalizing(StreamRecordingProgress)
    case completed(StreamRecordingResult)
    case failed(String)

    var isActive: Bool {
        switch self {
        case .recording, .finalizing:
            true
        case .idle, .completed, .failed:
            false
        }
    }
}

enum OriginalStreamRecordingError: LocalizedError, Equatable {
    case noHLSSegments
    case unsupportedCodec
    case destinationExists(String)
    case couldNotCreateFile(String)
    case writeFailed(String)
    case alreadyFinished

    var errorDescription: String? {
        switch self {
        case .noHLSSegments:
            "No complete HLS segments were recorded."
        case .unsupportedCodec:
            "Original-stream recording supports direct MP3, AAC, HE-AAC, FLAC, and unencrypted HLS."
        case let .destinationExists(name):
            "A file named \(name) already exists. Choose a different destination."
        case let .couldNotCreateFile(message):
            "Could not create the recording: \(message)"
        case let .writeFailed(message):
            "Could not finish the recording: \(message)"
        case .alreadyFinished:
            "This recording has already finished."
        }
    }
}

private struct OggPageAssembler {
    private static let capturePattern = Data("OggS".utf8)
    private var pending = Data()

    mutating func consume(_ data: Data) -> Data {
        pending.append(data)
        var output = Data()
        while true {
            guard synchronize(), pending.count >= 27 else { break }
            let segmentCount = Int(pending[26])
            let headerLength = 27 + segmentCount
            guard pending.count >= headerLength else { break }
            let bodyLength = pending[27..<headerLength].reduce(0) { $0 + Int($1) }
            let pageLength = headerLength + bodyLength
            guard pending.count >= pageLength else { break }
            output.append(pending.prefix(pageLength))
            pending = Data(pending.dropFirst(pageLength))
        }
        return output
    }

    mutating func endConnection() -> Int {
        let discarded = pending.count
        pending.removeAll(keepingCapacity: true)
        return discarded
    }

    private mutating func synchronize() -> Bool {
        guard !pending.starts(with: Self.capturePattern) else { return true }
        if let range = pending.range(of: Self.capturePattern) {
            let discarded = pending.distance(from: pending.startIndex, to: range.lowerBound)
            pending = Data(pending.dropFirst(discarded))
            return true
        }
        let retained = min(pending.count, Self.capturePattern.count - 1)
        if pending.count > retained {
            pending = Data(pending.suffix(retained))
        }
        return false
    }
}

private struct NativeFLACFrameAssembler {
    private static let signature = Data("fLaC".utf8)
    private var pending = Data()
    private var metadataComplete = false

    mutating func consume(_ data: Data) -> Data {
        pending.append(data)
        var output = Data()
        if !metadataComplete {
            guard let metadataLength = completeMetadataLength() else { return output }
            output.append(pending.prefix(metadataLength))
            pending = Data(pending.dropFirst(metadataLength))
            metadataComplete = true
        }

        synchronizeToFrame()
        while let nextFrame = nextFrameOffset() {
            output.append(pending.prefix(nextFrame))
            pending = Data(pending.dropFirst(nextFrame))
        }
        return output
    }

    mutating func endConnection() -> Int {
        let discarded = pending.count
        pending.removeAll(keepingCapacity: true)
        metadataComplete = false
        return discarded
    }

    private func completeMetadataLength() -> Int? {
        guard pending.count >= 4, pending.starts(with: Self.signature) else { return nil }
        var offset = 4
        while true {
            guard pending.count >= offset + 4 else { return nil }
            let isLast = pending[offset] & 0x80 != 0
            let length = (Int(pending[offset + 1]) << 16)
                | (Int(pending[offset + 2]) << 8)
                | Int(pending[offset + 3])
            offset += 4 + length
            guard pending.count >= offset else { return nil }
            if isLast { return offset }
        }
    }

    private mutating func synchronizeToFrame() {
        guard !pending.isEmpty, validHeaderLength(at: 0) == nil else { return }
        for offset in 1..<pending.count where validHeaderLength(at: offset) != nil {
            pending = Data(pending.dropFirst(offset))
            return
        }
    }

    private func nextFrameOffset() -> Int? {
        guard validHeaderLength(at: 0) != nil, pending.count > 2 else { return nil }
        for offset in 2..<pending.count where validHeaderLength(at: offset) != nil {
            return offset
        }
        return nil
    }

    private func validHeaderLength(at start: Int) -> Int? {
        guard start + 6 <= pending.count,
              pending[start] == 0xFF,
              pending[start + 1] == 0xF8 || pending[start + 1] == 0xF9 else { return nil }
        let blockSizeCode = pending[start + 2] >> 4
        let sampleRateCode = pending[start + 2] & 0x0F
        let channelAssignment = pending[start + 3] >> 4
        let sampleSizeCode = (pending[start + 3] >> 1) & 0x07
        guard blockSizeCode != 0, sampleRateCode != 15,
              channelAssignment <= 10, ![3, 7].contains(sampleSizeCode),
              pending[start + 3] & 0x01 == 0 else { return nil }

        var offset = start + 4
        guard let numberLength = utf8IntegerLength(at: offset) else { return nil }
        offset += numberLength
        if blockSizeCode == 6 { offset += 1 }
        if blockSizeCode == 7 { offset += 2 }
        if sampleRateCode == 12 { offset += 1 }
        if sampleRateCode == 13 || sampleRateCode == 14 { offset += 2 }
        guard offset < pending.count else { return nil }
        let expectedCRC = pending[offset]
        return crc8(pending[start..<offset]) == expectedCRC ? offset - start + 1 : nil
    }

    private func utf8IntegerLength(at offset: Int) -> Int? {
        guard offset < pending.count else { return nil }
        let first = pending[offset]
        let length: Int
        if first & 0x80 == 0 { length = 1 }
        else if first & 0xE0 == 0xC0 { length = 2 }
        else if first & 0xF0 == 0xE0 { length = 3 }
        else if first & 0xF8 == 0xF0 { length = 4 }
        else if first & 0xFC == 0xF8 { length = 5 }
        else if first & 0xFE == 0xFC { length = 6 }
        else if first == 0xFE { length = 7 }
        else { return nil }
        guard offset + length <= pending.count else { return nil }
        for index in 1..<length where pending[offset + index] & 0xC0 != 0x80 { return nil }
        return length
    }

    private func crc8(_ bytes: Data.SubSequence) -> UInt8 {
        var crc: UInt8 = 0
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 {
                crc = crc & 0x80 != 0 ? (crc << 1) ^ 0x07 : crc << 1
            }
        }
        return crc
    }
}

private enum OriginalStreamAssembler {
    case framed(CompressedAudioFrameAssembler)
    case nativeFLAC(NativeFLACFrameAssembler)
    case oggFLAC(OggPageAssembler)

    init(inspection: StreamInspection) throws {
        if inspection.codec == .flac {
            self = inspection.isOggFLAC ? .oggFLAC(OggPageAssembler()) : .nativeFLAC(NativeFLACFrameAssembler())
        } else {
            self = .framed(try CompressedAudioFrameAssembler(codec: inspection.codec))
        }
    }

    mutating func consume(_ data: Data) -> Data {
        switch self {
        case var .framed(assembler):
            let result = assembler.consume(data)
            self = .framed(assembler)
            return result
        case var .nativeFLAC(assembler):
            let result = assembler.consume(data)
            self = .nativeFLAC(assembler)
            return result
        case var .oggFLAC(assembler):
            let result = assembler.consume(data)
            self = .oggFLAC(assembler)
            return result
        }
    }

    mutating func endConnection() -> Int {
        switch self {
        case var .framed(assembler):
            let result = assembler.endConnection()
            self = .framed(assembler)
            return result
        case var .nativeFLAC(assembler):
            let result = assembler.endConnection()
            self = .nativeFLAC(assembler)
            return result
        case var .oggFLAC(assembler):
            let result = assembler.endConnection()
            self = .oggFLAC(assembler)
            return result
        }
    }
}

struct CompressedAudioFrameAssembler {
    private let codec: StreamCodec
    private var pending = Data()
    private var isSynchronized = false
    private var acceptsLeadingID3 = true

    init(codec: StreamCodec) throws {
        guard [.mp3, .aac, .aacPlus].contains(codec) else {
            throw OriginalStreamRecordingError.unsupportedCodec
        }
        self.codec = codec
    }

    mutating func consume(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        pending.append(data)
        var output = Data()

        if acceptsLeadingID3, codec == .mp3 {
            guard extractLeadingID3(into: &output) else { return output }
        }
        acceptsLeadingID3 = false

        while true {
            if !isSynchronized {
                guard synchronize() else { break }
            }

            guard pending.count >= minimumHeaderLength else { break }
            guard let frameLength = frameLength(at: 0) else {
                isSynchronized = false
                if !pending.isEmpty { discardPrefix(1) }
                continue
            }
            guard pending.count >= frameLength else { break }

            output.append(pending.prefix(frameLength))
            discardPrefix(frameLength)
        }

        return output
    }

    mutating func endConnection() -> Int {
        let discarded = pending.count
        pending.removeAll(keepingCapacity: true)
        isSynchronized = false
        acceptsLeadingID3 = false
        return discarded
    }

    private mutating func extractLeadingID3(into output: inout Data) -> Bool {
        let signature = Array("ID3".utf8)
        if pending.count < signature.count {
            return !Array(pending).elementsEqual(signature.prefix(pending.count))
        }
        guard Array(pending.prefix(3)) == signature else { return true }
        guard pending.count >= 10 else { return false }

        let sizeBytes = pending[6..<10]
        guard sizeBytes.allSatisfy({ $0 & 0x80 == 0 }) else {
            acceptsLeadingID3 = false
            return true
        }
        let payloadSize = sizeBytes.reduce(0) { ($0 << 7) | Int($1) }
        let footerSize = pending[5] & 0x10 == 0 ? 0 : 10
        let totalSize = 10 + payloadSize + footerSize
        guard pending.count >= totalSize else { return false }

        output.append(pending.prefix(totalSize))
        discardPrefix(totalSize)
        return true
    }

    private mutating func synchronize() -> Bool {
        var offset = 0
        while offset + 4 <= pending.count {
            guard let length = frameLength(at: offset) else {
                offset += 1
                continue
            }

            let nextOffset = offset + length
            guard nextOffset + minimumHeaderLength <= pending.count else {
                if offset > 0 { discardPrefix(offset) }
                return false
            }
            guard frameLength(at: nextOffset) != nil else {
                offset += 1
                continue
            }

            if offset > 0 { discardPrefix(offset) }
            isSynchronized = true
            return true
        }

        let retainedCount = min(pending.count, minimumHeaderLength - 1)
        if pending.count > retainedCount {
            discardPrefix(pending.count - retainedCount)
        }
        return false
    }

    private mutating func discardPrefix(_ count: Int) {
        pending = Data(pending.dropFirst(count))
    }

    private var minimumHeaderLength: Int {
        codec == .mp3 ? 4 : 7
    }

    private func frameLength(at offset: Int) -> Int? {
        switch codec {
        case .mp3:
            mp3FrameLength(at: offset)
        case .aac, .aacPlus:
            adtsFrameLength(at: offset)
        case .flac, .opus, .hls, .unknown:
            nil
        }
    }

    private func adtsFrameLength(at offset: Int) -> Int? {
        guard offset + 7 <= pending.count else { return nil }
        let first = pending[offset]
        let second = pending[offset + 1]
        guard first == 0xFF, second & 0xF6 == 0xF0 else { return nil }

        let length = (Int(pending[offset + 3] & 0x03) << 11)
            | (Int(pending[offset + 4]) << 3)
            | Int((pending[offset + 5] & 0xE0) >> 5)
        let headerLength = second & 0x01 == 0 ? 9 : 7
        guard length >= headerLength, length <= 8_192 else { return nil }
        return length
    }

    private func mp3FrameLength(at offset: Int) -> Int? {
        guard offset + 4 <= pending.count else { return nil }
        let header = (UInt32(pending[offset]) << 24)
            | (UInt32(pending[offset + 1]) << 16)
            | (UInt32(pending[offset + 2]) << 8)
            | UInt32(pending[offset + 3])
        guard header & 0xFFE0_0000 == 0xFFE0_0000 else { return nil }

        let versionBits = Int((header >> 19) & 0x03)
        let layerBits = Int((header >> 17) & 0x03)
        let bitrateIndex = Int((header >> 12) & 0x0F)
        let sampleRateIndex = Int((header >> 10) & 0x03)
        guard versionBits != 1, layerBits != 0,
              bitrateIndex > 0, bitrateIndex < 15, sampleRateIndex < 3 else { return nil }

        let isMPEG1 = versionBits == 3
        let sampleRates = versionBits == 3
            ? [44_100, 48_000, 32_000]
            : versionBits == 2 ? [22_050, 24_000, 16_000] : [11_025, 12_000, 8_000]
        let bitrate: Int
        if layerBits == 3 {
            bitrate = (isMPEG1
                ? [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448]
                : [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256])[bitrateIndex]
        } else if layerBits == 2 {
            bitrate = (isMPEG1
                ? [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384]
                : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160])[bitrateIndex]
        } else {
            bitrate = (isMPEG1
                ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
                : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160])[bitrateIndex]
        }

        let sampleRate = sampleRates[sampleRateIndex]
        let padding = Int((header >> 9) & 0x01)
        let length: Int
        if layerBits == 3 {
            length = ((12 * bitrate * 1_000 / sampleRate) + padding) * 4
        } else if layerBits == 1, !isMPEG1 {
            length = 72 * bitrate * 1_000 / sampleRate + padding
        } else {
            length = 144 * bitrate * 1_000 / sampleRate + padding
        }
        guard length >= 24, length <= 8_192 else { return nil }
        return length
    }
}

final class OriginalStreamRecorder: @unchecked Sendable {
    private struct TrackEvent: Codable {
        let timestamp: Date
        let streamTitle: String
        let artist: String?
        let title: String
    }

    private struct ConnectionEvent: Codable {
        let timestamp: Date
        let reason: String
        let discardedPartialBytes: Int
    }

    private struct Sidecar: Codable {
        let schemaVersion: Int
        let mode: String
        let station: String
        let requestedURL: URL
        let resolvedURL: URL
        let codec: String
        let reportedBitrateKbps: Int?
        let reportedSampleRate: Double?
        let startedAt: Date
        let endedAt: Date
        let audioFile: String
        let audioFiles: [String]
        let hlsPlaylists: [String]?
        let bytesWritten: Int64
        let discardedPartialBytes: Int64
        let trackEvents: [TrackEvent]
        let connectionEvents: [ConnectionEvent]
    }

    let destinationURL: URL
    let sidecarURL: URL
    let startedAt = Date()

    private let inspection: StreamInspection
    private let folderAccess: RecordingFolderAccess?
    private let stationName: String
    private let temporarySidecarURL: URL
    private let queue = DispatchQueue(label: "FiPlayer.OriginalStreamRecorder", qos: .utility)
    private var fileHandle: FileHandle?
    private var assembler: OriginalStreamAssembler?
    private var hlsArchive: HLSOriginalArchive?
    private var segmentDestinationURLs: [URL]
    private var temporaryAudioURLs: [URL]
    private let recordingIdentifier: String
    private var currentSegmentBytes: Int64 = 0
    private var needsNewFLACSegment = false
    private var bytesWritten: Int64 = 0
    private var discardedPartialBytes: Int64 = 0
    private var trackEvents: [TrackEvent] = []
    private var connectionEvents: [ConnectionEvent] = []
    private var terminalError: Error?
    private var isFinished = false

    init(destinationURL: URL, stream: LiveStreamInfo, folderAccess: RecordingFolderAccess? = nil) throws {
        self.folderAccess = folderAccess
        inspection = stream.inspection
        stationName = stream.stationName
        self.destinationURL = destinationURL
        sidecarURL = destinationURL.deletingPathExtension().appendingPathExtension("json")
        assembler = inspection.delivery == .hls ? nil : try OriginalStreamAssembler(inspection: inspection)

        let manager = FileManager.default
        guard !manager.fileExists(atPath: destinationURL.path) else {
            throw OriginalStreamRecordingError.destinationExists(destinationURL.lastPathComponent)
        }
        guard !manager.fileExists(atPath: sidecarURL.path) else {
            throw OriginalStreamRecordingError.destinationExists(sidecarURL.lastPathComponent)
        }

        recordingIdentifier = UUID().uuidString
        let directory = destinationURL.deletingLastPathComponent()
        let firstTemporaryURL = directory.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(recordingIdentifier).tmp"
        )
        temporarySidecarURL = directory.appendingPathComponent(
            ".\(sidecarURL.lastPathComponent).\(recordingIdentifier).tmp"
        )
        segmentDestinationURLs = [destinationURL]
        temporaryAudioURLs = [firstTemporaryURL]
        if inspection.delivery == .hls {
            try manager.createDirectory(at: firstTemporaryURL, withIntermediateDirectories: false)
            hlsArchive = HLSOriginalArchive(directory: firstTemporaryURL)
            return
        }
        guard manager.createFile(atPath: firstTemporaryURL.path, contents: nil) else {
            throw OriginalStreamRecordingError.couldNotCreateFile(destinationURL.lastPathComponent)
        }
        do {
            fileHandle = try FileHandle(forWritingTo: firstTemporaryURL)
        } catch {
            try? manager.removeItem(at: firstTemporaryURL)
            throw OriginalStreamRecordingError.couldNotCreateFile(error.localizedDescription)
        }
    }

    func append(_ data: Data) {
        queue.async { [weak self] in
            guard let self, !self.isFinished, self.terminalError == nil else { return }
            do {
                guard let completeFrames = self.assembler?.consume(data), !completeFrames.isEmpty else { return }
                if self.needsNewFLACSegment {
                    try self.beginNextFLACSegment()
                }
                try self.fileHandle?.write(contentsOf: completeFrames)
                self.bytesWritten += Int64(completeFrames.count)
                self.currentSegmentBytes += Int64(completeFrames.count)
            } catch {
                self.terminalError = error
            }
        }
    }

    // The HLS worker supplies one complete segment at a time; don't queue unbounded payloads.
    func appendHLSSegment(_ segment: HLSOriginalSegment) {
        queue.sync {
            guard !isFinished, terminalError == nil else { return }
            do {
                bytesWritten += Int64(try hlsArchive?.append(segment) ?? 0)
            } catch {
                terminalError = error
            }
        }
    }

    func record(metadata: ICYTrackMetadata) {
        queue.async { [weak self] in
            guard let self, !self.isFinished else { return }
            self.trackEvents.append(TrackEvent(
                timestamp: Date(),
                streamTitle: metadata.streamTitle,
                artist: metadata.artist,
                title: metadata.title
            ))
        }
    }

    func endConnection(reason: String) {
        queue.async { [weak self] in
            guard let self, !self.isFinished else { return }
            let discarded = self.assembler?.endConnection() ?? 0
            self.discardedPartialBytes += Int64(discarded)
            do {
                try self.hlsArchive?.closePart()
            } catch {
                self.terminalError = error
            }
            if self.inspection.codec == .flac, self.currentSegmentBytes > 0 {
                do {
                    try self.fileHandle?.synchronize()
                    try self.fileHandle?.close()
                    self.fileHandle = nil
                    self.needsNewFLACSegment = true
                } catch {
                    self.terminalError = error
                }
            }
            self.connectionEvents.append(ConnectionEvent(
                timestamp: Date(),
                reason: reason,
                discardedPartialBytes: discarded
            ))
        }
    }

    func progress() -> StreamRecordingProgress {
        queue.sync {
            StreamRecordingProgress(
                mode: .original,
                destinationURL: destinationURL,
                startedAt: startedAt,
                bytesWritten: bytesWritten,
                discardedPartialBytes: discardedPartialBytes,
                errorMessage: terminalError?.localizedDescription,
                isClippingDetected: false
            )
        }
    }

    func finish() async throws -> StreamRecordingResult {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    continuation.resume(returning: try finalize())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func finishSynchronously() throws -> StreamRecordingResult {
        try queue.sync {
            try finalize()
        }
    }

    func cancel() {
        queue.sync {
            guard !isFinished else { return }
            isFinished = true
            try? fileHandle?.close()
            fileHandle = nil
            for url in temporaryAudioURLs { try? FileManager.default.removeItem(at: url) }
            try? FileManager.default.removeItem(at: temporarySidecarURL)
        }
    }

    private func finalize() throws -> StreamRecordingResult {
        guard !isFinished else { throw OriginalStreamRecordingError.alreadyFinished }
        isFinished = true
        discardedPartialBytes += Int64(assembler?.endConnection() ?? 0)

        do {
            if let terminalError { throw terminalError }
            if hlsArchive != nil, bytesWritten == 0 { throw OriginalStreamRecordingError.noHLSSegments }
            try hlsArchive?.closePart()
            try fileHandle?.synchronize()
            try fileHandle?.close()
            fileHandle = nil

            let endedAt = Date()
            let audioFiles = segmentDestinationURLs.map(\.lastPathComponent)
            let sidecar = Sidecar(
                schemaVersion: 1,
                mode: "original-stream",
                station: stationName,
                requestedURL: inspection.requestedURL,
                resolvedURL: inspection.resolvedURL,
                codec: inspection.codec.rawValue,
                reportedBitrateKbps: inspection.reportedBitrateKbps,
                reportedSampleRate: inspection.reportedSampleRate,
                startedAt: startedAt,
                endedAt: endedAt,
                audioFile: destinationURL.lastPathComponent,
                audioFiles: audioFiles,
                hlsPlaylists: hlsArchive?.playlists.map { "\(destinationURL.lastPathComponent)/\($0)" },
                bytesWritten: bytesWritten,
                discardedPartialBytes: discardedPartialBytes,
                trackEvents: trackEvents,
                connectionEvents: connectionEvents
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(sidecar).write(to: temporarySidecarURL, options: .atomic)

            let manager = FileManager.default
            guard !manager.fileExists(atPath: destinationURL.path) else {
                throw OriginalStreamRecordingError.destinationExists(destinationURL.lastPathComponent)
            }
            guard !manager.fileExists(atPath: sidecarURL.path) else {
                throw OriginalStreamRecordingError.destinationExists(sidecarURL.lastPathComponent)
            }
            for destination in segmentDestinationURLs where manager.fileExists(atPath: destination.path) {
                throw OriginalStreamRecordingError.destinationExists(destination.lastPathComponent)
            }

            var movedDestinations: [URL] = []
            do {
                for (temporary, destination) in zip(temporaryAudioURLs, segmentDestinationURLs) {
                    try manager.moveItem(at: temporary, to: destination)
                    movedDestinations.append(destination)
                }
                try manager.moveItem(at: temporarySidecarURL, to: sidecarURL)
            } catch {
                for destination in movedDestinations { try? manager.removeItem(at: destination) }
                throw error
            }

            return StreamRecordingResult(
                mode: .original,
                audioURL: destinationURL,
                sidecarURL: sidecarURL,
                bytesWritten: bytesWritten,
                discardedPartialBytes: discardedPartialBytes,
                duration: max(endedAt.timeIntervalSince(startedAt), 0),
                isClippingDetected: false
            )
        } catch let error as OriginalStreamRecordingError {
            cleanUpTemporaryFiles()
            throw error
        } catch {
            cleanUpTemporaryFiles()
            throw OriginalStreamRecordingError.writeFailed(error.localizedDescription)
        }
    }

    private func cleanUpTemporaryFiles() {
        try? fileHandle?.close()
        fileHandle = nil
        for url in temporaryAudioURLs { try? FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(at: temporarySidecarURL)
    }

    private func beginNextFLACSegment() throws {
        let index = segmentDestinationURLs.count + 1
        let baseName = destinationURL.deletingPathExtension().lastPathComponent
        let fileExtension = destinationURL.pathExtension
        let destination = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(String(format: "%@.part-%03d", baseName, index))
            .appendingPathExtension(fileExtension)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw OriginalStreamRecordingError.destinationExists(destination.lastPathComponent)
        }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(
            ".\(destination.lastPathComponent).\(recordingIdentifier).tmp"
        )
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw OriginalStreamRecordingError.couldNotCreateFile(destination.lastPathComponent)
        }
        do {
            fileHandle = try FileHandle(forWritingTo: temporary)
            segmentDestinationURLs.append(destination)
            temporaryAudioURLs.append(temporary)
            currentSegmentBytes = 0
            needsNewFLACSegment = false
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}
