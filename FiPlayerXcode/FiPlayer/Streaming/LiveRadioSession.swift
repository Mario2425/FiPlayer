//
//  LiveRadioSession.swift
//  FiPlayer
//

@preconcurrency import AVFoundation
import Foundation

protocol LiveRadioSessioning: AnyObject {
    var onCompressedAudio: ((Data) -> Void)? { get set }
    var onBitrate: (@MainActor (Int) -> Void)? { get set }
    var onFormat: (@MainActor (AVAudioFormat) -> Void)? { get set }
    var onPCMBuffer: (@MainActor (AVAudioPCMBuffer) -> Void)? { get set }
    var onMetadata: (@MainActor (ICYTrackMetadata) -> Void)? { get set }
    var onFailure: (@MainActor (Error) -> Void)? { get set }

    func start()
    func pause()
    func resume()
    func acknowledgePlayed(duration: TimeInterval)
    func stop()
}

extension LiveRadioSessioning {
    var onBitrate: (@MainActor (Int) -> Void)? {
        get { nil }
        set {}
    }
}

final class LiveRadioSession: NSObject, LiveRadioSessioning, URLSessionDataDelegate, @unchecked Sendable {
    private var compressedAudioHandler: ((Data) -> Void)?
    var onCompressedAudio: ((Data) -> Void)? {
        get { stateLock.withLock { compressedAudioHandler } }
        set { stateLock.withLock { compressedAudioHandler = newValue } }
    }
    var onFormat: (@MainActor (AVAudioFormat) -> Void)?
    var onBitrate: (@MainActor (Int) -> Void)?
    var onPCMBuffer: (@MainActor (AVAudioPCMBuffer) -> Void)?
    var onMetadata: (@MainActor (ICYTrackMetadata) -> Void)?
    var onFailure: (@MainActor (Error) -> Void)?

    private let inspection: StreamInspection
    private let decoder: any RadioAudioDecoding
    private var oggFLACDemultiplexer: OggFLACDemultiplexer?
    private let delegateQueue: OperationQueue
    private let stateLock = NSLock()
    private var demultiplexer: ICYAudioDemultiplexer
    private var budget = StreamBufferBudget()
    private var bitrateMeter = StreamBitrateMeter()
    private var task: URLSessionDataTask?
    private var session: URLSession!
    private var isStopped = false
    private var isUserPaused = false
    private var isTaskSuspended = false
    private var lastTrackMetadata: ICYTrackMetadata?
    private var lastNetworkActivity = ContinuousClock.now
    private var streamStartedAt = ContinuousClock.now
    private var hasReceivedAudio = false
    private var hasDecodedAudio = false
    private var stallWatchdog: Task<Void, Never>?
    private let livenessPolicy: StreamLivenessPolicy

    init(
        inspection: StreamInspection,
        livenessPolicy: StreamLivenessPolicy = .standard,
        configuration: URLSessionConfiguration = .ephemeral
    ) throws {
        guard inspection.isPlayableDirectStream else {
            throw StreamError.unsupportedForPlayback
        }

        self.inspection = inspection
        self.livenessPolicy = livenessPolicy
        if inspection.codec == .opus {
            decoder = OggOpusDecoder()
        } else {
            decoder = try CompressedStreamDecoder(codec: inspection.codec)
        }
        oggFLACDemultiplexer = inspection.isOggFLAC ? OggFLACDemultiplexer() : nil
        demultiplexer = ICYAudioDemultiplexer(metadataInterval: inspection.metadataInterval)
        delegateQueue = OperationQueue()
        delegateQueue.name = "FiPlayer.LiveRadioSession"
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.qualityOfService = .userInitiated
        super.init()

        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)

