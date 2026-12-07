//
//  PCMAnalyzer.swift
//  FiPlayer
//

import AVFoundation
import Foundation

enum PCMAnalyzer {
    private static let chunkFrameCount: AVAudioFrameCount = 32_768

    static func analyze(
        url: URL,
        metadata: AudioFileMetadata = .empty
    ) throws -> AudioAnalysisResult {
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let file = try AVAudioFile(
            forReading: url,
            commonFormat: .pcmFormatFloat64,
            interleaved: false
        )
        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard channelCount > 0 else {
            throw PCMAnalysisError.noAudioChannels
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrameCount) else {
            throw PCMAnalysisError.couldNotCreateBuffer
        }

        var channelAccumulators = Array(repeating: Accumulator(), count: channelCount)
        var combinedAccumulator = Accumulator()
        var dynamicRangeAnalyzer = DR14Analyzer(
            sampleRate: format.sampleRate,
            channelCount: channelCount
        )
        let loudnessAnalyzer = try R128Analyzer(
            sampleRate: format.sampleRate,
            channelCount: channelCount
        )
        var interleavedSamples = Array(
            repeating: 0.0,
            count: Int(chunkFrameCount) * channelCount
        )

        while file.framePosition < file.length {
            try Task.checkCancellation()
            let remaining = file.length - file.framePosition
            let framesToRead = AVAudioFrameCount(min(remaining, AVAudioFramePosition(chunkFrameCount)))
            try file.read(into: buffer, frameCount: framesToRead)
            guard buffer.frameLength > 0 else { break }

            let audioBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            guard audioBuffers.count == channelCount else {
                throw PCMAnalysisError.unexpectedChannelLayout
            }

            for channelIndex in 0..<channelCount {
                guard let data = audioBuffers[channelIndex].mData else {
                    throw PCMAnalysisError.missingChannelData(channelIndex + 1)
                }
                let samples = data.assumingMemoryBound(to: Double.self)
                for frameIndex in 0..<Int(buffer.frameLength) {
                    let sample = samples[frameIndex]
                    channelAccumulators[channelIndex].add(sample)
                    combinedAccumulator.add(sample)
                    dynamicRangeAnalyzer.add(sample, channelIndex: channelIndex)
                    interleavedSamples[frameIndex * channelCount + channelIndex] = sample
                }
            }
            try loudnessAnalyzer.add(
                interleavedSamples: interleavedSamples,
                frameCount: Int(buffer.frameLength)
            )
        }

        let sourceFormat = AudioFormatInfo(format: file.fileFormat)
        let dynamicRange = dynamicRangeAnalyzer.finish()
        let loudness = try loudnessAnalyzer.finish()
        return AudioAnalysisResult(
            url: url,
            duration: Double(file.length) / format.sampleRate,
            sampleRate: format.sampleRate,
            channelCount: channelCount,
            frameCount: Int64(file.length),
            codecName: sourceFormat.formatName,
            sourceFormatSummary: sourceFormat.summary,
            sourceBitDepth: sourceFormat.bitDepth,
            codingKind: sourceFormat.codingKind,
            metadata: metadata,
            combined: combinedAccumulator.metrics,
            dynamicRange: dynamicRange,
            loudness: loudness,
            channels: channelAccumulators.enumerated().map { index, accumulator in
                AudioChannelAnalysis(
                    channelIndex: index + 1,
                    metrics: accumulator.metrics,
                    dynamicRange: dynamicRange.channels[index]
                )
            }
        )
    }
}

private struct Accumulator {
    private var sum = 0.0
    private var sumCompensation = 0.0
    private var sumOfSquares = 0.0
    private var sumOfSquaresCompensation = 0.0
    private var peak = 0.0
    private var clippedSamples: Int64 = 0
    private var samples: Int64 = 0

    mutating func add(_ sample: Double) {
        addCompensated(sample, to: &sum, compensation: &sumCompensation)
        addCompensated(sample * sample, to: &sumOfSquares, compensation: &sumOfSquaresCompensation)
        peak = max(peak, abs(sample))
        if abs(sample) >= 1 {
            clippedSamples += 1
        }
        samples += 1
    }

    private func addCompensated(
        _ value: Double,
        to total: inout Double,
        compensation: inout Double
    ) {
        let correctedValue = value - compensation
        let nextTotal = total + correctedValue
        compensation = (nextTotal - total) - correctedValue
        total = nextTotal
    }

    var metrics: AudioLevelMetrics {
        let divisor = max(Double(samples), 1)
        return AudioLevelMetrics(
            samplePeak: peak,
            rms: sqrt(sumOfSquares / divisor),
            dcOffset: sum / divisor,
            clippedSampleCount: clippedSamples,
            sampleCount: samples
        )
    }
}

private enum PCMAnalysisError: LocalizedError {
    case noAudioChannels
    case couldNotCreateBuffer
    case unexpectedChannelLayout
    case missingChannelData(Int)

    var errorDescription: String? {
        switch self {
        case .noAudioChannels:
            "The file does not contain an audio channel."
        case .couldNotCreateBuffer:
            "FiPlayer could not allocate an analysis buffer."
        case .unexpectedChannelLayout:
            "The decoder returned an unexpected channel layout."
        case let .missingChannelData(channel):
            "The decoder returned no samples for channel \(channel)."
        }
    }
}
