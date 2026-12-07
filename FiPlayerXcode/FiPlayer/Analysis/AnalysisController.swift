//
//  AnalysisController.swift
//  FiPlayer
//

import AppKit
import Foundation

@MainActor
final class AnalysisController: ObservableObject {
    static let maximumHistoryEntryCount = 50

    @Published private(set) var results: [AudioAnalysisResult] = []
    @Published private(set) var failures: [AudioAnalysisFailure] = []
    @Published private(set) var historyEntries: [AnalysisHistoryEntry] = []
    @Published private(set) var openedHistoryEntryID: AnalysisHistoryEntry.ID?
    @Published private(set) var batchTitle = "Audio Analysis"
    @Published private(set) var isAnalyzing = false
    @Published private(set) var completedFileCount = 0
    @Published private(set) var totalFileCount = 0
    @Published private(set) var currentFileName: String?
    @Published private(set) var lastError: String?

    private var analysisTask: Task<Void, Never>?
    private var runID = UUID()
    private var fallbackBatchTitle = "Audio Analysis"
    private let historyStore: AnalysisHistoryPersisting

    init(historyStore: AnalysisHistoryPersisting = AnalysisHistoryStore()) {
        self.historyStore = historyStore
        do {
            historyEntries = try historyStore.load()
                .sorted { $0.completedAt > $1.completedAt }
                .prefix(Self.maximumHistoryEntryCount)
                .map { $0 }
        } catch {
            lastError = "Could not load analysis history: \(error.localizedDescription)"
        }
    }

    var progress: Double {
        guard totalFileCount > 0 else { return 0 }
        return Double(completedFileCount) / Double(totalFileCount)
    }

    var batchSummary: AudioAnalysisBatchSummary {
        AudioAnalysisBatchSummary(
            title: batchTitle,
            requestedFileCount: totalFileCount,
            results: results,
            failures: failures
        )
    }

    func analyze(urls: [URL]) {
        let supportedURLs = urls
            .filter { SupportedAudioFileType.type(for: $0) != nil }
            .sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        let unsupportedURLs = urls.filter { SupportedAudioFileType.type(for: $0) == nil }
        cancel()
        results.removeAll()
        failures = unsupportedURLs.map {
            AudioAnalysisFailure(url: $0, message: "Unsupported audio file type")
        }
        fallbackBatchTitle = AudioAnalysisBatchSummary.title(for: urls)
        batchTitle = fallbackBatchTitle
        openedHistoryEntryID = nil
        completedFileCount = unsupportedURLs.count
        totalFileCount = urls.count
        currentFileName = nil
        lastError = nil

        guard !supportedURLs.isEmpty else {
            lastError = "No supported audio files were selected."
            return
        }

        isAnalyzing = true
        let activeRunID = UUID()
        runID = activeRunID

        analysisTask = Task { [weak self] in
            guard let self else { return }
            for url in supportedURLs {
                guard !Task.isCancelled else { break }
                currentFileName = url.lastPathComponent

                do {
                    let operation = Task.detached(priority: .userInitiated) {
                        async let metadata = AudioMetadataReader.read(url: url)
                        return try PCMAnalyzer.analyze(
                            url: url,
                            metadata: await metadata
                        )
                    }
                    let result = try await withTaskCancellationHandler {
                        try await operation.value
                    } onCancel: {
                        operation.cancel()
                    }
                    guard !Task.isCancelled else { break }
                    results.append(result)
                    updateBatchTitle()
                    completedFileCount += 1
                } catch is CancellationError {
                    break
                } catch {
                    failures.append(AudioAnalysisFailure(
                        url: url,
                        message: error.localizedDescription
                    ))
                    completedFileCount += 1
                }
            }

            guard runID == activeRunID else { return }
            isAnalyzing = false
            currentFileName = nil
            analysisTask = nil
            archiveCurrentBatch()
        }
    }

    func cancel() {
        analysisTask?.cancel()
        analysisTask = nil
        runID = UUID()
        isAnalyzing = false
        currentFileName = nil
    }

    func clearResults() {
        results.removeAll()
        failures.removeAll()
        batchTitle = "Audio Analysis"
        fallbackBatchTitle = "Audio Analysis"
        lastError = nil
        completedFileCount = 0
        totalFileCount = 0
        openedHistoryEntryID = nil
    }

    func openHistoryEntry(_ entry: AnalysisHistoryEntry) {
        cancel()
        results = entry.results
        failures = entry.failures
        batchTitle = entry.title
        fallbackBatchTitle = entry.title
        completedFileCount = entry.results.count + entry.failures.count
        totalFileCount = entry.requestedFileCount
        lastError = nil
        openedHistoryEntryID = entry.id
    }

    func deleteHistoryEntry(id: AnalysisHistoryEntry.ID) {
        historyEntries.removeAll { $0.id == id }
        if openedHistoryEntryID == id {
            openedHistoryEntryID = nil
        }
        persistHistory()
    }

    func clearHistory() {
        historyEntries.removeAll()
        openedHistoryEntryID = nil
        persistHistory()
    }

    func exportTextReport(detailLevel: AnalysisReportDetailLevel) {
        guard !results.isEmpty else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = reportFilename(detailLevel: detailLevel)
        panel.message = "Export the current FiPlayer analysis results"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let self else { return }
                do {
                    let report = AnalysisReportFormatter.textReport(
                        results: self.results,
                        title: self.batchTitle,
                        failures: self.failures,
                        requestedFileCount: self.totalFileCount,
                        detailLevel: detailLevel
                    )
                    try report.write(to: url, atomically: true, encoding: .utf8)
                    self.lastError = nil
                } catch {
                    self.lastError = "Could not export the analysis log: \(error.localizedDescription)"
                }
            }
        }
    }

    private func reportFilename(detailLevel: AnalysisReportDetailLevel) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/:")
        let safeTitle = batchTitle
            .components(separatedBy: invalidCharacters)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = safeTitle.isEmpty ? "FiPlayer Analysis" : safeTitle
        return detailLevel == .standard
            ? "\(baseName) DR Report.txt"
            : "\(baseName) Technical Analysis.txt"
    }

    private func updateBatchTitle() {
        let albums = results.compactMap(\.metadata.album)
        guard albums.count == results.count, Set(albums).count == 1, let album = albums.first else {
            batchTitle = fallbackBatchTitle
            return
        }
        batchTitle = album
    }

    private func archiveCurrentBatch() {
        guard !results.isEmpty else { return }
        let entry = AnalysisHistoryEntry(
            title: batchTitle,
            requestedFileCount: totalFileCount,
            results: results,
            failures: failures
        )
        historyEntries.insert(entry, at: 0)
        if historyEntries.count > Self.maximumHistoryEntryCount {
            historyEntries.removeLast(historyEntries.count - Self.maximumHistoryEntryCount)
        }
        openedHistoryEntryID = entry.id
        persistHistory()
    }

    private func persistHistory() {
        do {
            try historyStore.save(historyEntries)
        } catch {
            lastError = "Could not save analysis history: \(error.localizedDescription)"
        }
    }
}
