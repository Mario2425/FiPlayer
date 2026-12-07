//
//  PCMTrackSource.swift
//  FiPlayer
//

import AVFoundation
import Foundation

struct TrackInfo: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let title: String
    let duration: TimeInterval
    let sourceFormat: AudioFormatInfo
    let processingFormat: AudioFormatInfo

    var formatSummary: String {
        sourceFormat.summary
    }
}

struct QueuedTrack: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let title: String
    let duration: TimeInterval
    let formatSummary: String

    init(id: UUID = UUID(), trackInfo: TrackInfo) {
        self.id = id
        url = trackInfo.url
        title = trackInfo.title
        duration = trackInfo.duration
        formatSummary = trackInfo.formatSummary
    }
}

final class PCMTrackSource {
    let file: AVAudioFile
    let trackInfo: TrackInfo

    init(url: URL, file: AVAudioFile) {
        self.file = file
        trackInfo = TrackInfo(
            url: url,
            title: url.deletingPathExtension().lastPathComponent,
            duration: Double(file.length) / file.processingFormat.sampleRate,
            sourceFormat: AudioFormatInfo(format: file.fileFormat),
            processingFormat: AudioFormatInfo(format: file.processingFormat)
        )
    }

    var length: AVAudioFramePosition {
        file.length
    }

    var processingSampleRate: Double {
        file.processingFormat.sampleRate
    }

    func canTransitionGaplessly(to nextSource: PCMTrackSource) -> Bool {
        file.processingFormat.isEqual(nextSource.file.processingFormat)
    }
}

protocol PCMSourceLoading {
    func load(url: URL) throws -> PCMTrackSource
}

struct SystemPCMSourceLoader: PCMSourceLoading {
    func load(url: URL) throws -> PCMTrackSource {
        guard SupportedAudioFileType.type(for: url) != nil else {
            throw PCMSourceError.unsupportedFileType(url.pathExtension)
        }

        do {
            return try PCMTrackSource(url: url, file: AVAudioFile(forReading: url))
        } catch {
            throw PCMSourceError.couldNotOpen(error)
        }
    }
}

enum PCMSourceError: LocalizedError {
    case unsupportedFileType(String)
    case couldNotOpen(Error)

    var errorDescription: String? {
        switch self {
        case let .unsupportedFileType(fileExtension):
            let suffix = fileExtension.isEmpty ? "this file" : ".\(fileExtension.lowercased()) files"
            return "FiPlayer does not support \(suffix) in this release."
        case let .couldNotOpen(error):
            return "Could not open file: \(error.localizedDescription)"
        }
    }
}
