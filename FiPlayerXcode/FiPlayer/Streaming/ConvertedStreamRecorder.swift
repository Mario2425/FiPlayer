//
//  ConvertedStreamRecorder.swift
//  FiPlayer
//

import AVFoundation
import AudioToolbox
import Foundation

enum ConvertedRecordingFormat: String, Equatable, Sendable {
    case flac
    case wav
    case alac
    case aac

    var fileExtension: String {
        switch self {
        case .flac: "flac"
        case .wav: "wav"
        case .alac, .aac: "m4a"
        }
    }

    var displayName: String {
        switch self {
        case .flac: "FLAC"
        case .wav: "WAV"
        case .alac: "ALAC"
        case .aac: "AAC"
        }
    }
}

struct ConvertedRecordingPreset: Equatable, Sendable {
    let format: ConvertedRecordingFormat
    let bitrateKbps: Int?

    static let recommended = ConvertedRecordingPreset(format: .flac, bitrateKbps: nil)
    static let flac = recommended
    static let wav24 = ConvertedRecordingPreset(format: .wav, bitrateKbps: nil)
    static let alac24 = ConvertedRecordingPreset(format: .alac, bitrateKbps: nil)

    static func aac(_ bitrateKbps: Int) -> ConvertedRecordingPreset {
        ConvertedRecordingPreset(format: .aac, bitrateKbps: bitrateKbps)
    }

    var detail: String {
        if let bitrateKbps { return "\(format.displayName) / \(bitrateKbps) kbps" }
        switch format {
        case .wav, .alac: return "\(format.displayName) / 24-bit"
        case .flac: return "FLAC / lossless"
        case .aac: return "AAC"
        }
    }

    func settings(sampleRate: Double, channelCount: AVAudioChannelCount) -> [String: Any] {
        var settings: [String: Any] = [
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channelCount)
        ]
        switch format {
        case .flac:
            settings[AVFormatIDKey] = kAudioFormatFLAC
            settings[AVEncoderBitDepthHintKey] = 24
        case .wav:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 24
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = false
            settings[AVLinearPCMIsNonInterleaved] = false
        case .alac:
            settings[AVFormatIDKey] = kAudioFormatAppleLossless
            settings[AVEncoderBitDepthHintKey] = 24
        case .aac:
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = (bitrateKbps ?? 256) * 1_000
            settings[AVEncoderAudioQualityKey] = AVAudioQuality.max.rawValue
        }
        return settings
    }
}

struct ProcessedRecordingSnapshot: Codable, Equatable, Sendable {
    let preampGainDB: Double
    let isPreampEnabled: Bool
    let isEqualizerEnabled: Bool
    let equalizerSampleRate: Double
    let equalizerBands: [EQBand]
}

enum ConvertedStreamRecordingError: LocalizedError, Equatable {
    case destinationExists(String)
    case formatChanged
    case noAudio
    case writeFailed(String)
    case alreadyFinished

    var errorDescription: String? {
        switch self {
        case let .destinationExists(name):
            "A file named \(name) already exists. Choose a different destination."
        case .formatChanged:
            "The stream changed sample rate or channel layout while recording."
        case .noAudio:
            "No decoded audio was received for this recording."
        case let .writeFailed(message):
            "Could not write the converted recording: \(message)"
        case .alreadyFinished:
            "This recording has already finished."
        }
    }
}

final class ConvertedStreamRecorder: @unchecked Sendable {
    private struct ProcessingEvent: Codable {
        let timestamp: Date
        let settings: ProcessedRecordingSnapshot
    }

    private struct TrackEvent: Codable {
        let timestamp: Date
        let streamTitle: String
        let artist: String?
        let title: String
    }

    private struct ConnectionEvent: Codable {
        let timestamp: Date
        let reason: String
    }

    private struct Sidecar: Codable {
        let schemaVersion: Int
        let mode: String
        let signalPath: String
        let station: String
        let requestedURL: URL
        let resolvedURL: URL
        let sourceCodec: String
        let reportedBitrateKbps: Int?
        let reportedSampleRate: Double?
        let outputFormat: String
        let outputBitrateKbps: Int?
        let processing: ProcessedRecordingSnapshot?
        let processingEvents: [ProcessingEvent]
        let decodedSampleRate: Double
        let channelCount: Int
        let framesWritten: Int64
        let startedAt: Date
        let endedAt: Date
        let audioFile: String
        let bytesWritten: Int64
        let peakDBFS: Double?
        let clippedSampleCount: Int64
        let droppedFrames: Int64
        let trackEvents: [TrackEvent]
        let connectionEvents: [ConnectionEvent]
    }

    let destinationURL: URL
    let sidecarURL: URL
    let startedAt = Date()
    let preset: ConvertedRecordingPreset
    let mode: StreamRecordingMode

