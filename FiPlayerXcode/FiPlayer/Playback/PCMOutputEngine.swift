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
    func play() throws
    func pause()
    func stop()
    func configurePreamp(_ configuration: PreampConfiguration)
    func readAndResetDSPMeter() -> DSPMeterSnapshot
    func selectOutputDevice(_ deviceID: AudioObjectID) throws
    func shutdown()
}

extension PCMOutputRouting {
    func configurePreamp(_ configuration: PreampConfiguration) {}
    func readAndResetDSPMeter() -> DSPMeterSnapshot { .silence }
}

@MainActor
final class PCMOutputEngine: PCMOutputRouting {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let preampUnit = AVAudioUnitEQ(numberOfBands: 1)
    private let meter = LiveDSPMeter()

    init() {
        preampUnit.bands[0].bypass = true
        engine.attach(playerNode)
        engine.attach(preampUnit)
        engine.connect(playerNode, to: preampUnit, format: nil)
        engine.connect(preampUnit, to: engine.mainMixerNode, format: nil)
        installMeterTaps()
    }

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
        meter.reset()
    }

    func configurePreamp(_ configuration: PreampConfiguration) {
        preampUnit.globalGain = Float(configuration.gainDB)
        preampUnit.bypass = !configuration.isEnabled
    }

    func readAndResetDSPMeter() -> DSPMeterSnapshot {
        meter.readAndReset()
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
        playerNode.stop()
        engine.stop()
        playerNode.removeTap(onBus: 0)
        preampUnit.removeTap(onBus: 0)
        meter.reset()
    }

    private func installMeterTaps() {
        let bufferSize: AVAudioFrameCount = 512
        playerNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [meter] buffer, _ in
            meter.record(buffer, stage: .input)
        }
        preampUnit.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [meter] buffer, _ in
            meter.record(buffer, stage: .output)
        }
    }
}

private enum PCMOutputEngineError: LocalizedError {
    case fileTooLong
    case outputAudioUnitUnavailable
    case couldNotSelectDevice(OSStatus)

    var errorDescription: String? {
        switch self {
        case .fileTooLong:
            "This file is too long for the current single-segment scheduler."
        case .outputAudioUnitUnavailable:
            "The macOS output audio unit is unavailable."
        case let .couldNotSelectDevice(status):
            "Could not route audio to the selected device (Core Audio \(status))."
        }
    }
}
