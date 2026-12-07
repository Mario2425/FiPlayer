//
//  AnalysisHistoryStore.swift
//  FiPlayer
//

import Foundation

struct AnalysisHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let completedAt: Date
    let title: String
    let requestedFileCount: Int
    let results: [AudioAnalysisResult]
    let failures: [AudioAnalysisFailure]

    init(
        id: UUID = UUID(),
        completedAt: Date = Date(),
        title: String,
        requestedFileCount: Int,
        results: [AudioAnalysisResult],
        failures: [AudioAnalysisFailure]
    ) {
        self.id = id
        self.completedAt = completedAt
        self.title = title
        self.requestedFileCount = requestedFileCount
        self.results = results
        self.failures = failures
    }

    var summary: AudioAnalysisBatchSummary {
        AudioAnalysisBatchSummary(
            title: title,
            requestedFileCount: requestedFileCount,
            results: results,
            failures: failures
        )
    }
}

protocol AnalysisHistoryPersisting {
    func load() throws -> [AnalysisHistoryEntry]
    func save(_ entries: [AnalysisHistoryEntry]) throws
}

struct AnalysisHistoryStore: AnalysisHistoryPersisting {
    private struct Archive: Codable {
        let version: Int
        let entries: [AnalysisHistoryEntry]
    }

    private let fileURL: URL
    private let fileManager: FileManager

    init(
        fileURL: URL = URL.applicationSupportDirectory
            .appending(path: "FiPlayer", directoryHint: .isDirectory)
            .appending(path: "AnalysisHistory.json", directoryHint: .notDirectory),
        fileManager: FileManager = .default
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    func load() throws -> [AnalysisHistoryEntry] {
        guard fileManager.fileExists(atPath: fileURL.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive = try decoder.decode(Archive.self, from: Data(contentsOf: fileURL))
        guard archive.version == 1 else {
            throw AnalysisHistoryStoreError.unsupportedVersion(archive.version)
        }
        return archive.entries
    }

    func save(_ entries: [AnalysisHistoryEntry]) throws {
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Archive(version: 1, entries: entries))
        try data.write(to: fileURL, options: .atomic)
    }
}

private enum AnalysisHistoryStoreError: LocalizedError {
    case unsupportedVersion(Int)

    var errorDescription: String? {
        switch self {
        case let .unsupportedVersion(version):
            "Analysis history uses unsupported format version \(version)."
        }
    }
}
