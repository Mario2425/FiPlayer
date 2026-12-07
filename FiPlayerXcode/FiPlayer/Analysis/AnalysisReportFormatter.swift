//
//  AnalysisReportFormatter.swift
//  FiPlayer
//

import Foundation

enum AnalysisReportDetailLevel: Equatable {
    case standard
    case technical
}

enum AnalysisReportFormatter {
    static func textReport(
        results: [AudioAnalysisResult],
        title: String = "Audio Analysis",
        failures: [AudioAnalysisFailure] = [],
        requestedFileCount: Int? = nil,
        detailLevel: AnalysisReportDetailLevel = .standard
    ) -> String {
        let summary = AudioAnalysisBatchSummary(
            title: title,
            requestedFileCount: requestedFileCount ?? results.count + failures.count,
            results: results,
            failures: failures
        )
        return switch detailLevel {
        case .standard:
            standardReport(summary: summary)
        case .technical:
            technicalReport(summary: summary)
        }
    }

    private static func standardReport(summary: AudioAnalysisBatchSummary) -> String {
        var lines = [
            "FiPlayer Album Analysis",
            "Analyzed: \(summary.title)",
            "Generated: \(Date().formatted(date: .numeric, time: .standard))",
            "",
            "DR     Peak         RMS          Duration Codec    Encoder            Track",
            String(repeating: "-", count: 108)
        ]

        for result in summary.results {
            lines.append([
                padded(AnalysisValueFormatter.dynamicRangeScore(result.dynamicRange.score), width: 6),
                padded(compactDecibels(result.combined.samplePeakDBFS), width: 12),
                padded(compactDecibels(result.combined.rmsDBFS), width: 12),
                padded(AnalysisValueFormatter.duration(result.duration), width: 8),
                padded(result.codecName, width: 8),
                padded(result.metadata.encoder ?? "--", width: 18),
                reportTrackLabel(result)
            ].joined(separator: " "))
        }
        lines.append(String(repeating: "-", count: 108))
        lines.append("Tracks: \(summary.successfulTrackCount)")
        lines.append("Album DR: \(AnalysisValueFormatter.dynamicRangeScore(summary.albumDRScore))")
        lines.append("Track DR range: \(drRange(summary))")
        lines.append("Total duration: \(AnalysisValueFormatter.duration(summary.totalDuration))")
        lines.append("Sample rate: \(summary.sampleRateSummary)")
        lines.append("Codec: \(summary.codecSummary)")
        lines.append("Encoder: \(summary.encoderSummary)")
        if summary.failedTrackCount > 0 {
            lines.append("Failed files: \(summary.failedTrackCount)")
        }
        return lines.joined(separator: "\n")
    }

