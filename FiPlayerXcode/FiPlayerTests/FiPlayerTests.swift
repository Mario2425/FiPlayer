//
//  FiPlayerTests.swift
//  FiPlayerTests
//
//  Created by Cem Demir Umurbek on 14.06.2026.
//

import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import FiPlayer

struct FiPlayerTests {
    @Test func audioFormatInfoDescribesIntegerPCM() throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 96_000,
            channels: 2,
            interleaved: true
        ))

        let info = AudioFormatInfo(format: format)

        #expect(info.formatName == "PCM")
        #expect(info.bitDepth == 16)
        #expect(info.sampleRate == 96_000)
        #expect(info.channelCount == 2)
        #expect(info.isInterleaved)
        #expect(info.codingKind == .lossless)
        #expect(info.summary == "PCM / 16-bit / 96000 Hz / 2 ch")
    }

    @Test func metadataReaderNormalizesCommonID3AndITunesFields() {
        let trackAtom = Data([0, 0, 0, 3, 0, 10, 0, 0])
        let fields = [
            RawAudioMetadataField(
                identifiers: ["common/title"],
                value: "  Test Track  ",
                data: nil
            ),
            RawAudioMetadataField(
                identifiers: ["org.id3/TPE1"],
                value: "Test Artist",
                data: nil
            ),
            RawAudioMetadataField(
                identifiers: ["itsk/%A9alb"],
                value: "Test Album",
                data: nil
            ),
            RawAudioMetadataField(
                identifiers: ["itsk/trkn"],
                value: nil,
                data: trackAtom
            ),
            RawAudioMetadataField(
                identifiers: ["org.id3/TSSE"],
                value: "Reference Encoder 1.0",
                data: nil
            )
        ]

        let metadata = AudioMetadataReader.metadata(from: fields)

        #expect(metadata.title == "Test Track")
        #expect(metadata.artist == "Test Artist")
        #expect(metadata.album == "Test Album")
        #expect(metadata.trackNumber == "3/10")
        #expect(metadata.encoder == "Reference Encoder 1.0")
        #expect(metadata.discNumber == nil)
    }

    @Test func playbackStatesHaveStableUserFacingDescriptions() {
        #expect(PlaybackState.idle.statusText == "Ready")
        #expect(PlaybackState.ready.statusText == "Loaded")
        #expect(PlaybackState.playing.statusText == "Playing")
        #expect(PlaybackState.reconnecting(attempt: 2, maximum: 5).statusText == "Reconnecting 2/5")
        #expect(PlaybackState.failed("Disconnected").statusText == "Disconnected")
    }

    @Test func deviceSampleRateSupportHandlesRangesAndDiscreteRates() {
        let device = AudioOutputDevice(
            id: AudioObjectID(42),
            uid: "test-device",
            name: "Test DAC",
            nominalSampleRate: 48_000,
            actualSampleRate: 48_000,
            channelCount: 2,
            bufferFrameSize: 256,
            availableSampleRateRanges: [44_100...44_100, 48_000...192_000],
            hogModePID: -1,
            isDefault: true
        )

        #expect(device.supports(sampleRate: 44_100))
        #expect(device.supports(sampleRate: 96_000))
        #expect(!device.supports(sampleRate: 32_000))
    }

    @Test func firstReleaseAudioFilePolicyIsExplicit() {
        #expect(SupportedAudioFileType.supportedExtensions == [
            "aac", "aif", "aifc", "aiff", "flac", "m4a", "mp3", "wav"
        ])
        #expect(SupportedAudioFileType.type(for: URL(fileURLWithPath: "/Music/Track.FLAC")) == .flac)
        #expect(SupportedAudioFileType.type(for: URL(fileURLWithPath: "/Music/Track.dsf")) == nil)
        #expect(SupportedAudioFileType.type(for: URL(fileURLWithPath: "/Music/Track.iso")) == nil)
    }

    @Test func sourceLoaderRejectsUnimplementedFormatsBeforeDecoding() {
        #expect(throws: PCMSourceError.self) {
            try SystemPCMSourceLoader().load(url: URL(fileURLWithPath: "/Music/Album.dsf"))
        }
    }

    @Test @MainActor func audioPreferencesPersistAcrossInstances() throws {
        let suiteName = "FiPlayerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let preferences = AudioPreferences(defaults: defaults)
        #expect(preferences.automaticallyMatchesSampleRate)

        preferences.preferredOutputDeviceUID = "test-dac"
        preferences.requestsExclusiveMode = true
        preferences.automaticallyMatchesSampleRate = false

        let restored = AudioPreferences(defaults: defaults)
        #expect(restored.preferredOutputDeviceUID == "test-dac")
        #expect(restored.requestsExclusiveMode)
        #expect(!restored.automaticallyMatchesSampleRate)
    }

    @Test @MainActor func playbackQueueCanReplaceAppendAndClearTracks() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerQueueTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let firstURL = temporaryDirectory.appendingPathComponent("First.wav")
        let secondURL = temporaryDirectory.appendingPathComponent("Second.wav")
        try writeSilentWAV(to: firstURL, duration: 0.1)
        try writeSilentWAV(to: secondURL, duration: 0.2)

        let playback = PlaybackEngine(output: TestOutput(), enableSystemMediaControls: false)
        playback.replaceQueue(with: [firstURL])

        #expect(playback.queue.count == 1)
        #expect(playback.currentQueueIndex == 0)
        #expect(playback.currentTrack?.title == "First")

        playback.appendToQueue(urls: [secondURL])
        #expect(playback.queue.map(\.title) == ["First", "Second"])
        #expect(playback.canGoToNextTrack)

        playback.clearQueue()
        #expect(playback.queue.isEmpty)
        #expect(playback.currentTrack == nil)
        #expect(playback.state == .idle)
        playback.shutdown()
    }

    @Test @MainActor func compatibleQueueTracksAreScheduledForGaplessTransition() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerGaplessTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let firstURL = temporaryDirectory.appendingPathComponent("First.wav")
        let secondURL = temporaryDirectory.appendingPathComponent("Second.wav")
        try writeSilentWAV(to: firstURL, duration: 0.1)
        try writeSilentWAV(to: secondURL, duration: 0.2)

        let output = TestOutput()
        let playback = PlaybackEngine(output: output, enableSystemMediaControls: false)
        playback.replaceQueue(with: [firstURL, secondURL])
        playback.play()

        #expect(output.scheduledTitles == ["First", "Second"])
        #expect(playback.currentQueueIndex == 0)
        #expect(playback.isPlaying)

        let stopCountBeforeTransition = output.stopCount
        output.completeSegment(at: 0)

        #expect(playback.currentQueueIndex == 1)
        #expect(playback.currentTrack?.title == "Second")
        #expect(playback.isPlaying)
        #expect(output.stopCount == stopCountBeforeTransition)

        output.completeSegment(at: 1)
        #expect(playback.state == .finished)
        playback.shutdown()
    }

    @Test @MainActor func formatChangeUsesSafeQueueReconfiguration() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerFormatChangeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let firstURL = temporaryDirectory.appendingPathComponent("First.wav")
        let secondURL = temporaryDirectory.appendingPathComponent("Second.wav")
        try writeSilentWAV(to: firstURL, duration: 0.1, sampleRate: 44_100)
        try writeSilentWAV(to: secondURL, duration: 0.2, sampleRate: 48_000)

        let output = TestOutput()
        let playback = PlaybackEngine(output: output, enableSystemMediaControls: false)
        playback.replaceQueue(with: [firstURL, secondURL])
        playback.play()

        #expect(output.scheduledTitles == ["First"])
        let stopCountBeforeTransition = output.stopCount
        output.completeSegment(at: 0)

        #expect(playback.currentQueueIndex == 1)
        #expect(playback.currentTrack?.title == "Second")
        #expect(playback.isPlaying)
        #expect(output.scheduledTitles == ["First", "Second"])
        #expect(output.stopCount == stopCountBeforeTransition + 1)
        playback.shutdown()
    }

    @Test func pcmAnalysisMeasuresKnownSineWave() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerAnalysisTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let url = temporaryDirectory.appendingPathComponent("MinusSixDB.wav")
        try writeSineWAV(to: url, amplitude: 0.5, frequency: 441, duration: 1)

        let metadata = AudioFileMetadata(
            title: "Reference Track",
            artist: "Reference Artist",
            album: "Reference Album",
            encoder: "Reference Encoder 1.0"
        )
        let result = try PCMAnalyzer.analyze(url: url, metadata: metadata)

        #expect(result.channelCount == 2)
        #expect(result.frameCount == 44_100)
        #expect(abs((result.combined.samplePeakDBFS ?? 0) - -6.0206) < 0.02)
        #expect(abs((result.combined.rmsDBFS ?? 0) - -9.0309) < 0.02)
        #expect(abs((result.combined.crestFactorDB ?? 0) - 3.0103) < 0.02)
        #expect(abs(result.combined.dcOffset) < 0.000_001)
        #expect(result.combined.clippedSampleCount == 0)
        #expect(result.dynamicRange.score == 0)
        #expect(result.loudness.integratedLUFS != nil)
        #expect(result.loudness.truePeakDBTP != nil)
        #expect(result.loudness.channelTruePeakDBTP.count == 2)

        let report = AnalysisReportFormatter.textReport(results: [result])
        #expect(report.contains("FiPlayer Album Analysis"))
        #expect(report.contains("DR0"))
        #expect(report.contains("-9.03 dBFS"))
        #expect(report.contains("-6.02 dBFS"))
        #expect(report.contains("Reference Artist - Reference Track"))
        #expect(report.contains("Reference Encoder 1.0"))
        #expect(!report.contains("DC offset"))
        #expect(!report.contains("LUFS"))
        #expect(!report.contains("True peak"))

        let technicalReport = AnalysisReportFormatter.textReport(
            results: [result],
            detailLevel: .technical
        )
        #expect(technicalReport.contains("LEVEL SUMMARY"))
        #expect(technicalReport.contains("LOUDNESS"))
        #expect(technicalReport.contains("Integrated:"))
        #expect(technicalReport.contains("Loudness range:"))
        #expect(technicalReport.contains("True peak:"))
        #expect(technicalReport.contains("DC offset"))
        #expect(technicalReport.contains("CHANNELS"))
    }

    @Test func dr14AnalysisUsesLoudestBlocksAndReferencePeak() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerDRTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let url = temporaryDirectory.appendingPathComponent("DR12.wav")
        try writeDRFixture(to: url)

        let result = try PCMAnalyzer.analyze(url: url)

        #expect(result.dynamicRange.score == 12)
        #expect(abs((result.dynamicRange.averageDB ?? 0) - 12.0412) < 0.02)
        #expect(result.dynamicRange.channels.allSatisfy { $0.blockCount == 6 })
        #expect(result.dynamicRange.channels.allSatisfy { $0.selectedBlockCount == 1 })
        #expect(result.dynamicRange.channels.allSatisfy {
            abs(($0.referencePeakDBFS ?? 1) - 0) < 0.001
        })
        #expect(result.dynamicRange.channels.allSatisfy {
            abs(($0.loudRMSDBFS ?? 0) - -12.0412) < 0.02
        })
        #expect(AnalysisReportFormatter.textReport(results: [result]).contains("DR12"))
    }

    @Test func dr14AnalysisDoesNotInventAScoreForSilence() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerSilentDRTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let url = temporaryDirectory.appendingPathComponent("Silence.wav")
        try writeSilentWAV(to: url, duration: 4)

        let result = try PCMAnalyzer.analyze(url: url)

        #expect(result.dynamicRange.score == nil)
        #expect(result.dynamicRange.averageDB == nil)
        #expect(result.dynamicRange.channels.allSatisfy { $0.dynamicRangeDB == nil })
    }

    @Test func albumAnalysisSummarizesTracksFailuresAndMixedFormats() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiPlayerAlbumTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let dr12URL = temporaryDirectory.appendingPathComponent("01 DR12.wav")
        let dr6URL = temporaryDirectory.appendingPathComponent("02 DR6.wav")
        let differentRateURL = temporaryDirectory.appendingPathComponent("03 Different Rate.wav")
        try writeDRFixture(to: dr12URL)
        try writeDRFixture(to: dr6URL, loudActiveFrameCount: 3_000)
        try writeSineWAV(
            to: differentRateURL,
            amplitude: 0.5,
            frequency: 441,
            duration: 1
        )

        let dr12 = try PCMAnalyzer.analyze(url: dr12URL)
        let dr6 = try PCMAnalyzer.analyze(url: dr6URL)
        let differentRate = try PCMAnalyzer.analyze(url: differentRateURL)
        let failure = AudioAnalysisFailure(
            url: temporaryDirectory.appendingPathComponent("Broken.flac"),
            message: "Could not decode the file"
        )
        let summary = AudioAnalysisBatchSummary(
            title: "Test Album",
            requestedFileCount: 3,
            results: [dr12, dr6],
            failures: [failure]
        )

        #expect(summary.albumDRScore == 9)
        #expect(summary.minimumTrackDR == 6)
        #expect(summary.maximumTrackDR == 12)
        #expect(summary.averageTrackDR == 9)
        #expect(summary.totalDuration == 30)
        #expect(summary.successfulTrackCount == 2)
        #expect(summary.failedTrackCount == 1)
        #expect(summary.sampleRateSummary == "8000 Hz")

        let mixedSummary = AudioAnalysisBatchSummary(
            title: "Mixed Album",
            requestedFileCount: 2,
            results: [dr12, differentRate],
            failures: []
        )
        #expect(mixedSummary.sampleRateSummary == "Mixed (8000, 44100 Hz)")

        let standardReport = AnalysisReportFormatter.textReport(
            results: summary.results,
            title: summary.title,
            failures: summary.failures
        )
        #expect(standardReport.contains("Analyzed: Test Album"))
        #expect(standardReport.contains("Album DR: DR9"))
        #expect(standardReport.contains("Track DR range: DR6-DR12"))
        #expect(standardReport.contains("Failed files: 1"))

        let technicalReport = AnalysisReportFormatter.textReport(
            results: summary.results,
            title: summary.title,
            failures: summary.failures,
            detailLevel: .technical
        )
        #expect(technicalReport.contains("BATCH SUMMARY"))
        #expect(technicalReport.contains("Broken.flac: Could not decode the file"))
    }

    @MainActor
    private final class TestOutput: PCMOutputRouting {
        var outputFormat: FiPlayer.AudioFormatInfo? { nil }
        var renderedFrame: AVAudioFramePosition? { nil }
        private(set) var scheduledTitles: [String] = []
        private(set) var stopCount = 0
        private var completions: [@MainActor () -> Void] = []

        func schedule(
            source: PCMTrackSource,
            from startFrame: AVAudioFramePosition,
            completion: @escaping @MainActor () -> Void
        ) throws {
            scheduledTitles.append(source.trackInfo.title)
            completions.append(completion)
        }

        func play() throws {}
        func pause() {}
        func stop() { stopCount += 1 }
        func selectOutputDevice(_ deviceID: AudioObjectID) throws {}
        func shutdown() {}

        func completeSegment(at index: Int) {
            completions[index]()
        }
    }

    private func writeSilentWAV(
        to url: URL,
        duration: TimeInterval,
        sampleRate: Double = 44_100
    ) throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ))
        let frameCount = AVAudioFrameCount(duration * format.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount

        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    private func writeSineWAV(
        to url: URL,
        amplitude: Float,
        frequency: Double,
        duration: TimeInterval,
        sampleRate: Double = 44_100
    ) throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ))
        let frameCount = AVAudioFrameCount(duration * sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channels = try #require(buffer.floatChannelData)

        for channel in 0..<Int(format.channelCount) {
            for frame in 0..<Int(frameCount) {
                channels[channel][frame] = amplitude * sin(2 * .pi * Float(frequency) * Float(frame) / Float(sampleRate))
            }
        }

        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    private func writeDRFixture(
        to url: URL,
        loudActiveFrameCount: Int = 750
    ) throws {
        let sampleRate = 8_000.0
        let framesPerBlock = Int(sampleRate * DR14Analyzer.blockDuration)
        let activeFrames = (0..<5).map { blockIndex in
            max(loudActiveFrameCount / (1 << blockIndex), 1)
        }
        let frameCount = AVAudioFrameCount(framesPerBlock * activeFrames.count)
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channels = try #require(buffer.floatChannelData)

        for channelIndex in 0..<Int(format.channelCount) {
            for (blockIndex, activeFrameCount) in activeFrames.enumerated() {
                let blockStart = blockIndex * framesPerBlock
                for frame in 0..<activeFrameCount {
                    channels[channelIndex][blockStart + frame] = frame.isMultiple(of: 2) ? 1 : -1
                }
            }
        }

        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
