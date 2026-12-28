//
//  PCMOutputEngine.swift
//  FiPlayer
//

import AudioToolbox
import AVFoundation
import CoreAudio

@MainActor
protocol PCMOutputRouting: AnyObject {
    var outputFormat: AudioFormatInfo? { get }
    var renderedFrame: AVAudioFramePosition? { get }

    func schedule(
        source: PCMTrackSource,
        from startFrame: AVAudioFramePosition,
        completion: @escaping @MainActor () -> Void
    ) throws
    func prepareForStreaming(format: AVAudioFormat) throws
    func scheduleStreamBuffer(
        _ buffer: AVAudioPCMBuffer,
        completion: @escaping @MainActor () -> Void
    )
    func play() throws
    func pause()
    func stop()
    func configurePreamp(_ configuration: PreampConfiguration)
    func configureEqualizer(_ configuration: EqualizerConfiguration)
    func startProcessedOutputCapture(
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        failureHandler: @escaping @Sendable (Error) -> Void
    ) throws
    func stopProcessedOutputCapture() -> Int64
    func readAndResetDSPMeter() -> DSPMeterSnapshot
    func readOutputScope() -> [SIMD2<Float>]?
    func selectOutputDevice(_ deviceID: AudioObjectID) throws
    func shutdown()
}

extension PCMOutputRouting {
    func configurePreamp(_ configuration: PreampConfiguration) {}
    func configureEqualizer(_ configuration: EqualizerConfiguration) {}
    func readAndResetDSPMeter() -> DSPMeterSnapshot { .silence }
    func readOutputScope() -> [SIMD2<Float>]? { nil }
    func startProcessedOutputCapture(
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        failureHandler: @escaping @Sendable (Error) -> Void
    ) throws {}
    func stopProcessedOutputCapture() -> Int64 { 0 }
    func prepareForStreaming(format: AVAudioFormat) throws {}
    func scheduleStreamBuffer(
        _ buffer: AVAudioPCMBuffer,
        completion: @escaping @MainActor () -> Void
    ) {
        completion()
    }
}

@MainActor
final class PCMOutputEngine: PCMOutputRouting {
    private let engine: AVAudioEngine
    private let playerNode = AVAudioPlayerNode()
    private let preampUnit = AVAudioUnitEQ(numberOfBands: 1)
    private let equalizerUnit = AVAudioUnitEQ(numberOfBands: EqualizerConfiguration.maximumSectionCount)
    private let meter = LiveDSPMeter()
    private let scope = OutputScopeCapture()
    private let processedCaptureSlot = ProcessedOutputCaptureSlot()
    private var hasRenderMonitor = false
    private var playerConnectionFormat: AVAudioFormat?

    init(engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
        preampUnit.bands[0].bypass = true
        engine.attach(playerNode)
        engine.attach(preampUnit)
        engine.attach(equalizerUnit)
        engine.connect(playerNode, to: preampUnit, format: nil)
        engine.connect(preampUnit, to: equalizerUnit, format: nil)
        engine.connect(equalizerUnit, to: engine.mainMixerNode, format: nil)
        hasRenderMonitor = scope.attach(to: equalizerUnit, meter: meter)
        installMeterTaps()
        configureEqualizer(.bypassed)
    }

    var isEqualizerAvailable: Bool { true }

