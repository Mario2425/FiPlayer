//
//  PreampDSPTests.swift
//  FiPlayerTests
//

import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import FiPlayer

struct PreampDSPTests {
    @Test func outputScopeLocksToBassPhaseAcrossCallbacks() throws {
        let scope = OutputScopeCapture()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        let channels = try #require(buffer.floatChannelData)
        buffer.frameLength = 512
        var reference: [SIMD2<Float>]?
        for block in 0..<12 {
            for index in 0..<512 {
                let phase = Double(block * 512 + index) * 2 * .pi * 55 / 48_000
                channels[0][index] = Float(sin(phase))
                channels[1][index] = Float(cos(phase))
            }
            scope.record(buffer)
            guard block >= 5 else { continue }
            let points = try #require(scope.snapshot(sampleRate: 48_000))
            #expect(abs(points[0].x) < 0.001)
            #expect(points[0].y > 0.999)
            if let reference {
                #expect(zip(reference, points).allSatisfy { abs($0.x - $1.x) < 0.001 })
            }
            reference = points
        }
    }

    @Test(arguments: [false, true])
    func outputScopePreservesStereoAcrossBuffers(interleaved: Bool) throws {
        let scope = OutputScopeCapture()
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: interleaved
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        buffer.frameLength = 480
        let channels = try #require(buffer.floatChannelData)
        for frame in 0..<480 {
            channels[0][frame * buffer.stride] = 0.25
            channels[1][frame * buffer.stride] = -0.5
        }
        scope.record(buffer)
        #expect(scope.snapshot(sampleRate: 48_000) == nil)
        scope.record(buffer)
        let points = try #require(scope.snapshot(sampleRate: 48_000))
        #expect(points.count == 256)
        #expect(points.allSatisfy { $0 == SIMD2<Float>(0.25, -0.5) })
        #expect(scope.snapshot(sampleRate: 48_000) == nil)
        scope.reset()
        scope.record(buffer)
        #expect(scope.snapshot(sampleRate: 48_000) == nil)
    }