    private let inspection: StreamInspection
    private let folderAccess: RecordingFolderAccess?
    private let stationName: String
    private let processingSnapshot: ProcessedRecordingSnapshot?
    private let temporaryAudioURL: URL
    private let temporarySidecarURL: URL
    private let queue = DispatchQueue(label: "FiPlayer.ConvertedStreamRecorder", qos: .utility)
    private var audioFile: AVAudioFile?
    private var sourceSampleRate: Double?
    private var sourceChannelCount: AVAudioChannelCount?
    private var framesWritten: AVAudioFramePosition = 0
    private var bytesWritten: Int64 = 0
    private var peakAmplitude: Float = 0
    private var clippedSampleCount: Int64 = 0
    private var droppedFrames: Int64 = 0
    private var trackEvents: [TrackEvent] = []
    private var connectionEvents: [ConnectionEvent] = []
    private var processingEvents: [ProcessingEvent] = []
    private var terminalError: Error?
    private var isFinished = false

    init(
        destinationURL: URL,
        stream: LiveStreamInfo,
        preset: ConvertedRecordingPreset,
        mode: StreamRecordingMode = .cleanConversion,
        processingSnapshot: ProcessedRecordingSnapshot? = nil,
        folderAccess: RecordingFolderAccess? = nil
    ) throws {
        self.destinationURL = destinationURL
        self.folderAccess = folderAccess
        self.preset = preset
        self.mode = mode
        self.processingSnapshot = processingSnapshot
        inspection = stream.inspection
        stationName = stream.stationName
        sidecarURL = destinationURL.deletingPathExtension().appendingPathExtension("json")

        let manager = FileManager.default
        guard !manager.fileExists(atPath: destinationURL.path) else {
            throw ConvertedStreamRecordingError.destinationExists(destinationURL.lastPathComponent)
        }
        guard !manager.fileExists(atPath: sidecarURL.path) else {
            throw ConvertedStreamRecordingError.destinationExists(sidecarURL.lastPathComponent)
        }

        let identifier = UUID().uuidString
        let directory = destinationURL.deletingLastPathComponent()
        temporaryAudioURL = directory.appendingPathComponent(
            ".\(destinationURL.deletingPathExtension().lastPathComponent).\(identifier).\(preset.format.fileExtension)"
        )
        temporarySidecarURL = directory.appendingPathComponent(".\(sidecarURL.lastPathComponent).\(identifier).tmp")
        if let processingSnapshot {
            processingEvents = [ProcessingEvent(timestamp: startedAt, settings: processingSnapshot)]
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        queue.async { [weak self, buffer] in
            guard let self, !self.isFinished, self.terminalError == nil else { return }
            self.appendLocked(buffer)
        }
    }

    func appendSynchronously(_ buffer: AVAudioPCMBuffer) {
        queue.sync {
            guard !isFinished, terminalError == nil else { return }
            appendLocked(buffer)
        }
    }

    func recordDroppedFrames(_ count: Int64) {
        queue.async { [weak self] in
            self?.droppedFrames += max(count, 0)
        }
    }

    func fail(_ error: Error) {
        queue.async { [weak self] in
            guard let self, self.terminalError == nil else { return }
            self.terminalError = error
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
            self.connectionEvents.append(ConnectionEvent(timestamp: Date(), reason: reason))
        }
    }

    func record(processingSnapshot: ProcessedRecordingSnapshot) {
        queue.async { [weak self] in
            guard let self, !self.isFinished,
                  self.processingEvents.last?.settings != processingSnapshot else { return }
            self.processingEvents.append(ProcessingEvent(timestamp: Date(), settings: processingSnapshot))
        }
    }

    func progress() -> StreamRecordingProgress {
        queue.sync {
            StreamRecordingProgress(
                mode: mode,
                destinationURL: destinationURL,
                startedAt: startedAt,
                bytesWritten: bytesWritten,
                discardedPartialBytes: 0,
                errorMessage: terminalError?.localizedDescription,
                isClippingDetected: clippedSampleCount > 0
            )
        }
    }

    func finish() async throws -> StreamRecordingResult {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do { continuation.resume(returning: try finalize()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    func finishSynchronously() throws -> StreamRecordingResult {
        try queue.sync { try finalize() }
    }

    func cancel() {
        queue.sync {
            guard !isFinished else { return }
            isFinished = true
            audioFile = nil
            cleanUpTemporaryFiles()
        }
    }

    private func prepareFileIfNeeded(for format: AVAudioFormat) throws {
        guard audioFile == nil else { return }
        sourceSampleRate = format.sampleRate
        sourceChannelCount = format.channelCount
        do {
            audioFile = try AVAudioFile(
                forWriting: temporaryAudioURL,
                settings: preset.settings(sampleRate: format.sampleRate, channelCount: format.channelCount),
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            throw ConvertedStreamRecordingError.writeFailed(error.localizedDescription)
        }
    }

    private func appendLocked(_ buffer: AVAudioPCMBuffer) {
        do {
            try prepareFileIfNeeded(for: buffer.format)
            guard matchesSourceFormat(buffer.format) else {
                throw ConvertedStreamRecordingError.formatChanged
            }
            measurePeak(in: buffer)
            try audioFile?.write(from: buffer)
            framesWritten += AVAudioFramePosition(buffer.frameLength)
            updateByteCount()
        } catch {
            terminalError = error
        }
    }

    private func measurePeak(in buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        for channel in 0..<Int(buffer.format.channelCount) {
            for frame in 0..<Int(buffer.frameLength) {
                let amplitude = abs(channels[channel][frame])
                peakAmplitude = max(peakAmplitude, amplitude)
                if amplitude > 1 { clippedSampleCount += 1 }
            }
        }
    }

    private func matchesSourceFormat(_ format: AVAudioFormat) -> Bool {
        sourceSampleRate == format.sampleRate && sourceChannelCount == format.channelCount
    }

    private func updateByteCount() {
        let attributes = try? FileManager.default.attributesOfItem(atPath: temporaryAudioURL.path)
        bytesWritten = (attributes?[.size] as? NSNumber)?.int64Value ?? bytesWritten
    }

    private func finalize() throws -> StreamRecordingResult {
        guard !isFinished else { throw ConvertedStreamRecordingError.alreadyFinished }
        isFinished = true
        do {
            if let terminalError { throw terminalError }
            guard let sampleRate = sourceSampleRate,
                  let channelCount = sourceChannelCount,
                  framesWritten > 0 else {
                throw ConvertedStreamRecordingError.noAudio
            }
            audioFile = nil
            updateByteCount()
            let endedAt = Date()
            let sidecar = Sidecar(
                schemaVersion: 1,
                mode: mode == .processedOutput ? "processed-output" : "clean-conversion",
                signalPath: mode == .processedOutput ? "post-preamp-and-eq" : "decoded-pcm-pre-dsp",
                station: stationName,
                requestedURL: inspection.requestedURL,
                resolvedURL: inspection.resolvedURL,
                sourceCodec: inspection.codec.rawValue,
                reportedBitrateKbps: inspection.reportedBitrateKbps,
                reportedSampleRate: inspection.reportedSampleRate,
                outputFormat: preset.format.displayName,
                outputBitrateKbps: preset.bitrateKbps,
                processing: processingSnapshot,
                processingEvents: processingEvents,
                decodedSampleRate: sampleRate,
                channelCount: Int(channelCount),
                framesWritten: framesWritten,
                startedAt: startedAt,
                endedAt: endedAt,
                audioFile: destinationURL.lastPathComponent,
                bytesWritten: bytesWritten,
                peakDBFS: peakAmplitude > 0 ? 20 * log10(Double(peakAmplitude)) : nil,
                clippedSampleCount: clippedSampleCount,
                droppedFrames: droppedFrames,
                trackEvents: trackEvents,
                connectionEvents: connectionEvents
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(sidecar).write(to: temporarySidecarURL, options: .atomic)

            let manager = FileManager.default
            guard !manager.fileExists(atPath: destinationURL.path) else {
                throw ConvertedStreamRecordingError.destinationExists(destinationURL.lastPathComponent)
            }
            guard !manager.fileExists(atPath: sidecarURL.path) else {
                throw ConvertedStreamRecordingError.destinationExists(sidecarURL.lastPathComponent)
            }
            try manager.moveItem(at: temporaryAudioURL, to: destinationURL)
            do {
                try manager.moveItem(at: temporarySidecarURL, to: sidecarURL)
            } catch {
                try? manager.removeItem(at: destinationURL)
                throw error
            }

            return StreamRecordingResult(
                mode: mode,
                audioURL: destinationURL,
                sidecarURL: sidecarURL,
                bytesWritten: bytesWritten,
                discardedPartialBytes: 0,
                duration: Double(framesWritten) / sampleRate,
                isClippingDetected: clippedSampleCount > 0
            )
        } catch let error as ConvertedStreamRecordingError {
            cleanUpTemporaryFiles()
            throw error
        } catch {
            cleanUpTemporaryFiles()
            throw ConvertedStreamRecordingError.writeFailed(error.localizedDescription)
        }
    }

    private func cleanUpTemporaryFiles() {
        audioFile = nil
        try? FileManager.default.removeItem(at: temporaryAudioURL)
        try? FileManager.default.removeItem(at: temporarySidecarURL)
    }
}
