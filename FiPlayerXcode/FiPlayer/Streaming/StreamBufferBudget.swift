//
//  StreamBufferBudget.swift
//  FiPlayer
//

import Foundation

struct StreamBufferBudget {
    let highWatermark: TimeInterval
    let lowWatermark: TimeInterval
    private(set) var pendingDuration: TimeInterval = 0
    private(set) var isBackpressured = false

    init(highWatermark: TimeInterval = 8, lowWatermark: TimeInterval = 3) {
        precondition(highWatermark > lowWatermark && lowWatermark >= 0)
        self.highWatermark = highWatermark
        self.lowWatermark = lowWatermark
    }

    mutating func add(_ duration: TimeInterval) -> Bool {
        pendingDuration += max(duration, 0)
        if pendingDuration >= highWatermark {
            isBackpressured = true
        }
        return isBackpressured
    }

    mutating func acknowledge(_ duration: TimeInterval) -> Bool {
        pendingDuration = max(pendingDuration - max(duration, 0), 0)
        if pendingDuration <= lowWatermark {
            isBackpressured = false
        }
        return isBackpressured
    }

    mutating func reset() {
        pendingDuration = 0
        isBackpressured = false
    }
}