    @Test @MainActor func outputMonitorsSeeEachRenderBlockBeforeTheTapBatches() throws {
        let engine = AVAudioEngine()
        let output = PCMOutputEngine(engine: engine)
        defer { output.shutdown() }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        try output.prepareForStreaming(format: format)

        let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_536))
        source.frameLength = 1_536
        let channels = try #require(source.floatChannelData)
        for index in 0..<1_536 {
            channels[0][index] = index < 512 ? 0.25 : 0.5
            channels[1][index] = -0.125
        }
        output.scheduleStreamBuffer(source) {}
        try output.play()
        let rendered = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))

        #expect(try engine.renderOffline(512, to: rendered) == .success)
        #expect(output.readAndResetDSPMeter().output == StereoPeakLevels(left: 0.25, right: 0.125))
        #expect(output.readOutputScope() == nil)

        #expect(try engine.renderOffline(512, to: rendered) == .success)
        #expect(output.readAndResetDSPMeter().output == StereoPeakLevels(left: 0.5, right: 0.125))
        let trace = try #require(output.readOutputScope())
        #expect(trace.first == SIMD2<Float>(0.25, -0.125))
        #expect(trace.last == SIMD2<Float>(0.5, -0.125))
    }

    @Test func gainConversionClampsAndBypassesExactly() {
        let positive = PreampConfiguration(gainDB: 6, isEnabled: true)
        let negative = PreampConfiguration(gainDB: -6, isEnabled: true)
        let bypassed = PreampConfiguration(gainDB: 12, isEnabled: false)

        #expect(abs(positive.linearGain - 1.995_262_314_968_879_5) < 0.000_000_001)
        #expect(abs(negative.linearGain - 0.501_187_233_627_272_2) < 0.000_000_001)
        #expect(bypassed.linearGain == 1)
        #expect(PreampConfiguration(gainDB: 100, isEnabled: true).gainDB == 12)
        #expect(PreampConfiguration(gainDB: -100, isEnabled: true).gainDB == -24)

        let samples = [-1.0, -0.25, 0, 0.25, 1]
        #expect(PreampDSP.process(samples, configuration: bypassed) == samples)
    }

    @Test func meterReportsHeadroomAndFloatingPointOverload() {
        let safe = DSPMeterSnapshot(inputPeak: 0.5, outputPeak: 0.5)
        let overloaded = DSPMeterSnapshot(inputPeak: 0.8, outputPeak: 1.2)

        #expect(abs((safe.inputPeakDBFS ?? 0) - -6.020_599_913) < 0.000_001)
        #expect(abs((safe.headroomDB ?? 0) - 6.020_599_913) < 0.000_001)
        #expect(!safe.isClipping)
        #expect(overloaded.isClipping)
        #expect((overloaded.outputPeakDBFS ?? 0) > 0)
        #expect((overloaded.headroomDB ?? 0) < 0)
    }

    @Test @MainActor func graphPersistsSettingsAndHoldsClipWarning() throws {
        let suiteName = "FiPlayerDSPTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let graph = DSPGraph(defaults: defaults)

        graph.preampGainDB = 4.5
        graph.isPreampEnabled = false
        graph.isEqualizerEnabled = true
        graph.bands = [
            EQBand(filterType: .bell, frequency: 2_000, gain: -3, q: 1.25)
        ]
        let restored = DSPGraph(defaults: defaults)
        #expect(restored.preampGainDB == 4.5)
        #expect(!restored.isPreampEnabled)
        #expect(restored.isEqualizerEnabled)
        #expect(restored.bands == graph.bands)

        let start = Date(timeIntervalSince1970: 100)
        graph.updateMeter(DSPMeterSnapshot(inputPeak: 0.8, outputPeak: 1.1), at: start)
        #expect(graph.isClipWarningVisible)
        graph.updateMeter(.silence, at: start.addingTimeInterval(1.9))
        #expect(graph.isClipWarningVisible)
        graph.updateMeter(.silence, at: start.addingTimeInterval(2.1))
        #expect(!graph.isClipWarningVisible)
    }

    @Test @MainActor func playbackPropagatesConfigurationAndMeterReadings() throws {
        let suiteName = "FiPlayerDSPRoutingTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let graph = DSPGraph(defaults: defaults)
        let output = DSPTestOutput()
        let playback = PlaybackEngine(
            output: output,
            dspGraph: graph,
            enableSystemMediaControls: false
        )

        graph.preampGainDB = -3.5
        graph.isPreampEnabled = false
        #expect(output.configuration == PreampConfiguration(gainDB: -3.5, isEnabled: false))

        graph.setEqualizerSampleRate(96_000)
        graph.bands = [EQBand(filterType: .highShelf, frequency: 8_000, gain: 2, q: 0.707)]
        graph.isEqualizerEnabled = true
        #expect(output.equalizerConfiguration == graph.equalizerConfiguration)

        output.nextMeter = DSPMeterSnapshot(inputPeak: 0.4, outputPeak: 0.2)
        playback.refreshDSPMeters()
        #expect(graph.meter == output.nextMeter)
        playback.shutdown()
    }

    @Test @MainActor func realOutputEngineProvidesEqualizer() {
        let output = PCMOutputEngine()
        #expect(output.isEqualizerAvailable)
        output.configureEqualizer(.bypassed)
        output.shutdown()
    }

    @Test @MainActor func preparedOutputEngineSchedulesChangingRadioFormats() throws {
        let engine = AVAudioEngine()
        let output = PCMOutputEngine(engine: engine)
        defer { output.shutdown() }
        let hardwareFormat = try #require(output.outputFormat)
        for (rate, channels): (Double, AVAudioChannelCount) in [
            (44_100, 2), (96_000, 2), (48_000, 1), (48_000, 2), (44_100, 2)
        ] {
            // Output-device selection prepares the graph before the first stream format arrives.
            engine.prepare()
            let format = try #require(AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate,
                channels: channels, interleaved: false
            ))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            try output.prepareForStreaming(format: format)
            buffer.frameLength = 512
            for audio in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                if let data = audio.mData { memset(data, 0, Int(audio.mDataByteSize)) }
            }
            output.scheduleStreamBuffer(buffer) {}
            #expect(output.outputFormat?.sampleRate == hardwareFormat.sampleRate)
            #expect(output.outputFormat?.channelCount == hardwareFormat.channelCount)
        }
        let interleaved = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true
        ))
        #expect(throws: (any Error).self) { try output.prepareForStreaming(format: interleaved) }
    }

    @Test func processedOutputCaptureCopiesRenderBuffersOffTheAudioThread() throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let channels = try #require(buffer.floatChannelData)
        let expected: [[Float]] = [[0.1, 0.2, 0.3, 0.4], [-0.1, -0.2, -0.3, -0.4]]
        for channel in 0..<2 {
            for frame in 0..<4 { channels[channel][frame] = expected[channel][frame] }
        }

        let collector = CapturedSampleCollector()
        let capture = try ProcessedOutputCapture(
            format: format,
            capacity: 16,
            bufferCount: 2,
            handler: { collector.capture($0) },
            failureHandler: { collector.fail($0) }
        )
        capture.consume(buffer)
        let droppedFrames = capture.stop()

        #expect(droppedFrames == 0)
        #expect(collector.samples == expected)
        #expect(collector.error == nil)
    }

    @Test func equalizerBellAndAllPassResponsesMatchTheirContracts() {
        let sampleRate = 48_000.0
        let bell = EQBand(filterType: .bell, frequency: 1_000, gain: 6, q: 1)
        let bellConfiguration = EqualizerConfiguration(
            bands: [bell],
            isEnabled: true,
            sampleRate: sampleRate
        )
        #expect(abs(bellConfiguration.magnitudeDB(frequency: 1_000, sampleRate: sampleRate) - 6) < 0.000_001)

        for order in EQAllPassOrder.allCases {
            let allPass = EQBand(
                filterType: .allPass,
                frequency: 2_000,
                q: 0.707,
                allPassOrder: order
            )
            let configuration = EqualizerConfiguration(
                bands: [allPass],
                isEnabled: true,
                sampleRate: sampleRate
            )
            for frequency in [20.0, 500, 2_000, 10_000, 20_000] {
                #expect(abs(configuration.magnitudeDB(frequency: frequency, sampleRate: sampleRate)) < 0.000_001)
            }
            #expect(abs(configuration.phaseDegrees(frequency: 2_000, sampleRate: sampleRate)) > 45)
        }
    }

    @Test func everyEqualizerFilterProducesFiniteStableSections() {
        for sampleRate in [44_100.0, 48_000, 96_000, 192_000] {
            for filterType in EQFilterType.allCases {
                for slope in EQFilterSlope.allCases {
                    let band = EQBand(
                        filterType: filterType,
                        frequency: min(8_000, sampleRate * 0.2),
                        gain: 12,
                        q: 2,
                        slope: slope
                    )
                    let sections = band.coefficients(sampleRate: sampleRate)
                    #expect(!sections.isEmpty)
                    #expect(sections.allSatisfy { $0.polesAreStable })
                    #expect(sections.allSatisfy {
                        [$0.b0, $0.b1, $0.b2, $0.a1, $0.a2].allSatisfy(\.isFinite)
                    })
                }
            }
        }
    }

    @Test @MainActor func equalizerRefusesBandsBeyondRealtimeSectionBudget() {
        let suiteName = "PreampDSPTests.EQBudget.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let graph = DSPGraph(defaults: defaults)
        graph.bands = Array(
            repeating: EQBand(filterType: .lowPass, slope: .fortyEight),
            count: EqualizerConfiguration.maximumSectionCount / 4
        )

        #expect(graph.equalizerSectionCount == EqualizerConfiguration.maximumSectionCount)
        #expect(graph.reservedEqualizerSectionCount == EqualizerConfiguration.maximumSectionCount)
        #expect(!graph.canAddBand())
        #expect(graph.addBand() == nil)
        #expect(graph.duplicateBand(id: graph.bands[0].id) == nil)

        graph.bands[0].isEnabled = false
        #expect(graph.equalizerSectionCount == EqualizerConfiguration.maximumSectionCount - 4)
        #expect(!graph.canAddBand())
    }

    @Test func higherOrderCutProducesSteeperStopBand() {
        let sampleRate = 48_000.0
        let gentle = EqualizerConfiguration(
            bands: [EQBand(filterType: .lowPass, frequency: 4_000, slope: .twelve)],
            isEnabled: true,
            sampleRate: sampleRate
        )
        let steep = EqualizerConfiguration(
            bands: [EQBand(filterType: .lowPass, frequency: 4_000, slope: .fortyEight)],
            isEnabled: true,
            sampleRate: sampleRate
        )
        let gentleStopBand = gentle.magnitudeDB(frequency: 16_000, sampleRate: sampleRate)
        let steepStopBand = steep.magnitudeDB(frequency: 16_000, sampleRate: sampleRate)
        #expect(steepStopBand < gentleStopBand - 40)
    }

    @Test func realtimeEqualizerKernelMatchesThePredictedResponse() throws {
        let sampleRate = 48_000.0
        let frequency = 1_000.0
        let frameCount: AVAudioFrameCount = 16_384
        let format = try #require(AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: 1
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let samples = try #require(buffer.floatChannelData?[0])
        for frame in 0..<Int(frameCount) {
            samples[frame] = Float(0.1 * sin(2 * Double.pi * frequency * Double(frame) / sampleRate))
        }

        let configuration = EqualizerConfiguration(
            bands: [EQBand(filterType: .bell, frequency: frequency, gain: 6, q: 1)],
            isEnabled: true,
            sampleRate: sampleRate
        )
        let kernel = try #require(ParametricEQKernel())
        kernel.setSampleRate(sampleRate)
        kernel.configure(configuration)
        kernel.process(buffer.mutableAudioBufferList, frameCount: frameCount)

        let measuredGain = rmsDecibels(samples: samples, range: 8_192..<Int(frameCount), referenceAmplitude: 0.1)
        let predictedGain = configuration.magnitudeDB(frequency: frequency, sampleRate: sampleRate)
        #expect(abs(measuredGain - predictedGain) < 0.02)
    }

    @Test func liveMeterReadsFloat64InterleavedBuffersAndResets() throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat64,
            sampleRate: 96_000,
            channels: 2,
            interleaved: true
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let audioBuffer = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)[0]
        let samples = try #require(audioBuffer.mData?.assumingMemoryBound(to: Double.self))
        let values = [0.1, -0.2, 0.3, -0.9, 0.4, 0.5, -0.6, 0.7]
        for index in values.indices {
            samples[index] = values[index]
        }
        let meter = LiveDSPMeter()

        meter.record(buffer, stage: .input)
        meter.record(buffer, stage: .output)
        let snapshot = meter.readAndReset()

        #expect(abs(snapshot.inputPeak - 0.9) < 0.000_001)
        #expect(abs(snapshot.outputPeak - 0.9) < 0.000_001)
        #expect(abs(snapshot.input.left - 0.6) < 0.000_001)
        #expect(abs(snapshot.input.right - 0.9) < 0.000_001)
        #expect(abs(snapshot.output.left - 0.6) < 0.000_001)
        #expect(abs(snapshot.output.right - 0.9) < 0.000_001)
        #expect(meter.readAndReset() == .silence)
    }

    @Test func liveMeterSeparatesNonInterleavedStereoAndMirrorsMono() throws {
        let stereoFormat = try #require(AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 2
        ))
        let stereoBuffer = try #require(AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: 4))
        stereoBuffer.frameLength = 4
        let stereoChannels = try #require(stereoBuffer.floatChannelData)
        stereoChannels[0][0] = 0.1
        stereoChannels[0][1] = -0.8
        stereoChannels[0][2] = 0.3
        stereoChannels[0][3] = 0.2
        stereoChannels[1][0] = -0.2
        stereoChannels[1][1] = 0.1
        stereoChannels[1][2] = 0.4
        stereoChannels[1][3] = 0.3

        let meter = LiveDSPMeter()
        meter.record(stereoBuffer, stage: .output)
        let stereo = meter.readAndReset().output
        #expect(abs(stereo.left - 0.8) < 0.000_001)
        #expect(abs(stereo.right - 0.4) < 0.000_001)

        let monoFormat = try #require(AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 1
        ))
        let monoBuffer = try #require(AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 2))
        monoBuffer.frameLength = 2
        let monoChannel = try #require(monoBuffer.floatChannelData?[0])
        monoChannel[0] = 0.25
        monoChannel[1] = -0.75

        meter.record(monoBuffer, stage: .output)
        let mono = meter.readAndReset().output
        #expect(abs(mono.left - 0.75) < 0.000_001)
        #expect(abs(mono.right - 0.75) < 0.000_001)
    }

    @Test func liveMeterDistinguishesDigitalSilenceFromNoCallback() throws {
        let format = try #require(AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 2
        ))
        let silentBuffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        silentBuffer.frameLength = 4
        let meter = LiveDSPMeter()

        meter.record(silentBuffer, stage: .output)
        let observedSilence = meter.readAndReset()

        #expect(observedSilence.outputWasObserved)
        #expect(!observedSilence.inputWasObserved)
        #expect(observedSilence.output == .silence)
        #expect(meter.readAndReset() == .silence)
    }

    @Test func stereoMeterScaleAndBallisticsAreDeterministic() {
        #expect(StereoMeterScale.position(for: nil) == 0)
        #expect(abs(StereoMeterScale.position(for: -50) - 0.08) < 0.000_001)
        #expect(abs(StereoMeterScale.position(for: 6) - 1) < 0.000_001)
        #expect(StereoMeterScale.position(for: -100) == StereoMeterScale.position(for: -50))
        #expect(StereoMeterScale.position(for: 20) == 1)

        var ballistics = StereoMeterBallistics()
        let attack = ballistics.update(
            StereoPeakLevels(left: 1, right: 0.5),
            at: 100
        )
        #expect(abs(attack.leftDB) < 0.000_001)
        #expect(abs(attack.rightDB - -6.020_599_913) < 0.000_001)
        #expect(attack.leftPeakHoldDB == attack.leftDB)

        let release = ballistics.update(.silence, at: 100.5)
        #expect(abs(release.leftDB - -20.475) < 0.000_001)
        #expect(abs(release.leftPeakHoldDB) < 0.000_001)

        let clipped = ballistics.update(
            StereoPeakLevels(left: 1.1, right: 0),
            at: 100.6
        )
        #expect(clipped.leftClipped)
        #expect(!clipped.rightClipped)
        #expect(clipped.leftDB > 0)

        _ = ballistics.update(.silence, at: 103)
        ballistics.resetIndicators()
        #expect(!ballistics.display.leftClipped)
        #expect(ballistics.display.leftPeakHoldDB == ballistics.display.leftDB)
    }

    @Test @MainActor func stereoMeterDistinguishesMissingCallbacksFromDigitalSilence() {
        let monitor = DSPMeterMonitor()
        let signal = StereoPeakLevels(left: 0.5, right: 0.25)
        let start = Date(timeIntervalSinceReferenceDate: 10)
        monitor.update(
            DSPMeterSnapshot(input: signal, output: signal),
            at: start
        )
        let initial = monitor.displayedOutput

        monitor.update(.silence, at: start.addingTimeInterval(0.01))
        let firstGap = monitor.displayedOutput
        monitor.update(.silence, at: start.addingTimeInterval(0.03))
        let secondGap = monitor.displayedOutput
        #expect(firstGap.leftDB == initial.leftDB)
        #expect(firstGap.rightDB == initial.rightDB)
        #expect(secondGap.leftDB == initial.leftDB)
        #expect(secondGap.rightDB == initial.rightDB)

        monitor.update(
            DSPMeterSnapshot(input: signal, output: signal),
            at: start.addingTimeInterval(0.034)
        )
        let resumed = monitor.displayedOutput
        #expect(resumed.leftDB == initial.leftDB)
        #expect(resumed.rightDB == initial.rightDB)

        monitor.update(
            DSPMeterSnapshot(inputPeak: 0, outputPeak: 0),
            at: start.addingTimeInterval(0.084)
        )
        let realSilence = monitor.displayedOutput
        #expect(abs(realSilence.leftDB - (initial.leftDB - 0.225)) < 0.000_001)
        #expect(abs(realSilence.rightDB - (initial.rightDB - 0.225)) < 0.000_001)
    }

    @Test func meterFillIgnoresSmallFluctuationsWithoutLosingPeaks() {
        var meter = StereoMeterBallistics()
        let initial = meter.update(StereoPeakLevels(left: 0.5, right: 0.5), at: 0)
        for frame in 1...20 {
            let amplitude = frame.isMultiple(of: 2) ? 0.48 : 0.52
            let display = meter.update(
                StereoPeakLevels(left: amplitude, right: amplitude), at: Double(frame) / 60
            )
            #expect(display.leftDB == initial.leftDB)
        }
        #expect(meter.display.leftPeakHoldDB == StereoMeterScale.decibels(for: 0.52))
        let attack = meter.update(StereoPeakLevels(left: 0.8, right: 0.8), at: 0.36)
        #expect(attack.leftDB == StereoMeterScale.decibels(for: 0.8))
    }

    @Test func meterFillAttacksImmediatelyAndHoldsAcrossQuietFrames() throws {
        var meter = StereoMeterBallistics()
        _ = meter.update(StereoPeakLevels(left: 0.5, right: 0.5), at: 0)
        let peak = try #require(StereoMeterScale.decibels(for: 0.7))
        for frame in 1...10 {
            let amplitude = frame.isMultiple(of: 2) ? 0.5 : 0.7
            let display = meter.update(
                StereoPeakLevels(left: amplitude, right: amplitude), at: Double(frame) / 60
            )
            #expect(display.leftDB == peak)
            #expect(display.leftPeakHoldDB == peak)
        }

        let clipped = meter.update(StereoPeakLevels(left: 1.05, right: 0.5), at: 0.18)
        #expect(clipped.leftClipped)
        #expect(clipped.leftDB == StereoMeterScale.decibels(for: 1.05))
    }

    @Test @MainActor func liveMeterTracksFallingSignalQuicklyThenReleasesThroughCallbackGaps() {
        let monitor = DSPMeterMonitor()
        let start = Date(timeIntervalSinceReferenceDate: 10)
        monitor.update(DSPMeterSnapshot(inputPeak: 1, outputPeak: 1), at: start)
        monitor.update(DSPMeterSnapshot(inputPeak: 0, outputPeak: 0), at: start.addingTimeInterval(0.02))
        #expect(monitor.displayedOutput.leftDB == 0)
        monitor.update(DSPMeterSnapshot(inputPeak: 0.1, outputPeak: 0.1), at: start.addingTimeInterval(0.048))
        #expect(abs(monitor.displayedOutput.leftDB + 0.18) < 0.000_001)
        monitor.update(.silence, at: start.addingTimeInterval(0.08))
        #expect(abs(monitor.displayedOutput.leftDB + 0.18) < 0.000_001)
        monitor.update(.silence, at: start.addingTimeInterval(0.12))
        #expect(abs(monitor.displayedOutput.leftDB + 1.98) < 0.000_001)
        monitor.update(DSPMeterSnapshot(inputPeak: 1, outputPeak: 1), at: start.addingTimeInterval(0.13))
        #expect(monitor.displayedOutput.leftDB == 0)
    }

    @Test @MainActor func numericMeterAggregatesQuarterSecondWindowsWithoutBlinking() {
        let monitor = DSPMeterMonitor()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let first = DSPMeterSnapshot(
            input: StereoPeakLevels(left: 0.4, right: 0.3),
            output: StereoPeakLevels(left: 0.2, right: 0.1)
        )
        monitor.update(first, at: start)
        #expect(monitor.meter == first)

        monitor.update(.silence, at: start.addingTimeInterval(0.05))
        #expect(monitor.meter == first)

        monitor.update(
            DSPMeterSnapshot(
                input: StereoPeakLevels(left: 0.25, right: 0.6),
                output: StereoPeakLevels(left: 0, right: 0.5)
            ),
            at: start.addingTimeInterval(0.15)
        )
        monitor.update(
            DSPMeterSnapshot(
                input: StereoPeakLevels(left: 0.5, right: 0),
                output: StereoPeakLevels(left: 0.4, right: 0)
            ),
            at: start.addingTimeInterval(0.25)
        )

        #expect(monitor.meter.input == StereoPeakLevels(left: 0.5, right: 0.6))
        #expect(monitor.meter.output == StereoPeakLevels(left: 0.4, right: 0.5))

        monitor.update(.silence, at: start.addingTimeInterval(0.5))
        #expect(monitor.meter == .silence)
    }

    @Test func audioUnitGainAndBypassMatchOfflineReference() throws {
        for (sampleRate, channels) in [(44_100.0, 2), (192_000.0, 1)] {
            let boostedPeak = try renderPeak(
                gainDB: 6,
                isEnabled: true,
                sampleRate: sampleRate,
                channelCount: AVAudioChannelCount(channels)
            )
            let bypassedPeak = try renderPeak(
                gainDB: 6,
                isEnabled: false,
                sampleRate: sampleRate,
                channelCount: AVAudioChannelCount(channels)
            )

            #expect(abs(boostedPeak - 0.25 * pow(10, 6.0 / 20)) < 0.001)
            #expect(abs(bypassedPeak - 0.25) < 0.000_1)
        }

        let overloadedPeak = try renderPeak(
            gainDB: 6,
            isEnabled: true,
            sampleRate: 48_000,
            channelCount: 2,
            amplitude: 0.8
        )
        #expect(overloadedPeak > 1)
    }

    private func renderPeak(
        gainDB: Float,
        isEnabled: Bool,
        sampleRate: Double,
        channelCount: AVAudioChannelCount,
        amplitude: Float = 0.25
    ) throws -> Double {
        let format = try #require(AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: channelCount
        ))
        let frameCount: AVAudioFrameCount = 4_096
        let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        source.frameLength = frameCount
        let sourceChannels = try #require(source.floatChannelData)
        for channel in 0..<Int(channelCount) {
            for frame in 0..<Int(frameCount) {
                sourceChannels[channel][frame] = amplitude
            }
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let preamp = AVAudioUnitEQ(numberOfBands: 1)
        preamp.bands[0].bypass = true
        preamp.globalGain = gainDB
        preamp.bypass = !isEnabled
        engine.attach(player)
        engine.attach(preamp)
        engine.connect(player, to: preamp, format: format)
        engine.connect(preamp, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(
            .offline,
            format: format,
            maximumFrameCount: frameCount
        )
        player.scheduleBuffer(source)
        try engine.start()
        player.play()

        let rendered = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        let status = try engine.renderOffline(frameCount, to: rendered)
        #expect(status == .success)
        let renderedChannels = try #require(rendered.floatChannelData)
        var peak = 0.0
        let startFrame = Int(rendered.frameLength) / 2
        for channel in 0..<Int(channelCount) {
            for frame in startFrame..<Int(rendered.frameLength) {
                peak = max(peak, Double(abs(renderedChannels[channel][frame])))
            }
        }
        engine.stop()
        return peak
    }

    private func rmsDecibels(
        samples: UnsafeMutablePointer<Float>,
        range: Range<Int>,
        referenceAmplitude: Double
    ) -> Double {
        var sum = 0.0
        for frame in range {
            let sample = Double(samples[frame])
            sum += sample * sample
        }
        let rms = sqrt(sum / Double(range.count))
        let referenceRMS = referenceAmplitude / sqrt(2)
        return 20 * log10(rms / referenceRMS)
    }
}