    var outputFormat: AudioFormatInfo? {
        let format = engine.outputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return nil }
        return AudioFormatInfo(format: format)
    }

    var renderedFrame: AVAudioFramePosition? {
        guard
            let renderTime = playerNode.lastRenderTime,
            let playerTime = playerNode.playerTime(forNodeTime: renderTime)
        else {
            return nil
        }
        return playerTime.sampleTime
    }

    func schedule(
        source: PCMTrackSource,
        from startFrame: AVAudioFramePosition,
        completion: @escaping @MainActor () -> Void
    ) throws {
        try configurePlayerConnection(format: source.file.processingFormat)
        let remainingFrames = source.length - startFrame
        guard remainingFrames <= AVAudioFramePosition(UInt32.max) else {
            throw PCMOutputEngineError.fileTooLong
        }

        playerNode.scheduleSegment(
            source.file,
            startingFrame: startFrame,
            frameCount: AVAudioFrameCount(remainingFrames),
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { _ in
            Task { @MainActor in
                completion()
            }
        }
    }

    func prepareForStreaming(format: AVAudioFormat) throws {
        try configurePlayerConnection(format: format)
    }

    func scheduleStreamBuffer(
        _ buffer: AVAudioPCMBuffer,
        completion: @escaping @MainActor () -> Void
    ) {
        playerNode.scheduleBuffer(
            buffer,
            completionCallbackType: .dataPlayedBack
        ) { [buffer] _ in
            _ = buffer
            Task { @MainActor in completion() }
        }
    }

    func play() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        playerNode.play()
    }

    func pause() {
        playerNode.pause()
    }

    func stop() {
        playerNode.stop()
        equalizerUnit.reset()
        meter.reset()
        scope.reset()
    }

    func configurePreamp(_ configuration: PreampConfiguration) {
        preampUnit.globalGain = Float(configuration.gainDB)
        preampUnit.bypass = !configuration.isEnabled
    }

    func configureEqualizer(_ configuration: EqualizerConfiguration) {
        var index = 0
        for band in configuration.bands where band.isEnabled {
            let sanitized = band.sanitized(for: configuration.sampleRate)
            for filter in nativeFilters(for: sanitized) where index < equalizerUnit.bands.count {
                let target = equalizerUnit.bands[index]
                target.filterType = filter.type
                target.frequency = Float(sanitized.frequency)
                target.gain = Float(filter.gain)
                target.bandwidth = Float(filter.bandwidth)
                target.bypass = false
                index += 1
            }
        }
        for unusedIndex in index..<equalizerUnit.bands.count {
            equalizerUnit.bands[unusedIndex].bypass = true
        }
        equalizerUnit.bypass = configuration.isBypassed
    }

    func readAndResetDSPMeter() -> DSPMeterSnapshot {
        meter.readAndReset()
    }

    func readOutputScope() -> [SIMD2<Float>]? {
        let rate = playerConnectionFormat?.sampleRate ?? equalizerUnit.outputFormat(forBus: 0).sampleRate
        return scope.snapshot(sampleRate: rate)
    }

    func startProcessedOutputCapture(
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        failureHandler: @escaping @Sendable (Error) -> Void
    ) throws {
        _ = stopProcessedOutputCapture()
        let format = equalizerUnit.outputFormat(forBus: 0)
        let capture = try ProcessedOutputCapture(
            format: format,
            handler: handler,
            failureHandler: failureHandler
        )
        processedCaptureSlot.install(capture)
    }

    func stopProcessedOutputCapture() -> Int64 {
        processedCaptureSlot.remove()?.stop() ?? 0
    }

    func selectOutputDevice(_ deviceID: AudioObjectID) throws {
        engine.stop()

        guard let outputAudioUnit = engine.outputNode.audioUnit else {
            throw PCMOutputEngineError.outputAudioUnitUnavailable
        }

        var mutableDeviceID = deviceID
        let status = AudioUnitSetProperty(
            outputAudioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioObjectID>.size)
        )
        guard status == noErr else {
            throw PCMOutputEngineError.couldNotSelectDevice(status)
        }

        engine.prepare()
    }

    func shutdown() {
        _ = stopProcessedOutputCapture()
        playerNode.stop()
        engine.stop()
        scope.detach()
        playerNode.removeTap(onBus: 0)
        equalizerUnit.removeTap(onBus: 0)
        equalizerUnit.reset()
        meter.reset()
    }

    private func installMeterTaps() {
        let bufferSize: AVAudioFrameCount = 512
        playerNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [meter] buffer, _ in
            meter.record(buffer, stage: .input)
        }
        let usesRenderMonitor = hasRenderMonitor
        equalizerUnit.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [meter, scope, processedCaptureSlot] buffer, _ in
            if !usesRenderMonitor {
                meter.record(buffer, stage: .output)
                scope.record(buffer)
            }
            processedCaptureSlot.consume(buffer)
        }
    }

    private func configurePlayerConnection(format: AVAudioFormat) throws {
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
            throw PCMOutputEngineError.unsupportedProcessingFormat
        }
        if playerConnectionFormat?.isEqual(format) == true { return }

        let wasRunning = engine.isRunning
        playerNode.stop()
        if wasRunning {
            engine.stop()
        }
        playerNode.removeTap(onBus: 0)
        equalizerUnit.removeTap(onBus: 0)
        scope.reset()
        engine.disconnectNodeOutput(equalizerUnit)
        engine.disconnectNodeOutput(preampUnit)
        engine.disconnectNodeOutput(playerNode)

        // A prepared graph can initialize an effect during connect. Set its output first.
        engine.connect(equalizerUnit, to: engine.mainMixerNode, format: format)
        engine.connect(preampUnit, to: equalizerUnit, format: format)
        engine.connect(playerNode, to: preampUnit, format: format)
        playerConnectionFormat = format
        installMeterTaps()

        if wasRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func nativeFilters(for band: EQBand) -> [(type: AVAudioUnitEQFilterType, gain: Double, bandwidth: Double)] {
        let bandwidth = 2 * asinh(1 / (2 * band.q)) / log(2)
        switch band.filterType {
        case .bell:
            return [(.parametric, band.gain, bandwidth)]
        case .lowShelf:
            return [(.lowShelf, band.gain, 1)]
        case .highShelf:
            return [(.highShelf, band.gain, 1)]
        case .lowPass:
            return Array(repeating: (.lowPass, 0, bandwidth), count: band.sectionCost)
        case .highPass:
            return Array(repeating: (.highPass, 0, bandwidth), count: band.sectionCost)
        case .bandPass:
            return [(.bandPass, 0, bandwidth)]
        case .notch:
            return [(.bandStop, 0, bandwidth)]
        case .allPass:
            return []
        case .tiltShelf:
            return [(.lowShelf, -band.gain * 0.5, 1), (.highShelf, band.gain * 0.5, 1)]
        }
    }
}

private enum PCMOutputEngineError: LocalizedError {
    case unsupportedProcessingFormat
    case fileTooLong
    case outputAudioUnitUnavailable
    case couldNotSelectDevice(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unsupportedProcessingFormat:
            "The output engine requires planar 32-bit floating-point PCM."
        case .fileTooLong:
            "This file is too long for the current single-segment scheduler."
        case .outputAudioUnitUnavailable:
            "The macOS output audio unit is unavailable."
        case let .couldNotSelectDevice(status):
            "Could not route audio to the selected device (Core Audio \(status))."
        }
    }
}
