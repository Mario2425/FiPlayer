//
//  R128Analyzer.swift
//  FiPlayer
//

import Foundation

struct AudioLoudnessMetrics: Codable, Equatable, Sendable {
    let integratedLUFS: Double?
    let loudnessRangeLU: Double?
    let truePeakDBTP: Double?
    let relativeGateLUFS: Double?
    let channelTruePeakDBTP: [Double?]

    static let empty = AudioLoudnessMetrics(
        integratedLUFS: nil,
        loudnessRangeLU: nil,
        truePeakDBTP: nil,
        relativeGateLUFS: nil,
        channelTruePeakDBTP: []
    )
}

final class R128Analyzer {
    static let algorithmLabel = "ITU-R BS.1770-5 / EBU R 128 (libebur128 1.2.6)"

    private let channelCount: Int
    private var state: OpaquePointer?
    private var isFinished = false

    init(sampleRate: Double, channelCount: Int) throws {
        self.channelCount = channelCount
        guard (1...64).contains(channelCount),
              sampleRate.isFinite,
              (16.0...2_822_400.0).contains(sampleRate),
              let state = fi_loudness_create(
                  UInt32(channelCount),
                  UInt(sampleRate.rounded())
              ) else {
            throw R128AnalyzerError.couldNotCreateAnalyzer
        }
        self.state = state
    }

    deinit {
        fi_loudness_destroy(state)
    }

    func add(interleavedSamples: [Double], frameCount: Int) throws {
        let (requiredSampleCount, overflow) = frameCount.multipliedReportingOverflow(
            by: channelCount
        )
        guard !isFinished, frameCount >= 0,
              !overflow,
              interleavedSamples.count >= requiredSampleCount else {
            throw R128AnalyzerError.invalidAudioBuffer
        }
        guard frameCount > 0 else { return }

        let result = interleavedSamples.withUnsafeBufferPointer { samples in
            fi_loudness_add_frames(state, samples.baseAddress, frameCount)
        }
        guard result == 0 else {
            throw R128AnalyzerError.libraryFailure(result)
        }
    }

    func finish() throws -> AudioLoudnessMetrics {
        guard !isFinished else {
            throw R128AnalyzerError.alreadyFinished
        }

        var integratedLUFS = 0.0
        var loudnessRangeLU = 0.0
        var relativeGateLUFS = 0.0
        let result = fi_loudness_finish(
            state,
            &integratedLUFS,
            &loudnessRangeLU,
            &relativeGateLUFS
        )
        guard result == 0 else {
            throw R128AnalyzerError.libraryFailure(result)
        }
        isFinished = true

        var channelTruePeaks: [Double?] = []
        channelTruePeaks.reserveCapacity(channelCount)
        for channel in 0..<channelCount {
            var linearPeak = 0.0
            let peakResult = fi_loudness_true_peak(state, UInt32(channel), &linearPeak)
            guard peakResult == 0 else {
                throw R128AnalyzerError.libraryFailure(peakResult)
            }
            channelTruePeaks.append(Self.decibels(linearPeak))
        }

        return AudioLoudnessMetrics(
            integratedLUFS: Self.finiteValue(integratedLUFS),
            loudnessRangeLU: Self.finiteValue(loudnessRangeLU),
            truePeakDBTP: channelTruePeaks.compactMap { $0 }.max(),
            relativeGateLUFS: Self.finiteValue(relativeGateLUFS),
            channelTruePeakDBTP: channelTruePeaks
        )
    }

    private static func finiteValue(_ value: Double) -> Double? {
        value.isFinite ? value : nil
    }

    private static func decibels(_ amplitude: Double) -> Double? {
        guard amplitude.isFinite, amplitude > 0 else { return nil }
        return 20 * log10(amplitude)
    }
}

private enum R128AnalyzerError: LocalizedError {
    case couldNotCreateAnalyzer
    case invalidAudioBuffer
    case alreadyFinished
    case libraryFailure(Int32)

    var errorDescription: String? {
        switch self {
        case .couldNotCreateAnalyzer:
            "FiPlayer could not initialize the loudness analyzer."
        case .invalidAudioBuffer:
            "The loudness analyzer received an invalid audio buffer."
        case .alreadyFinished:
            "The loudness analyzer has already finished this file."
        case let .libraryFailure(code):
            "The loudness analyzer failed with code \(code)."
        }
    }
}
