//
//  StereoMeterBallistics.swift
//  FiPlayer
//

import Foundation

struct StereoMeterDisplay: Equatable, Sendable {
    let leftDB: Double
    let rightDB: Double
    let leftPeakHoldDB: Double
    let rightPeakHoldDB: Double
    let leftClipped: Bool
    let rightClipped: Bool

    static let silence = StereoMeterDisplay(
        leftDB: -.infinity,
        rightDB: -.infinity,
        leftPeakHoldDB: -.infinity,
        rightPeakHoldDB: -.infinity,
        leftClipped: false,
        rightClipped: false
    )
}

enum StereoMeterScale {
    static let minimumDB = -50.0
    static let maximumDB = 6.0
    static let finiteScaleStart = 0.08
    static let ticks: [Double?] = [nil, -50, -40, -30, -20, -12, -6, -3, 0, 3, 6]
    static let compactTicks: [Double?] = [nil, -50, -40, -30, -20, -12, -6, 0, 6]

    static func decibels(for amplitude: Double) -> Double? {
        guard amplitude.isFinite, amplitude > 0 else { return nil }
        return 20 * log10(amplitude)
    }

    static func position(for decibels: Double?) -> Double {
        guard let decibels, decibels.isFinite else { return 0 }
        let clamped = min(max(decibels, minimumDB), maximumDB)
        let finitePosition = (clamped - minimumDB) / (maximumDB - minimumDB)
        return finiteScaleStart + (finitePosition * (1 - finiteScaleStart))
    }
}

struct StereoMeterBallistics: Sendable {
    static let releaseRate = 45.0
    static let activeReleaseRate = 60.0
    static let transientHoldDuration = 0.045
    static let fillDeadbandDB = 0.75
    static let peakDecayRate = 30.0
    static let peakHoldDuration = 1.0

    private var left = ChannelBallistics()
    private var right = ChannelBallistics()

    var display: StereoMeterDisplay {
        StereoMeterDisplay(
            leftDB: left.displayedDB,
            rightDB: right.displayedDB,
            leftPeakHoldDB: left.heldPeakDB,
            rightPeakHoldDB: right.heldPeakDB,
            leftClipped: left.isClipped,
            rightClipped: right.isClipped
        )
    }

    mutating func update(_ levels: StereoPeakLevels, at timestamp: TimeInterval) -> StereoMeterDisplay {
        left.update(amplitude: levels.left, at: timestamp)
        right.update(amplitude: levels.right, at: timestamp)
        return display
    }

    mutating func resetIndicators() {
        left.resetIndicators()
        right.resetIndicators()
    }

    mutating func skipUnobservedInterval(to timestamp: TimeInterval) {
        left.skipUnobservedInterval(to: timestamp)
        right.skipUnobservedInterval(to: timestamp)
    }

    mutating func reset() {
        left = ChannelBallistics()
        right = ChannelBallistics()
    }
}

private struct ChannelBallistics: Sendable {
    var displayedDB = -Double.infinity
    var heldPeakDB = -Double.infinity
    var isClipped = false
    private var lastUpdate: TimeInterval?
    private var peakHoldUntil: TimeInterval = 0
    private var transientHoldUntil: TimeInterval = 0

    mutating func update(amplitude: Double, at timestamp: TimeInterval) {
        let measuredDB = StereoMeterScale.decibels(for: amplitude)
        let targetDB = min(
            max(measuredDB ?? StereoMeterScale.minimumDB, StereoMeterScale.minimumDB),
            StereoMeterScale.maximumDB
        )
        let previousUpdate = lastUpdate ?? timestamp

        let isNewClip = amplitude > 1 && !isClipped
        if measuredDB == nil, !displayedDB.isFinite {
            displayedDB = -.infinity
        } else if measuredDB != nil, !isNewClip,
                  abs(targetDB - displayedDB) < StereoMeterBallistics.fillDeadbandDB {
            // Only the bar fill ignores tiny oscillations; peak hold still sees every reading.
            transientHoldUntil = timestamp + StereoMeterBallistics.transientHoldDuration
        } else if targetDB > displayedDB {
            displayedDB = targetDB
            transientHoldUntil = timestamp + StereoMeterBallistics.transientHoldDuration
        } else {
            let isActive = (measuredDB ?? -.infinity) > StereoMeterScale.minimumDB
            let releaseRate = isActive ? StereoMeterBallistics.activeReleaseRate : StereoMeterBallistics.releaseRate
            let releaseTime = max(timestamp - max(previousUpdate, transientHoldUntil), 0)
            displayedDB = max(
                targetDB,
                displayedDB - (releaseRate * releaseTime)
            )
            if measuredDB == nil, displayedDB <= StereoMeterScale.minimumDB {
                displayedDB = -.infinity
            }
        }

        if measuredDB != nil, targetDB >= heldPeakDB {
            heldPeakDB = targetDB
            peakHoldUntil = timestamp + StereoMeterBallistics.peakHoldDuration
        } else if heldPeakDB.isFinite, timestamp > peakHoldUntil {
            let decayStart = max(previousUpdate, peakHoldUntil)
            let decayTime = max(timestamp - decayStart, 0)
            heldPeakDB = max(
                displayedDB.isFinite ? displayedDB : StereoMeterScale.minimumDB,
                heldPeakDB - (StereoMeterBallistics.peakDecayRate * decayTime)
            )
            if measuredDB == nil,
               !displayedDB.isFinite,
               heldPeakDB <= StereoMeterScale.minimumDB {
                heldPeakDB = -.infinity
            }
        }

        isClipped = isClipped || amplitude > 1
        lastUpdate = timestamp
    }

    mutating func skipUnobservedInterval(to timestamp: TimeInterval) {
        lastUpdate = timestamp
    }

    mutating func resetIndicators() {
        heldPeakDB = displayedDB
        peakHoldUntil = lastUpdate ?? 0
        isClipped = false
    }
}
