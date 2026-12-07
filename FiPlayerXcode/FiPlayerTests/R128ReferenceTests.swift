//
//  R128ReferenceTests.swift
//  FiPlayerTests
//

import Foundation
import Testing
@testable import FiPlayer

struct R128ReferenceTests {
    @Test func ebu3341ReferenceToneMeasuresMinus23LUFS() throws {
        let analyzer = try R128Analyzer(sampleRate: sampleRate, channelCount: 2)
        var frameOffset = 0
        try addStereoTone(
            to: analyzer,
            seconds: 20,
            peakDBFS: -23,
            frameOffset: &frameOffset
        )

        let result = try analyzer.finish()

        #expect(abs((result.integratedLUFS ?? 0) - -23) <= 0.1)
        #expect(abs((result.loudnessRangeLU ?? 0) - 0) <= 0.1)
        #expect(result.relativeGateLUFS != nil)
    }

    @Test func twoLevelProgrammeMeasures10LoudnessUnits() throws {
        let analyzer = try R128Analyzer(sampleRate: sampleRate, channelCount: 2)
        var frameOffset = 0
        try addStereoTone(
            to: analyzer,
            seconds: 20,
            peakDBFS: -20,
            frameOffset: &frameOffset
        )
        try addStereoTone(
            to: analyzer,
            seconds: 20,
            peakDBFS: -30,
            frameOffset: &frameOffset
        )

        let result = try analyzer.finish()

        #expect(abs((result.loudnessRangeLU ?? 0) - 10) <= 1)
        #expect(result.integratedLUFS != nil)
    }

    @Test func truePeakFindsAnIntersamplePeak() throws {
        let analyzer = try R128Analyzer(sampleRate: sampleRate, channelCount: 1)
        let amplitude = 0.9
        let frequency = sampleRate / 4
        let frameCount = Int(sampleRate * 2)
        let phaseOffset = Double.pi / 4
        var samples = Array(repeating: 0.0, count: frameCount)

        for frame in 0..<frameCount {
            let phase = 2 * Double.pi * frequency * Double(frame) / sampleRate + phaseOffset
            samples[frame] = amplitude * sin(phase)
        }
        try analyzer.add(interleavedSamples: samples, frameCount: frameCount)

        let result = try analyzer.finish()
        let samplePeakDBFS = 20 * log10(amplitude / sqrt(2))
        let expectedReconstructedPeak = 20 * log10(amplitude)

        #expect((result.truePeakDBTP ?? -100) > samplePeakDBFS + 2)
        #expect(abs((result.truePeakDBTP ?? -100) - expectedReconstructedPeak) < 0.5)
        #expect(result.channelTruePeakDBTP.count == 1)
    }

    @Test func silenceHasNoIntegratedOrTruePeakMeasurement() throws {
        let analyzer = try R128Analyzer(sampleRate: sampleRate, channelCount: 2)
        let frameCount = Int(sampleRate)
        try analyzer.add(
            interleavedSamples: Array(repeating: 0, count: frameCount * 2),
            frameCount: frameCount
        )

        let result = try analyzer.finish()

        #expect(result.integratedLUFS == nil)
        #expect(result.truePeakDBTP == nil)
        #expect(result.channelTruePeakDBTP == [nil, nil])
    }

    @Test func chunkingDoesNotChangeMeasurements() throws {
        let frameCount = Int(sampleRate * 6)
        var samples = Array(repeating: 0.0, count: frameCount * 2)
        for frame in 0..<frameCount {
            let amplitude = frame < frameCount / 2 ? 0.25 : 0.08
            let phase = 2 * Double.pi * 997 * Double(frame) / sampleRate
            samples[frame * 2] = amplitude * sin(phase)
            samples[frame * 2 + 1] = amplitude * sin(phase + 0.2)
        }

        let singleBuffer = try R128Analyzer(sampleRate: sampleRate, channelCount: 2)
        try singleBuffer.add(interleavedSamples: samples, frameCount: frameCount)
        let singleResult = try singleBuffer.finish()

        let chunked = try R128Analyzer(sampleRate: sampleRate, channelCount: 2)
        var frameOffset = 0
        for chunkSize in sequence(first: 137, next: { ($0 * 3 + 17) % 4_099 + 1 }) {
            guard frameOffset < frameCount else { break }
            let frames = min(chunkSize, frameCount - frameOffset)
            let start = frameOffset * 2
            let end = start + frames * 2
            try chunked.add(
                interleavedSamples: Array(samples[start..<end]),
                frameCount: frames
            )
            frameOffset += frames
        }
        let chunkedResult = try chunked.finish()

        #expect(abs((singleResult.integratedLUFS ?? 0) - (chunkedResult.integratedLUFS ?? 0)) < 0.000_001)
        #expect(abs((singleResult.loudnessRangeLU ?? 0) - (chunkedResult.loudnessRangeLU ?? 0)) < 0.000_001)
        #expect(abs((singleResult.truePeakDBTP ?? 0) - (chunkedResult.truePeakDBTP ?? 0)) < 0.000_001)
    }

    private let sampleRate = 48_000.0

    private func addStereoTone(
        to analyzer: R128Analyzer,
        seconds: Double,
        peakDBFS: Double,
        frameOffset: inout Int
    ) throws {
        let totalFrames = Int((seconds * sampleRate).rounded())
        let amplitude = pow(10, peakDBFS / 20)
        let chunkFrames = 4_800
        var writtenFrames = 0

        while writtenFrames < totalFrames {
            let frameCount = min(chunkFrames, totalFrames - writtenFrames)
            var samples = Array(repeating: 0.0, count: frameCount * 2)
            for frame in 0..<frameCount {
                let absoluteFrame = frameOffset + writtenFrames + frame
                let phase = 2 * Double.pi * 1_000 * Double(absoluteFrame) / sampleRate
                let sample = amplitude * sin(phase)
                samples[frame * 2] = sample
                samples[frame * 2 + 1] = sample
            }
            try analyzer.add(interleavedSamples: samples, frameCount: frameCount)
            writtenFrames += frameCount
        }
        frameOffset += totalFrames
    }
}
