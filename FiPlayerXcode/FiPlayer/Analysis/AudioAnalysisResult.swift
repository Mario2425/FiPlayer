//
//  AudioAnalysisResult.swift
//  FiPlayer
//

import Foundation

struct AudioLevelMetrics: Codable, Equatable, Sendable {
    let samplePeak: Double
    let rms: Double
    let dcOffset: Double
    let clippedSampleCount: Int64
    let sampleCount: Int64

    var samplePeakDBFS: Double? {
        Self.decibels(for: samplePeak)
    }

    var rmsDBFS: Double? {
        Self.decibels(for: rms)
    }

    var crestFactorDB: Double? {
        guard samplePeak > 0, rms > 0 else { return nil }
        return 20 * log10(samplePeak / rms)
    }

    private static func decibels(for amplitude: Double) -> Double? {
        guard amplitude > 0 else { return nil }
        return 20 * log10(amplitude)
    }
}

struct AudioChannelAnalysis: Codable, Identifiable, Equatable, Sendable {
    let channelIndex: Int
    let metrics: AudioLevelMetrics
    let dynamicRange: AudioDynamicRangeMetrics

    var id: Int { channelIndex }
}

struct AudioAnalysisResult: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let url: URL
    let analyzedAt: Date
    let duration: TimeInterval
    let sampleRate: Double
    let channelCount: Int
    let frameCount: Int64
    let codecName: String
    let sourceFormatSummary: String
    let sourceBitDepth: UInt32?
    let codingKind: AudioCodingKind
    let metadata: AudioFileMetadata
    let combined: AudioLevelMetrics
    let dynamicRange: AudioDynamicRangeAnalysis
    let loudness: AudioLoudnessMetrics
    let channels: [AudioChannelAnalysis]

    init(
        id: UUID = UUID(),
        url: URL,
        analyzedAt: Date = Date(),
        duration: TimeInterval,
        sampleRate: Double,
        channelCount: Int,
        frameCount: Int64,
        codecName: String,
        sourceFormatSummary: String,
        sourceBitDepth: UInt32?,
        codingKind: AudioCodingKind,
        metadata: AudioFileMetadata = .empty,
        combined: AudioLevelMetrics,
        dynamicRange: AudioDynamicRangeAnalysis,
        loudness: AudioLoudnessMetrics = .empty,
        channels: [AudioChannelAnalysis]
    ) {
        self.id = id
        self.url = url
        self.analyzedAt = analyzedAt
        self.duration = duration
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.frameCount = frameCount
        self.codecName = codecName
        self.sourceFormatSummary = sourceFormatSummary
        self.sourceBitDepth = sourceBitDepth
        self.codingKind = codingKind
        self.metadata = metadata
        self.combined = combined
        self.dynamicRange = dynamicRange
        self.loudness = loudness
        self.channels = channels
    }

    var title: String {
        metadata.title ?? url.deletingPathExtension().lastPathComponent
    }

    var filename: String {
        url.lastPathComponent
    }

    var artistSummary: String {
        metadata.artist ?? metadata.albumArtist ?? "Unknown Artist"
    }

    var dynamicRangeSortValue: Int {
        dynamicRange.score ?? Int.min
    }

    var artistSortValue: String {
        metadata.artist ?? metadata.albumArtist ?? ""
    }

    var encoderSortValue: String {
        metadata.encoder ?? ""
    }

    var rmsSortValue: Double {
        combined.rmsDBFS ?? -.infinity
    }

    var peakSortValue: Double {
        combined.samplePeakDBFS ?? -.infinity
    }
}

enum AnalysisValueFormatter {
    static func decibels(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "-inf dBFS" }
        return String(format: "%.2f dBFS", value)
    }

    static func crestFactor(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.2f dB", value)
    }

    static func dynamicRangeScore(_ value: Int?) -> String {
        guard let value else { return "--" }
        return "DR\(value)"
    }

    static func dynamicRange(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.2f dB", value)
    }

    static func integratedLoudness(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.1f LUFS", value)
    }

    static func loudnessRange(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.1f LU", value)
    }

    static func truePeak(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.2f dBTP", value)
    }

    static func decimal(_ value: Double?, suffix: String = "") -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.2f%@", value, suffix)
    }

    static func signedAmplitude(_ value: Double) -> String {
        String(format: "%+.8f", value)
    }

    static func duration(_ duration: TimeInterval) -> String {
        let totalSeconds = max(Int(duration.rounded()), 0)
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
