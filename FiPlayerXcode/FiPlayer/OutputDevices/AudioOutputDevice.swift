//
//  AudioOutputDevice.swift
//  FiPlayer
//
//  Created by Codex on 14.06.2026.
//

import CoreAudio
import Darwin
import Foundation

struct AudioOutputDevice: Identifiable, Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let nominalSampleRate: Double
    let actualSampleRate: Double
    let channelCount: Int
    let bufferFrameSize: UInt32
    let availableSampleRateRanges: [ClosedRange<Double>]
    let hogModePID: pid_t?
    let isDefault: Bool

    var detail: String {
        "\(Int(actualSampleRate.rounded())) Hz / \(channelCount) ch / \(bufferFrameSize) frames"
    }

    var isExclusivelyOwnedByThisProcess: Bool {
        hogModePID == getpid()
    }

    var isExclusivelyOwnedByAnotherProcess: Bool {
        guard let hogModePID else { return false }
        return hogModePID != -1 && hogModePID != getpid()
    }

    func supports(sampleRate: Double) -> Bool {
        availableSampleRateRanges.contains { range in
            range.contains(sampleRate)
        }
    }
}
