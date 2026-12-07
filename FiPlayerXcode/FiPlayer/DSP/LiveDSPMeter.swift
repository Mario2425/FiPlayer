//
//  LiveDSPMeter.swift
//  FiPlayer
//

import AVFoundation

final class LiveDSPMeter: @unchecked Sendable {
    enum Stage {
        case input
        case output
    }

    private var state = fi_peak_meter_create()

    deinit {
        fi_peak_meter_destroy(state)
    }

    func record(_ buffer: AVAudioPCMBuffer, stage: Stage) {
        let peaks = Self.peaks(in: buffer)
        switch stage {
        case .input:
            fi_peak_meter_record_input(state, peaks.left, peaks.right)
        case .output:
            fi_peak_meter_record_output(state, peaks.left, peaks.right)
        }
    }

    func readAndReset() -> DSPMeterSnapshot {
        var inputLeft = 0.0
        var inputRight = 0.0
        var outputLeft = 0.0
        var outputRight = 0.0
        fi_peak_meter_read_and_reset(
            state,
            &inputLeft,
            &inputRight,
            &outputLeft,
            &outputRight
        )
        return DSPMeterSnapshot(
            input: StereoPeakLevels(left: inputLeft, right: inputRight),
            output: StereoPeakLevels(left: outputLeft, right: outputRight),
            inputWasObserved: inputLeft >= 0 && inputRight >= 0,
            outputWasObserved: outputLeft >= 0 && outputRight >= 0
        )
    }

    func reset() {
        fi_peak_meter_reset(state)
    }

    private static func peaks(in buffer: AVAudioPCMBuffer) -> StereoPeakLevels {
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0 else { return .silence }

        let audioBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let meteredChannels = min(channelCount, 2)
        var peaks = [Double](repeating: 0, count: meteredChannels)

        if buffer.format.isInterleaved, let audioBuffer = audioBuffers.first, let data = audioBuffer.mData {
            switch buffer.format.commonFormat {
            case .pcmFormatFloat32:
                let samples = data.assumingMemoryBound(to: Float.self)
                for frame in 0..<frameCount {
                    for channel in 0..<meteredChannels {
                        peaks[channel] = max(
                            peaks[channel],
                            Double(abs(samples[(frame * channelCount) + channel]))
                        )
                    }
                }
            case .pcmFormatFloat64:
                let samples = data.assumingMemoryBound(to: Double.self)
                for frame in 0..<frameCount {
                    for channel in 0..<meteredChannels {
                        peaks[channel] = max(
                            peaks[channel],
                            abs(samples[(frame * channelCount) + channel])
                        )
                    }
                }
            default:
                return .silence
            }
        } else {
            for channel in 0..<min(meteredChannels, audioBuffers.count) {
                let audioBuffer = audioBuffers[channel]
                guard let data = audioBuffer.mData else { continue }
                switch buffer.format.commonFormat {
                case .pcmFormatFloat32:
                    let samples = data.assumingMemoryBound(to: Float.self)
                    for frame in 0..<frameCount {
                        peaks[channel] = max(peaks[channel], Double(abs(samples[frame])))
                    }
                case .pcmFormatFloat64:
                    let samples = data.assumingMemoryBound(to: Double.self)
                    for frame in 0..<frameCount {
                        peaks[channel] = max(peaks[channel], abs(samples[frame]))
                    }
                default:
                    return .silence
                }
            }
        }

        let left = peaks[0]
        return StereoPeakLevels(left: left, right: meteredChannels > 1 ? peaks[1] : left)
    }
}