    private static func technicalReport(summary: AudioAnalysisBatchSummary) -> String {
        var lines = [
            "FiPlayer Technical Audio Analysis",
            "Analyzed: \(summary.title)",
            "Generated: \(Date().formatted(date: .numeric, time: .standard))",
            "Analyzer: PCM + \(DR14Analyzer.algorithmLabel) + \(R128Analyzer.algorithmLabel)",
            String(repeating: "=", count: 72),
            "",
            "BATCH SUMMARY",
            "  Requested files: \(summary.requestedFileCount)",
            "  Analyzed tracks: \(summary.successfulTrackCount)",
            "  Failed files: \(summary.failedTrackCount)",
            "  Album DR: \(AnalysisValueFormatter.dynamicRangeScore(summary.albumDRScore))",
            "  Average track DR: \(AnalysisValueFormatter.decimal(summary.averageTrackDR))",
            "  Track DR range: \(drRange(summary))",
            "  Total duration: \(AnalysisValueFormatter.duration(summary.totalDuration))",
            "  Sample rate: \(summary.sampleRateSummary)",
            "  Codec: \(summary.codecSummary)",
            "  Encoder: \(summary.encoderSummary)",
            ""
        ]

        for (index, result) in summary.results.enumerated() {
            lines.append("TRACK \(index + 1)")
            lines.append("  File: \(result.url.lastPathComponent)")
            lines.append("  Path: \(result.url.path)")
            lines.append("  Codec: \(result.codecName)")
            lines.append("  Coding: \(result.codingKind.rawValue)")
            lines.append("  Bit depth: \(result.sourceBitDepth.map { "\($0)-bit" } ?? "Unknown")")
            lines.append("  Format: \(result.sourceFormatSummary)")
            lines.append("  Duration: \(AnalysisValueFormatter.duration(result.duration))")
            lines.append("")
            lines.append("METADATA")
            lines.append("  Title: \(result.metadata.title ?? "Not tagged")")
            lines.append("  Artist: \(result.metadata.artist ?? "Not tagged")")
            lines.append("  Album: \(result.metadata.album ?? "Not tagged")")
            lines.append("  Album artist: \(result.metadata.albumArtist ?? "Not tagged")")
            lines.append("  Track: \(result.metadata.trackNumber ?? "Not tagged")")
            lines.append("  Disc: \(result.metadata.discNumber ?? "Not tagged")")
            lines.append("  Genre: \(result.metadata.genre ?? "Not tagged")")
            lines.append("  Year: \(result.metadata.year ?? "Not tagged")")
            lines.append("  Encoder: \(result.metadata.encoder ?? "Not tagged")")
            lines.append("")
            lines.append("LEVEL SUMMARY")
            lines.append("  DR score: \(AnalysisValueFormatter.dynamicRangeScore(result.dynamicRange.score))")
            lines.append("  DR average: \(AnalysisValueFormatter.dynamicRange(result.dynamicRange.averageDB))")
            lines.append("  RMS: \(AnalysisValueFormatter.decibels(result.combined.rmsDBFS))")
            lines.append("  Sample peak: \(AnalysisValueFormatter.decibels(result.combined.samplePeakDBFS))")
            lines.append("  Crest factor: \(AnalysisValueFormatter.crestFactor(result.combined.crestFactorDB))")
            lines.append("")
            lines.append("LOUDNESS")
            lines.append("  Integrated: \(AnalysisValueFormatter.integratedLoudness(result.loudness.integratedLUFS))")
            lines.append("  Loudness range: \(AnalysisValueFormatter.loudnessRange(result.loudness.loudnessRangeLU))")
            lines.append("  True peak: \(AnalysisValueFormatter.truePeak(result.loudness.truePeakDBTP))")
            lines.append("  Relative gate: \(AnalysisValueFormatter.integratedLoudness(result.loudness.relativeGateLUFS))")
            lines.append("")
            lines.append("SIGNAL DIAGNOSTICS")
            lines.append("  DC offset: \(AnalysisValueFormatter.signedAmplitude(result.combined.dcOffset))")
            lines.append("  Clipped samples: \(result.combined.clippedSampleCount)")
            lines.append("  Frames: \(result.frameCount)")
            lines.append("")
            lines.append("CHANNELS")

            for channel in result.channels {
                lines.append("  Channel \(channel.channelIndex)")
                lines.append("    RMS: \(AnalysisValueFormatter.decibels(channel.metrics.rmsDBFS))")
                lines.append("    Peak: \(AnalysisValueFormatter.decibels(channel.metrics.samplePeakDBFS))")
                let truePeak = channel.channelIndex <= result.loudness.channelTruePeakDBTP.count
                    ? result.loudness.channelTruePeakDBTP[channel.channelIndex - 1]
                    : nil
                lines.append("    True peak: \(AnalysisValueFormatter.truePeak(truePeak))")
                lines.append("    Crest factor: \(AnalysisValueFormatter.crestFactor(channel.metrics.crestFactorDB))")
                lines.append("    DR: \(AnalysisValueFormatter.dynamicRange(channel.dynamicRange.dynamicRangeDB))")
                lines.append("    DR reference peak: \(AnalysisValueFormatter.decibels(channel.dynamicRange.referencePeakDBFS))")
                lines.append("    DR loud-block RMS: \(AnalysisValueFormatter.decibels(channel.dynamicRange.loudRMSDBFS))")
                lines.append("    DR blocks: \(channel.dynamicRange.selectedBlockCount) of \(channel.dynamicRange.blockCount)")
                lines.append("    DC offset: \(AnalysisValueFormatter.signedAmplitude(channel.metrics.dcOffset))")
                lines.append("    Clipped samples: \(channel.metrics.clippedSampleCount)")
            }

            lines.append("")
            lines.append(String(repeating: "-", count: 72))
            lines.append("")
        }

        if !summary.failures.isEmpty {
            lines.append("FAILED FILES")
            for failure in summary.failures {
                lines.append("  \(failure.url.lastPathComponent): \(failure.message)")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    private static func drRange(_ summary: AudioAnalysisBatchSummary) -> String {
        guard let minimum = summary.minimumTrackDR, let maximum = summary.maximumTrackDR else {
            return "--"
        }
        return "DR\(minimum)-DR\(maximum)"
    }

    private static func reportTrackLabel(_ result: AudioAnalysisResult) -> String {
        guard let artist = result.metadata.artist else { return result.title }
        return "\(artist) - \(result.title)"
    }

    private static func compactDecibels(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "-inf dBFS" }
        return String(format: "%.2f dBFS", value)
    }

    private static func padded(_ value: String, width: Int) -> String {
        let clipped = String(value.prefix(width))
        return clipped.padding(toLength: width, withPad: " ", startingAt: 0)
    }
}
