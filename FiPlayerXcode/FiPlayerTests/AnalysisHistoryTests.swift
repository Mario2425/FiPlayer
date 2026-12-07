//
//  AnalysisHistoryTests.swift
//  FiPlayerTests
//

import AVFoundation
import Foundation
import Testing
@testable import FiPlayer

struct AnalysisHistoryTests {
    @Test func storeRoundTripsCompleteAnalysisData() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AnalysisHistoryStore(fileURL: directory.appendingPathComponent("history.json"))
        let entry = historyEntry(index: 1)

        try store.save([entry])
        let restored = try store.load()

        #expect(restored == [entry])
        #expect(restored[0].results[0].loudness.integratedLUFS == -14)
        #expect(restored[0].results[0].loudness.truePeakDBTP == -0.8)
    }

    @Test func unsupportedArchiveVersionIsRejected() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerHistoryVersionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.json")
        try Data(#"{"entries":[],"version":2}"#.utf8).write(to: url)
        let store = AnalysisHistoryStore(fileURL: url)

        #expect(throws: (any Error).self) {
            try store.load()
        }
    }

    @Test @MainActor func controllerKeepsNewestEntriesAndCanReopenAndDelete() {
        let entries = (0..<55).map(historyEntry(index:))
        let store = MemoryHistoryStore(entries: entries)
        let controller = AnalysisController(historyStore: store)

        #expect(controller.historyEntries.count == AnalysisController.maximumHistoryEntryCount)
        #expect(controller.historyEntries.first?.title == "Session 54")
        #expect(controller.historyEntries.last?.title == "Session 5")

        let entry = controller.historyEntries[3]
        controller.openHistoryEntry(entry)
        #expect(controller.batchTitle == entry.title)
        #expect(controller.results == entry.results)
        #expect(controller.openedHistoryEntryID == entry.id)

        controller.deleteHistoryEntry(id: entry.id)
        #expect(!controller.historyEntries.contains { $0.id == entry.id })
        #expect(controller.openedHistoryEntryID == nil)
        #expect(store.savedEntries == controller.historyEntries)

        controller.clearHistory()
        #expect(controller.historyEntries.isEmpty)
        #expect(store.savedEntries?.isEmpty == true)
    }

    @Test @MainActor func completedControllerRunIsArchivedAutomatically() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerHistoryRunTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("History.wav")
        try writeSilentWAV(to: audioURL, duration: 0.5)
        let store = MemoryHistoryStore()
        let controller = AnalysisController(historyStore: store)

        controller.analyze(urls: [audioURL])
        while controller.isAnalyzing {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(controller.results.count == 1)
        #expect(controller.historyEntries.count == 1)
        #expect(controller.historyEntries[0].results == controller.results)
        #expect(controller.openedHistoryEntryID == controller.historyEntries[0].id)
        #expect(store.savedEntries == controller.historyEntries)
    }

    private func historyEntry(index: Int) -> AnalysisHistoryEntry {
        let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
        let level = AudioLevelMetrics(
            samplePeak: 0.9,
            rms: 0.2,
            dcOffset: 0,
            clippedSampleCount: 0,
            sampleCount: 48_000
        )
        let drChannel = AudioDynamicRangeMetrics(
            dynamicRangeDB: 12,
            referencePeakDBFS: -0.9,
            loudRMSDBFS: -13,
            blockCount: 4,
            selectedBlockCount: 1
        )
        let result = AudioAnalysisResult(
            id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1))!,
            url: URL(fileURLWithPath: "/Music/Session \(index)/Track.wav"),
            analyzedAt: date,
            duration: 60,
            sampleRate: 48_000,
            channelCount: 2,
            frameCount: 2_880_000,
            codecName: "PCM",
            sourceFormatSummary: "PCM / 24-bit / 48000 Hz / 2 ch",
            sourceBitDepth: 24,
            codingKind: .lossless,
            metadata: AudioFileMetadata(
                title: "Track",
                artist: "Artist",
                album: "Session \(index)",
                encoder: "Reference Encoder"
            ),
            combined: level,
            dynamicRange: AudioDynamicRangeAnalysis(
                score: 12,
                averageDB: 12,
                blockDuration: 3,
                channels: [drChannel, drChannel]
            ),
            loudness: AudioLoudnessMetrics(
                integratedLUFS: -14,
                loudnessRangeLU: 6,
                truePeakDBTP: -0.8,
                relativeGateLUFS: -24,
                channelTruePeakDBTP: [-0.8, -1.1]
            ),
            channels: [
                AudioChannelAnalysis(channelIndex: 1, metrics: level, dynamicRange: drChannel),
                AudioChannelAnalysis(channelIndex: 2, metrics: level, dynamicRange: drChannel)
            ]
        )
        return AnalysisHistoryEntry(
            id: UUID(uuidString: String(format: "10000000-0000-0000-0000-%012d", index + 1))!,
            completedAt: date,
            title: "Session \(index)",
            requestedFileCount: 2,
            results: [result],
            failures: [
                AudioAnalysisFailure(
                    url: URL(fileURLWithPath: "/Music/Session \(index)/Broken.flac"),
                    message: "Could not decode"
                )
            ]
        )
    }

    private func writeSilentWAV(
        to url: URL,
        duration: TimeInterval
    ) throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let frameCount = AVAudioFrameCount(duration * format.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}

private final class MemoryHistoryStore: AnalysisHistoryPersisting {
    var entries: [AnalysisHistoryEntry]
    private(set) var savedEntries: [AnalysisHistoryEntry]?

    init(entries: [AnalysisHistoryEntry] = []) {
        self.entries = entries
    }

    func load() throws -> [AnalysisHistoryEntry] {
        entries
    }

    func save(_ entries: [AnalysisHistoryEntry]) throws {
        self.entries = entries
        savedEntries = entries
    }
}
