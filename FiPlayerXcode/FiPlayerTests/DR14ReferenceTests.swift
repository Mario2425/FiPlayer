//
//  DR14ReferenceTests.swift
//  FiPlayerTests
//

import Foundation
import Testing
@testable import FiPlayer

struct DR14ReferenceTests {
    @Test func referenceBlockSizingIncludes44100HzCompatibilityCorrection() {
        #expect(DR14Analyzer.blockFrameCount(for: 44_100) == 132_480)
        #expect(DR14Analyzer.blockFrameCount(for: 48_000) == 144_000)
        #expect(DR14Analyzer.blockFrameCount(for: 96_000) == 288_000)
    }

    @Test func referenceDR12VectorMatchesPublishedEquation() {
        let analysis = analyze(channels: [pulseChannel(activeFrames: [30, 15, 7, 3, 1])])
        let channel = analysis.channels[0]

        #expect(analysis.score == 12)
        #expect(abs((analysis.averageDB ?? 0) - 12.041_199_826_559_248) < 0.000_001)
        #expect(abs((channel.loudRMSDBFS ?? 0) - -12.041_199_826_559_248) < 0.000_001)
        #expect(abs((channel.referencePeakDBFS ?? 1) - 0) < 0.000_001)
        #expect(channel.blockCount == 6)
        #expect(channel.selectedBlockCount == 1)
    }

    @Test func referencePeakRejectsSingleHighestBlockPeak() {
        let channel = pulseChannel(
            activeFrames: [30, 60, 60, 60, 60],
            amplitudes: [1, 0.5, 0.25, 0.125, 0.0625]
        )
        let metrics = analyze(channels: [channel]).channels[0]

        #expect(abs((metrics.referencePeakDBFS ?? 0) - -6.020_599_913_279_624) < 0.000_001)
        #expect(abs((metrics.dynamicRangeDB ?? 0) - 6.020_599_913_279_624) < 0.000_001)
    }

    @Test func exactBlockMultipleKeepsReferenceRemainderSegment() {
        let analysis = analyze(channels: [pulseChannel(activeFrames: Array(repeating: 30, count: 9))])
        let channel = analysis.channels[0]

        #expect(channel.blockCount == 10)
        #expect(channel.selectedBlockCount == 2)
        #expect(analysis.score == 12)
    }

    @Test func exactSingleBlockFallsBackFromSilentRemainderPeak() {
        let analysis = analyze(channels: [pulseChannel(activeFrames: [30])])
        let channel = analysis.channels[0]

        #expect(channel.blockCount == 2)
        #expect(abs((channel.referencePeakDBFS ?? 1) - 0) < 0.000_001)
        #expect(abs((channel.dynamicRangeDB ?? 0) - 12.041_199_826_559_248) < 0.000_001)
        #expect(analysis.score == 12)
    }

    @Test func stereoScoreAveragesChannelsBeforeBankersRounding() {
        let left = pulseChannel(activeFrames: Array(repeating: 30, count: 5))
        let right = pulseChannel(activeFrames: Array(repeating: 120, count: 5))
        let analysis = analyze(channels: [left, right])

        #expect(abs((analysis.channels[0].dynamicRangeDB ?? 0) - 12.041_199_826_559_248) < 0.000_001)
        #expect(abs((analysis.channels[1].dynamicRangeDB ?? 0) - 6.020_599_913_279_624) < 0.000_001)
        #expect(abs((analysis.averageDB ?? 0) - 9.030_899_869_919_436) < 0.000_001)
        #expect(analysis.score == 9)
        #expect(DR14Analyzer.score(forChannelValues: [8, 9]) == 8)
        #expect(DR14Analyzer.score(forChannelValues: [9, 10]) == 10)
    }

    @Test func partialFinalBlockUsesItsActualFrameCount() {
        var channel = pulseChannel(activeFrames: [30, 15, 7, 3, 1])
        channel.append(contentsOf: [1, -1])
        let metrics = analyze(channels: [channel]).channels[0]

        #expect(metrics.blockCount == 6)
        #expect(metrics.selectedBlockCount == 1)
        #expect(abs((metrics.loudRMSDBFS ?? 0) - 3.010_299_956_639_812) < 0.000_001)
    }

    @Test func digitalSilenceRemainsUnavailableInFiPlayerReports() {
        let analysis = analyze(channels: [Array(repeating: 0, count: blockFrameCount * 2)])

        #expect(analysis.score == nil)
        #expect(analysis.averageDB == nil)
        #expect(analysis.channels[0].dynamicRangeDB == nil)
    }

    private let sampleRate = 320.0
    private var blockFrameCount: Int { DR14Analyzer.blockFrameCount(for: sampleRate) }

    private func pulseChannel(
        activeFrames: [Int],
        amplitudes: [Double]? = nil
    ) -> [Double] {
        var samples = Array(repeating: 0.0, count: blockFrameCount * activeFrames.count)
        for (blockIndex, activeFrameCount) in activeFrames.enumerated() {
            let amplitude = amplitudes?[blockIndex] ?? 1
            let blockStart = blockIndex * blockFrameCount
            for frame in 0..<activeFrameCount {
                samples[blockStart + frame] = frame.isMultiple(of: 2) ? amplitude : -amplitude
            }
        }
        return samples
    }

    private func analyze(channels: [[Double]]) -> AudioDynamicRangeAnalysis {
        var analyzer = DR14Analyzer(sampleRate: sampleRate, channelCount: channels.count)
        let frameCount = channels.first?.count ?? 0
        #expect(channels.allSatisfy { $0.count == frameCount })

        for frameIndex in 0..<frameCount {
            for channelIndex in channels.indices {
                analyzer.add(channels[channelIndex][frameIndex], channelIndex: channelIndex)
            }
        }
        return analyzer.finish()
    }
}
