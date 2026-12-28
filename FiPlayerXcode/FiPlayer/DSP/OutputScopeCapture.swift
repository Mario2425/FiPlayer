import AVFoundation
import Foundation

final class OutputScopeCapture: @unchecked Sendable {
    static let windowSeconds = 0.020
    private let state = fi_output_monitor_create()
    private var unit: AVAudioUnit?
    private var meter: LiveDSPMeter?
    private var cursor: UInt64 = 0
    private var resetFloor: UInt64 = 0
    private var scratch = [FiPlayerScopeFrame](
        repeating: FiPlayerScopeFrame(left: 0, right: 0),
        count: Int(FI_SCOPE_CAPACITY)
    )

    deinit {
        detach()
        fi_output_monitor_destroy(state)
    }

    func attach(to unit: AVAudioUnit, meter: LiveDSPMeter) -> Bool {
        guard fi_output_monitor_attach(state, unit.audioUnit, meter.state) == noErr else { return false }
        self.unit = unit
        self.meter = meter
        return true
    }

    func detach() {
        guard let unit else { return }
        fi_output_monitor_detach(state, unit.audioUnit)
        self.unit = nil
        meter = nil
    }

    func record(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, let channels = buffer.floatChannelData,
              buffer.format.channelCount > 0 else { return }
        let left = channels[0]
        let right = channels[buffer.format.channelCount > 1 ? 1 : 0]
        fi_output_monitor_write(state, left, right, UInt32(buffer.stride), buffer.frameLength)
    }

    func snapshot(sampleRate: Double) -> [SIMD2<Float>]? {
        let durationFrames = (sampleRate * Self.windowSeconds).rounded()
        guard durationFrames >= 2, durationFrames <= Double(scratch.count) else { return nil }
        let window = Int(durationFrames)
        let limit = min(scratch.count, window + Int(sampleRate * 0.032))
        let count = scratch.withUnsafeMutableBufferPointer { target in
            fi_output_monitor_read(state, target.baseAddress, UInt32(limit), UInt32(window), resetFloor, &cursor)
        }
        guard count > 0 else { return nil }
        let latestStart = Int(count) - window
        var start = Double(latestStart)
        var armed = false
        var crossing: Double?
        for index in 0...latestStart {
            let value = scratch[index].left
            if value <= -0.002 {
                armed = true
                crossing = nil
            } else if armed, value >= 0 {
                if crossing == nil, index > 0, scratch[index - 1].left < 0 {
                    let before = scratch[index - 1].left
                    crossing = Double(index - 1) + Double(-before / (value - before))
                }
                if let crossing, value >= 0.002 {
                    start = crossing
                    armed = false
                }
            } else if value < 0 {
                crossing = nil
            }
        }
        return (0..<256).map { point in
            let position = start + Double(point * (window - 1)) / 255
            let lower = Int(position)
            let upper = min(lower + 1, Int(count) - 1)
            let before = SIMD2(scratch[lower].left, scratch[lower].right)
            let after = SIMD2(scratch[upper].left, scratch[upper].right)
            return before + (after - before) * Float(position - Double(lower))
        }
    }

    func reset() {
        resetFloor = fi_output_monitor_cursor(state)
        cursor = resetFloor
    }
}
