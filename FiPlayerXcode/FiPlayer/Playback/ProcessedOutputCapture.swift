//
//  ProcessedOutputCapture.swift
//  FiPlayer
//

import AVFoundation
import Foundation

enum ProcessedOutputCaptureError: LocalizedError, Equatable {
    case invalidFormat
    case formatChanged

    var errorDescription: String? {
        switch self {
        case .invalidFormat:
            "The processed output format is not available."
        case .formatChanged:
            "The processed output format changed while recording."
        }
    }
}

final class ProcessedOutputCapture: @unchecked Sendable {
    private let format: AVAudioFormat
    private let capacity: AVAudioFrameCount
    private let handler: @Sendable (AVAudioPCMBuffer) -> Void
    private let failureHandler: @Sendable (Error) -> Void
    private let lock = NSLock()
    private let workerQueue = DispatchQueue(label: "FiPlayer.ProcessedOutputCapture", qos: .utility)
    private var available: [AVAudioPCMBuffer]
    private var pending: [AVAudioPCMBuffer] = []
    private var isActive = true
    private var hasReportedFormatFailure = false
    private var droppedFrames: Int64 = 0

    init(
        format: AVAudioFormat,
        capacity: AVAudioFrameCount = 4_096,
        bufferCount: Int = 24,
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        failureHandler: @escaping @Sendable (Error) -> Void
    ) throws {
        guard format.sampleRate > 0, format.channelCount > 0, bufferCount > 0 else {
            throw ProcessedOutputCaptureError.invalidFormat
        }
        self.format = format
        self.capacity = capacity
        self.handler = handler
        self.failureHandler = failureHandler
        available = try (0..<bufferCount).map { _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                throw ProcessedOutputCaptureError.invalidFormat
            }
            return buffer
        }
    }

    func consume(_ source: AVAudioPCMBuffer) {
        guard source.format.isEqual(format), source.frameLength <= capacity else {
            reportFormatFailureOnce()
            return
        }
        guard lock.try() else { return }
        guard isActive, let target = available.popLast() else {
            if isActive { droppedFrames += Int64(source.frameLength) }
            lock.unlock()
            return
        }

        target.frameLength = source.frameLength
        let sourceBuffers = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let targetBuffers = UnsafeMutableAudioBufferListPointer(target.mutableAudioBufferList)
        for (sourceBuffer, targetBuffer) in zip(sourceBuffers, targetBuffers) {
            guard let sourceData = sourceBuffer.mData, let targetData = targetBuffer.mData else { continue }
            memcpy(targetData, sourceData, Int(sourceBuffer.mDataByteSize))
        }
        pending.append(target)
        lock.unlock()

        workerQueue.async { [weak self] in
            self?.drain()
        }
    }

    func stop() -> Int64 {
        lock.lock()
        isActive = false
        lock.unlock()
        workerQueue.sync { drain() }
        lock.lock()
        let result = droppedFrames
        lock.unlock()
        return result
    }

    private func drain() {
        while true {
            lock.lock()
            guard !pending.isEmpty else {
                lock.unlock()
                return
            }
            let buffer = pending.removeFirst()
            lock.unlock()

            handler(buffer)

            lock.lock()
            available.append(buffer)
            lock.unlock()
        }
    }

    private func reportFormatFailureOnce() {
        lock.lock()
        let shouldReport = !hasReportedFormatFailure
        hasReportedFormatFailure = true
        lock.unlock()
        if shouldReport { failureHandler(ProcessedOutputCaptureError.formatChanged) }
    }
}

final class ProcessedOutputCaptureSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var capture: ProcessedOutputCapture?

    func install(_ capture: ProcessedOutputCapture) {
        lock.lock()
        self.capture = capture
        lock.unlock()
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let activeCapture = capture
        lock.unlock()
        activeCapture?.consume(buffer)
    }

    func remove() -> ProcessedOutputCapture? {
        lock.lock()
        defer { lock.unlock() }
        let result = capture
        capture = nil
        return result
    }
}
