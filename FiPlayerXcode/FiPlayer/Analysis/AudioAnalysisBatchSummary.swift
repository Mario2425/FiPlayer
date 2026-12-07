//
//  AudioAnalysisBatchSummary.swift
//  FiPlayer
//

import Foundation

struct AudioAnalysisFailure: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let url: URL
    let message: String

    init(id: UUID = UUID(), url: URL, message: String) {
        self.id = id
        self.url = url
        self.message = message
    }
}

struct AudioAnalysisBatchSummary: Equatable, Sendable {
    let title: String
    let requestedFileCount: Int
    let results: [AudioAnalysisResult]
    let failures: [AudioAnalysisFailure]

    var successfulTrackCount: Int { results.count }
    var failedTrackCount: Int { failures.count }
    var totalDuration: TimeInterval { results.reduce(0) { $0 + $1.duration } }

    var trackDRScores: [Int] {
        results.compactMap { $0.dynamicRange.score }
    }

    var albumDRScore: Int? {
        guard !trackDRScores.isEmpty else { return nil }
        let average = Double(trackDRScores.reduce(0, +)) / Double(trackDRScores.count)
        return Int(average.rounded(.toNearestOrEven))
    }

    var minimumTrackDR: Int? { trackDRScores.min() }
    var maximumTrackDR: Int? { trackDRScores.max() }

    var averageTrackDR: Double? {
        guard !trackDRScores.isEmpty else { return nil }
        return Double(trackDRScores.reduce(0, +)) / Double(trackDRScores.count)
    }

    var sampleRates: [Int] {
        Set(results.map { Int($0.sampleRate.rounded()) }).sorted()
    }

    var sampleRateSummary: String {
        switch sampleRates.count {
        case 0:
            return "--"
        case 1:
            return "\(sampleRates[0]) Hz"
        default:
            return "Mixed (\(sampleRates.map(String.init).joined(separator: ", ")) Hz)"
        }
    }

    var codecSummary: String {
        let codecs = Set(results.map(\.codecName)).sorted()
        switch codecs.count {
        case 0:
            return "--"
        case 1:
            return codecs[0]
        default:
            return "Mixed (\(codecs.joined(separator: ", ")))"
        }
    }

    var encoderSummary: String {
        let encoders = Set(results.compactMap(\.metadata.encoder)).sorted()
        switch encoders.count {
        case 0:
            return "Not tagged"
        case 1:
            return encoders[0]
        default:
            return "Mixed (\(encoders.joined(separator: ", ")))"
        }
    }

    static func title(for urls: [URL]) -> String {
        let parentDirectories = Set(urls.map {
            $0.deletingLastPathComponent().standardizedFileURL
        })
        guard parentDirectories.count == 1, let directory = parentDirectories.first else {
            return "Audio Analysis"
        }
        let name = directory.lastPathComponent
        return name.isEmpty ? "Audio Analysis" : name
    }
}
