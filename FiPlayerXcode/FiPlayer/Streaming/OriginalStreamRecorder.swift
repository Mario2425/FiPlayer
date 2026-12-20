//
//  OriginalStreamRecorder.swift
//  FiPlayer
//

import Foundation

struct OriginalStreamRecordingProgress: Equatable, Sendable {
    let destinationURL: URL
    let startedAt: Date
    let bytesWritten: Int64
    let discardedPartialBytes: Int64
    let errorMessage: String?

    var elapsed: TimeInterval {
        max(Date().timeIntervalSince(startedAt), 0)
    }
}

struct OriginalStreamRecordingResult: Equatable, Sendable {
    let audioURL: URL
    let sidecarURL: URL
    let bytesWritten: Int64
    let discardedPartialBytes: Int64
    let duration: TimeInterval
}

enum OriginalStreamRecordingState: Equatable, Sendable {
    case idle
    case recording(OriginalStreamRecordingProgress)
    case finalizing(OriginalStreamRecordingProgress)
    case completed(OriginalStreamRecordingResult)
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
    case unsupportedCodec
    case destinationExists(String)
    case couldNotCreateFile(String)
    case writeFailed(String)
    case alreadyFinished

    var errorDescription: String? {
        switch self {
        case .unsupportedCodec:
            "Original-stream recording supports direct MP3, AAC, and HE-AAC streams."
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
        case .flac, .hls, .unknown:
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
        let bytesWritten: Int64
        let discardedPartialBytes: Int64
        let trackEvents: [TrackEvent]
        let connectionEvents: [ConnectionEvent]
    }

    let destinationURL: URL
    let sidecarURL: URL
    let startedAt = Date()

    private let inspection: StreamInspection
    private let stationName: String
    private let temporaryAudioURL: URL
    private let temporarySidecarURL: URL
    private let queue = DispatchQueue(label: "FiPlayer.OriginalStreamRecorder", qos: .utility)
    private var fileHandle: FileHandle?
    private var assembler: CompressedAudioFrameAssembler
    private var bytesWritten: Int64 = 0
    private var discardedPartialBytes: Int64 = 0
    private var trackEvents: [TrackEvent] = []
    private var connectionEvents: [ConnectionEvent] = []
    private var terminalError: Error?
    private var isFinished = false

    init(destinationURL: URL, stream: LiveStreamInfo) throws {
        inspection = stream.inspection
        stationName = stream.stationName
        self.destinationURL = destinationURL
        sidecarURL = destinationURL.deletingPathExtension().appendingPathExtension("json")
        assembler = try CompressedAudioFrameAssembler(codec: stream.inspection.codec)

        let manager = FileManager.default
        guard !manager.fileExists(atPath: destinationURL.path) else {
            throw OriginalStreamRecordingError.destinationExists(destinationURL.lastPathComponent)
        }
        guard !manager.fileExists(atPath: sidecarURL.path) else {
            throw OriginalStreamRecordingError.destinationExists(sidecarURL.lastPathComponent)
        }

        let identifier = UUID().uuidString
        let directory = destinationURL.deletingLastPathComponent()
        temporaryAudioURL = directory.appendingPathComponent(".\(destinationURL.lastPathComponent).\(identifier).tmp")
        temporarySidecarURL = directory.appendingPathComponent(".\(sidecarURL.lastPathComponent).\(identifier).tmp")
        guard manager.createFile(atPath: temporaryAudioURL.path, contents: nil) else {
            throw OriginalStreamRecordingError.couldNotCreateFile(destinationURL.lastPathComponent)
        }
        do {
            fileHandle = try FileHandle(forWritingTo: temporaryAudioURL)
        } catch {
            try? manager.removeItem(at: temporaryAudioURL)
            throw OriginalStreamRecordingError.couldNotCreateFile(error.localizedDescription)
        }
    }

    func append(_ data: Data) {
        queue.async { [weak self] in
            guard let self, !self.isFinished, self.terminalError == nil else { return }
            do {
                let completeFrames = self.assembler.consume(data)
                guard !completeFrames.isEmpty else { return }
                try self.fileHandle?.write(contentsOf: completeFrames)
                self.bytesWritten += Int64(completeFrames.count)
            } catch {
                self.terminalError = error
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
            let discarded = self.assembler.endConnection()
            self.discardedPartialBytes += Int64(discarded)
            self.connectionEvents.append(ConnectionEvent(
                timestamp: Date(),
                reason: reason,
                discardedPartialBytes: discarded
            ))
        }
    }

    func progress() -> OriginalStreamRecordingProgress {
        queue.sync {
            OriginalStreamRecordingProgress(
                destinationURL: destinationURL,
                startedAt: startedAt,
                bytesWritten: bytesWritten,
                discardedPartialBytes: discardedPartialBytes,
                errorMessage: terminalError?.localizedDescription
            )
        }
    }

    func finish() async throws -> OriginalStreamRecordingResult {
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

    func finishSynchronously() throws -> OriginalStreamRecordingResult {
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
            try? FileManager.default.removeItem(at: temporaryAudioURL)
            try? FileManager.default.removeItem(at: temporarySidecarURL)
        }
    }

    private func finalize() throws -> OriginalStreamRecordingResult {
        guard !isFinished else { throw OriginalStreamRecordingError.alreadyFinished }
        isFinished = true
        discardedPartialBytes += Int64(assembler.endConnection())

        do {
            if let terminalError { throw terminalError }
            try fileHandle?.synchronize()
            try fileHandle?.close()
            fileHandle = nil

            let endedAt = Date()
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
            try manager.moveItem(at: temporaryAudioURL, to: destinationURL)
            do {
                try manager.moveItem(at: temporarySidecarURL, to: sidecarURL)
            } catch {
                try? manager.removeItem(at: destinationURL)
                throw error
            }

            return OriginalStreamRecordingResult(
                audioURL: destinationURL,
                sidecarURL: sidecarURL,
                bytesWritten: bytesWritten,
                discardedPartialBytes: discardedPartialBytes,
                duration: max(endedAt.timeIntervalSince(startedAt), 0)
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
        try? FileManager.default.removeItem(at: temporaryAudioURL)
        try? FileManager.default.removeItem(at: temporarySidecarURL)
    }
}
