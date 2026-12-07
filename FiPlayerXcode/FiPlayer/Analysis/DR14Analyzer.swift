//
//  DR14Analyzer.swift
//  FiPlayer
//

import Foundation

struct AudioDynamicRangeMetrics: Codable, Equatable, Sendable {
    let dynamicRangeDB: Double?
    let referencePeakDBFS: Double?
    let loudRMSDBFS: Double?
    let blockCount: Int
    let selectedBlockCount: Int
}

struct AudioDynamicRangeAnalysis: Codable, Equatable, Sendable {
    let score: Int?
    let averageDB: Double?
    let blockDuration: TimeInterval
    let channels: [AudioDynamicRangeMetrics]
}

/// Streaming implementation of the TT/DR14-style offline measurement.
///
/// Each channel is split into non-overlapping three-second blocks. The loudest
/// 20 percent of block RMS values are averaged by power and compared with the
/// second-highest block peak. RMS is sine-normalized, so a full-scale sine is
/// measured as 0 dBFS for this calculation.
struct DR14Analyzer {
    static let blockDuration: TimeInterval = 3
    static let algorithmLabel = "TT DR reference v1"

    private var channels: [ChannelAccumulator]

    init(sampleRate: Double, channelCount: Int) {
        let blockFrameCount = Self.blockFrameCount(for: sampleRate)
        channels = (0..<channelCount).map { _ in
            ChannelAccumulator(blockFrameCount: blockFrameCount)
        }
    }

    static func blockFrameCount(for sampleRate: Double) -> Int {
        // The original TT implementation treats 44.1 kHz as 44.16 kHz when
        // sizing its three-second analysis blocks.
        let effectiveSampleRate = Int(sampleRate.rounded()) == 44_100
            ? 44_160.0
            : sampleRate
        return max(Int((effectiveSampleRate * blockDuration).rounded()), 1)
    }

    mutating func add(_ sample: Double, channelIndex: Int) {
        channels[channelIndex].add(sample)
    }

    mutating func finish() -> AudioDynamicRangeAnalysis {
        let channelResults = channels.map { channel in
            var channel = channel
            return channel.finish()
        }
        let channelValues = channelResults.map { $0.dynamicRangeDB ?? 0 }
        let hasMeasuredChannel = channelResults.contains { $0.dynamicRangeDB != nil }
        let average = hasMeasuredChannel
            ? channelValues.reduce(0, +) / Double(max(channelValues.count, 1))
            : nil

        return AudioDynamicRangeAnalysis(
            score: hasMeasuredChannel ? Self.score(forChannelValues: channelValues) : nil,
            averageDB: average,
            blockDuration: Self.blockDuration,
            channels: channelResults
        )
    }

    static func score(forChannelValues values: [Double]) -> Int? {
        guard !values.isEmpty else { return nil }
        let average = values.reduce(0, +) / Double(values.count)
        return Int(average.rounded(.toNearestOrEven))
    }
}

private struct ChannelAccumulator {
    private static let loudBlockFraction = 0.2
    private static let silencePowerThreshold = 5.960_464_477_539_063e-8
    private static let maximumDynamicRangeDB = 144.494_397_918_710_97

    let blockFrameCount: Int
    private var currentFrameCount = 0
    private var sumOfSquares = 0.0
    private var sumCompensation = 0.0
    private var peak = 0.0
    private var blockRMSValues: [Double] = []
    private var blockPeakValues: [Double] = []

    init(blockFrameCount: Int) {
        self.blockFrameCount = blockFrameCount
    }

    mutating func add(_ sample: Double) {
        addCompensated(sample * sample)
        peak = max(peak, abs(sample))
        currentFrameCount += 1

        if currentFrameCount == blockFrameCount {
            completeBlock()
        }
    }

    mutating func finish() -> AudioDynamicRangeMetrics {
        if currentFrameCount > 0 {
            completeBlock()
        } else if !blockRMSValues.isEmpty {
            // TT DR always reserves a remainder segment. An exact block
            // multiple therefore contributes a zero-valued final segment.
            blockRMSValues.append(0)
            blockPeakValues.append(0)
        }

        guard !blockRMSValues.isEmpty else {
            return emptyMetrics
        }

        let sortedRMS = blockRMSValues.sorted()
        let selectedBlockCount = max(1, Int(Double(sortedRMS.count) * Self.loudBlockFraction))
        let selectedRMS = sortedRMS.suffix(selectedBlockCount)
        let selectedPower = selectedRMS.reduce(0) { $0 + ($1 * $1) }
        let loudRMS = sqrt(selectedPower / Double(selectedBlockCount))

        let sortedPeaks = blockPeakValues.sorted()
        let secondHighestPeak = sortedPeaks.count > 1
            ? sortedPeaks[sortedPeaks.count - 2]
            : sortedPeaks[0]
        let referencePeak = secondHighestPeak > 0
            ? secondHighestPeak
            : sortedPeaks[sortedPeaks.count - 1]
        let dynamicRange = 20 * log10(referencePeak / loudRMS)
        let isValid = selectedPower >= Self.silencePowerThreshold
            && dynamicRange.isFinite
            && abs(dynamicRange) <= Self.maximumDynamicRangeDB

        return AudioDynamicRangeMetrics(
            dynamicRangeDB: isValid ? dynamicRange : nil,
            referencePeakDBFS: decibels(referencePeak),
            loudRMSDBFS: decibels(loudRMS),
            blockCount: blockRMSValues.count,
            selectedBlockCount: selectedBlockCount
        )
    }

    private mutating func completeBlock() {
        guard currentFrameCount > 0 else { return }
        let normalizedRMS = sqrt(2 * sumOfSquares / Double(currentFrameCount))
        blockRMSValues.append(normalizedRMS)
        blockPeakValues.append(peak)
        currentFrameCount = 0
        sumOfSquares = 0
        sumCompensation = 0
        peak = 0
    }

    private mutating func addCompensated(_ value: Double) {
        let correctedValue = value - sumCompensation
        let nextTotal = sumOfSquares + correctedValue
        sumCompensation = (nextTotal - sumOfSquares) - correctedValue
        sumOfSquares = nextTotal
    }

    private func decibels(_ amplitude: Double) -> Double? {
        guard amplitude > 0 else { return nil }
        return 20 * log10(amplitude)
    }

    private var emptyMetrics: AudioDynamicRangeMetrics {
        AudioDynamicRangeMetrics(
            dynamicRangeDB: nil,
            referencePeakDBFS: nil,
            loudRMSDBFS: nil,
            blockCount: 0,
            selectedBlockCount: 0
        )
    }
}