private final class CapturedSampleCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var capturedSamples: [[Float]] = []
    private var capturedError: Error?

    var samples: [[Float]] {
        lock.withLock { capturedSamples }
    }

    var error: Error? {
        lock.withLock { capturedError }
    }

    func capture(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let values = (0..<Int(buffer.format.channelCount)).map { channel in
            Array(UnsafeBufferPointer(start: channels[channel], count: Int(buffer.frameLength)))
        }
        lock.withLock { capturedSamples = values }
    }

    func fail(_ error: Error) {
        lock.withLock { capturedError = error }
    }
}

@MainActor
private final class DSPTestOutput: PCMOutputRouting {
    var outputFormat: FiPlayer.AudioFormatInfo? { nil }
    var renderedFrame: AVAudioFramePosition? { nil }
    private(set) var configuration: PreampConfiguration?
    private(set) var equalizerConfiguration: EqualizerConfiguration?
    var nextMeter = DSPMeterSnapshot.silence

    func schedule(
        source: PCMTrackSource,
        from startFrame: AVAudioFramePosition,
        completion: @escaping @MainActor () -> Void
    ) throws {}

    func play() throws {}
    func pause() {}
    func stop() {}
    func selectOutputDevice(_ deviceID: AudioObjectID) throws {}
    func shutdown() {}

    func configurePreamp(_ configuration: PreampConfiguration) {
        self.configuration = configuration
    }

    func configureEqualizer(_ configuration: EqualizerConfiguration) {
        equalizerConfiguration = configuration
    }

    func readAndResetDSPMeter() -> DSPMeterSnapshot {
        nextMeter
    }
}