        decoder.onFormat = { [weak self] format in
            guard let callback = self?.onFormat else { return }
            Task { @MainActor in callback(format) }
        }
        decoder.onPCMBuffer = { [weak self] buffer in
            self?.receivedDecodedBuffer(buffer)
        }
        decoder.onPacketTiming = { [weak self] bytes, seconds in
            guard let self, let bitrate = bitrateMeter.add(bytes: bytes, seconds: seconds),
                  let callback = onBitrate else { return }
            Task { @MainActor in callback(bitrate) }
        }
    }

    func start() {
        stateLock.lock()
        guard task == nil, !isStopped else {
            stateLock.unlock()
            return
        }
        var request = URLRequest(url: inspection.resolvedURL)
        request.setValue("1", forHTTPHeaderField: "Icy-MetaData")
        request.setValue("FiPlayer/1", forHTTPHeaderField: "User-Agent")
        let newTask = session.dataTask(with: request)
        task = newTask
        lastNetworkActivity = .now
        streamStartedAt = .now
        hasDecodedAudio = false
        startStallWatchdogLocked()
        stateLock.unlock()
        newTask.resume()
    }

    func pause() {
        stateLock.lock()
        isUserPaused = true
        updateTaskSuspensionLocked()
        stateLock.unlock()
    }

    func resume() {
        stateLock.lock()
        if isUserPaused, !hasDecodedAudio {
            streamStartedAt = .now
        }
        isUserPaused = false
        updateTaskSuspensionLocked()
        stateLock.unlock()
    }

    func acknowledgePlayed(duration: TimeInterval) {
        stateLock.lock()
        _ = budget.acknowledge(duration)
        updateTaskSuspensionLocked()
        stateLock.unlock()
    }

    func stop() {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return
        }
        isStopped = true
        if isTaskSuspended {
            task?.resume()
            isTaskSuspended = false
        }
        let activeTask = task
        task = nil
        budget.reset()
        let watchdog = stallWatchdog
        stallWatchdog = nil
        stateLock.unlock()

        watchdog?.cancel()
        activeTask?.cancel()
        session.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let response = response as? HTTPURLResponse,
              (200...299).contains(response.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            completionHandler(.cancel)
            fail(status == 0 ? StreamError.invalidResponse : StreamError.requestFailed(status))
            return
        }

        let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            result[String(describing: pair.key).lowercased()] = String(describing: pair.value)
        }
        let interval = headers["icy-metaint"].flatMap(Int.init) ?? inspection.metadataInterval
        demultiplexer = ICYAudioDemultiplexer(metadataInterval: interval)
        recordNetworkActivity()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        stateLock.lock()
        let stopped = isStopped
        lastNetworkActivity = .now
        stateLock.unlock()
        guard !stopped else { return }

        let result = demultiplexer.consume(data)
        if !result.audio.isEmpty {
            stateLock.withLock {
                if !isStopped {
                    hasReceivedAudio = true
                    compressedAudioHandler?(result.audio)
                }
            }
        }
        for block in result.metadataBlocks {
            guard let metadata = ICYMetadataParser.parse(block), metadata != lastTrackMetadata else {
                continue
            }
            lastTrackMetadata = metadata
            if let callback = onMetadata {
                Task { @MainActor in callback(metadata) }
            }
        }
        do {
            let decoderInput: Data
            if var demultiplexer = oggFLACDemultiplexer {
                decoderInput = try demultiplexer.consume(result.audio)
                oggFLACDemultiplexer = demultiplexer
            } else {
                decoderInput = result.audio
            }
            try decoder.append(decoderInput)
        } catch {
            fail(error)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        stateLock.lock()
        let stopped = isStopped
        stateLock.unlock()
        guard !stopped else { return }

        if let error = error as? URLError, error.code == .cancelled {
            return
        }
        fail(error ?? StreamError.connectionEnded)
    }

    private func receivedDecodedBuffer(_ buffer: AVAudioPCMBuffer) {
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        stateLock.lock()
        hasDecodedAudio = true
        _ = budget.add(duration)
        updateTaskSuspensionLocked()
        let stopped = isStopped
        stateLock.unlock()
        guard !stopped, let callback = onPCMBuffer else { return }
        Task { @MainActor in callback(buffer) }
    }

    private func updateTaskSuspensionLocked() {
        let shouldSuspend = isUserPaused || budget.isBackpressured
        guard shouldSuspend != isTaskSuspended, let task else { return }
        if shouldSuspend {
            task.suspend()
        } else {
            lastNetworkActivity = .now
            task.resume()
        }
        isTaskSuspended = shouldSuspend
    }

    private func recordNetworkActivity() {
        stateLock.lock()
        lastNetworkActivity = .now
        stateLock.unlock()
    }

    private func startStallWatchdogLocked() {
        stallWatchdog?.cancel()
        stallWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }

                if let failure = self.livenessFailure() {
                    self.fail(failure)
                    return
                }
            }
        }
    }

    private func livenessFailure() -> StreamError? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isStopped, !isTaskSuspended else { return nil }
        let now = ContinuousClock.now
        return livenessPolicy.failure(
            networkIdle: lastNetworkActivity.duration(to: now),
            startupElapsed: streamStartedAt.duration(to: now),
            hasReceivedAudio: hasReceivedAudio,
            hasDecodedAudio: hasDecodedAudio
        )
    }

    private func fail(_ error: Error) {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return
        }
        isStopped = true
        if isTaskSuspended {
            task?.resume()
            isTaskSuspended = false
        }
        task?.cancel()
        task = nil
        let watchdog = stallWatchdog
        stallWatchdog = nil
        stateLock.unlock()
        watchdog?.cancel()
        session.invalidateAndCancel()

        guard let callback = onFailure else { return }
        Task { @MainActor in callback(error) }
    }
}
