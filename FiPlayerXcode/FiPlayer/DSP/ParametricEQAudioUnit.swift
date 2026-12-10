//
//  ParametricEQAudioUnit.swift
//  FiPlayer
//

import AudioToolbox
import AVFoundation

final class ParametricEQKernel {
    private let processor: OpaquePointer

    init?() {
        guard let processor = FiPlayerEqualizerCreate() else { return nil }
        self.processor = processor
    }

    deinit {
        FiPlayerEqualizerDestroy(processor)
    }

    func setSampleRate(_ sampleRate: Double) {
        FiPlayerEqualizerSetSampleRate(processor, sampleRate)
    }

    func configure(_ configuration: EqualizerConfiguration) {
        let sections = configuration.sections.map {
            FiPlayerBiquadCoefficients(b0: $0.b0, b1: $0.b1, b2: $0.b2, a1: $0.a1, a2: $0.a2)
        }
        sections.withUnsafeBufferPointer { buffer in
            FiPlayerEqualizerSetConfiguration(
                processor,
                buffer.baseAddress,
                UInt32(buffer.count),
                configuration.isBypassed
            )
        }
    }

    func reset() {
        FiPlayerEqualizerReset(processor)
    }

    func process(_ audioBufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: AVAudioFrameCount) {
        FiPlayerEqualizerProcess(processor, audioBufferList, frameCount)
    }

    fileprivate var rawProcessor: OpaquePointer { processor }
}

final class FiPlayerParametricEQAudioUnit: AUAudioUnit {
    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x4650_4551, // FPEQ
        componentManufacturer: 0x4669_506C, // FiPl
        componentFlags: 0,
        componentFlagsMask: 0
    )

    private static let registration: Void = {
        AUAudioUnit.registerSubclass(
            FiPlayerParametricEQAudioUnit.self,
            as: componentDescription,
            name: "FiPlayer: Parametric EQ",
            version: 0x0001_0000
        )
    }()

    static func instantiate(
        completion: @escaping (AVAudioUnit, FiPlayerParametricEQAudioUnit) -> Void
    ) {
        _ = registration
        AVAudioUnit.instantiate(with: componentDescription, options: []) { audioUnit, _ in
            guard
                let node = audioUnit,
                let implementation = node.auAudioUnit as? FiPlayerParametricEQAudioUnit
            else { return }
            DispatchQueue.main.async {
                completion(node, implementation)
            }
        }
    }

    let kernel: ParametricEQKernel
    private var inputBus: AUAudioUnitBus!
    private var outputBus: AUAudioUnitBus!
    private var inputBusArray: AUAudioUnitBusArray!
    private var outputBusArray: AUAudioUnitBusArray!

    override init(
        componentDescription: AudioComponentDescription,
        options: AudioComponentInstantiationOptions = []
    ) throws {
        guard let kernel = ParametricEQKernel() else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudio_MemFullError))
        }
        self.kernel = kernel
        try super.init(componentDescription: componentDescription, options: options)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        inputBus = try AUAudioUnitBus(format: format)
        outputBus = try AUAudioUnitBus(format: format)
        inputBus.maximumChannelCount = AUAudioChannelCount(FIPLAYER_EQ_MAX_CHANNELS)
        outputBus.maximumChannelCount = AUAudioChannelCount(FIPLAYER_EQ_MAX_CHANNELS)
        inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
    }

    override var inputBusses: AUAudioUnitBusArray { inputBusArray }
    override var outputBusses: AUAudioUnitBusArray { outputBusArray }

    override func shouldChange(to format: AVAudioFormat, for bus: AUAudioUnitBus) -> Bool {
        format.commonFormat == .pcmFormatFloat32 &&
            !format.isInterleaved &&
            format.channelCount > 0 &&
            format.channelCount <= FIPLAYER_EQ_MAX_CHANNELS
    }

    override func allocateRenderResources() throws {
        guard
            inputBus.format.commonFormat == .pcmFormatFloat32,
            outputBus.format.commonFormat == .pcmFormatFloat32,
            !inputBus.format.isInterleaved,
            !outputBus.format.isInterleaved,
            inputBus.format.sampleRate == outputBus.format.sampleRate,
            inputBus.format.channelCount == outputBus.format.channelCount
        else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        try super.allocateRenderResources()
        kernel.setSampleRate(outputBus.format.sampleRate)
        kernel.reset()
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let processor = kernel.rawProcessor
        return { actionFlags, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pullInputBlock else { return kAudioUnitErr_NoConnection }
            let status = pullInputBlock(actionFlags, timestamp, frameCount, 0, outputData)
            guard status == noErr else { return status }
            FiPlayerEqualizerProcess(processor, outputData, frameCount)
            return noErr
        }
    }
}
