//
//  PlaybackEngine.swift
//  FiPlayer
//
//  Created by Codex on 14.06.2026.
//

import AppKit
import AVFoundation
import Combine
import CoreAudio
import SwiftUI

enum PlaybackState: Equatable {
    case idle
    case ready
    case connecting
    case buffering
    case reconnecting(attempt: Int, maximum: Int)
    case playing
    case paused
    case stopped
    case finished
    case failed(String)

    var statusText: String {
        switch self {
        case .idle:
            "Ready"
        case .ready:
            "Loaded"
        case .connecting:
            "Connecting"
        case .buffering:
            "Buffering"
        case let .reconnecting(attempt, maximum):
            "Reconnecting \(attempt)/\(maximum)"
        case .playing:
            "Playing"
        case .paused:
            "Paused"
        case .stopped:
            "Stopped"
        case .finished:
            "Finished"
        case let .failed(message):
            message
        }
    }
}

@MainActor
final class PlaybackEngine: ObservableObject {
    @Published private(set) var currentTrack: TrackInfo?
    @Published private(set) var currentStream: LiveStreamInfo?
    @Published private(set) var state: PlaybackState = .idle
    @Published private(set) var outputFormat: AudioFormatInfo?
    @Published private(set) var selectedOutputDeviceID: AudioObjectID?
    @Published private(set) var queue: [QueuedTrack] = []
    @Published private(set) var currentQueueIndex: Int?
    @Published private(set) var lastQueueError: String?
    @Published private(set) var lastStreamFailure: String?
    @Published private(set) var streamRecordingState: StreamRecordingState = .idle

    private let sourceLoader: PCMSourceLoading
    private let output: any PCMOutputRouting
    private let dspGraph: DSPGraph
    private let streamSessionFactory: (StreamInspection) throws -> any LiveRadioSessioning
    private let reconnectPolicy: StreamReconnectPolicy
    private let reconnectSleep: @Sendable (TimeInterval) async throws -> Void
    private var dspCancellables = Set<AnyCancellable>()
    private var currentSource: PCMTrackSource?
    private var scheduledStartFrame: AVAudioFramePosition = 0
    private var pausedFrame: AVAudioFramePosition = 0
    private var isFileScheduled = false
    private var scheduleGeneration = UUID()
    private var renderOriginFrame: AVAudioFramePosition = 0
    private var prefetchedSource: PCMTrackSource?
    private var prefetchedQueueIndex: Int?
    private var systemMediaController: SystemMediaController?
    private var liveSession: (any LiveRadioSessioning)?
    private var streamGeneration = UUID()
    private var streamAttemptGeneration = UUID()
    private var reconnectTask: Task<Void, Never>?
    private var streamRetryCount = 0
    private var scheduledStreamDuration: TimeInterval = 0
    private var originalStreamRecorder: OriginalStreamRecorder?
    private var convertedStreamRecorder: ConvertedStreamRecorder?
    private let streamStartupDuration: TimeInterval = 0.6

    init(
        sourceLoader: PCMSourceLoading = SystemPCMSourceLoader(),
        output: (any PCMOutputRouting)? = nil,
        dspGraph: DSPGraph? = nil,
        enableSystemMediaControls: Bool = true,
        streamSessionFactory: @escaping (StreamInspection) throws -> any LiveRadioSessioning = {
            if $0.delivery == .hls {
                try HLSRadioSession(inspection: $0)
            } else {
                try LiveRadioSession(inspection: $0)
            }
        },
        reconnectPolicy: StreamReconnectPolicy = .standard,
        reconnectSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { delay in
            try await Task<Never, Never>.sleep(
                nanoseconds: UInt64(max(delay, 0) * 1_000_000_000)
            )
        }
    ) {
        let resolvedDSPGraph = dspGraph ?? DSPGraph()
        self.sourceLoader = sourceLoader
        self.output = output ?? PCMOutputEngine()
        self.dspGraph = resolvedDSPGraph
        self.streamSessionFactory = streamSessionFactory
        self.reconnectPolicy = reconnectPolicy
        self.reconnectSleep = reconnectSleep
        self.output.configurePreamp(resolvedDSPGraph.configuration)
        self.output.configureEqualizer(resolvedDSPGraph.equalizerConfiguration)
        resolvedDSPGraph.$preampGainDB
            .combineLatest(resolvedDSPGraph.$isPreampEnabled)
            .sink { [weak self] gainDB, isEnabled in
                self?.output.configurePreamp(
                    PreampConfiguration(gainDB: gainDB, isEnabled: isEnabled)
                )
                self?.recordCurrentProcessingSnapshot()
            }
            .store(in: &dspCancellables)
        Publishers.CombineLatest3(
            resolvedDSPGraph.$bands,
            resolvedDSPGraph.$isEqualizerEnabled,
            resolvedDSPGraph.$equalizerSampleRate
        )
        .sink { [weak self] bands, isEnabled, sampleRate in
            self?.output.configureEqualizer(
                EqualizerConfiguration(
                    bands: bands,
                    isEnabled: isEnabled,
                    sampleRate: sampleRate
                )
            )
            self?.recordCurrentProcessingSnapshot()
        }
        .store(in: &dspCancellables)
        updateOutputFormat()
        if enableSystemMediaControls {
            systemMediaController = SystemMediaController(playback: self)
        }
    }

    var isPlaying: Bool {
        switch state {
        case .playing, .connecting, .buffering, .reconnecting:
            true
        case .idle, .ready, .paused, .stopped, .finished, .failed:
            false
        }
    }

    var canRetryStream: Bool {
        guard currentStream != nil, liveSession == nil else { return false }
        if case .failed = state { return true }
        return false
    }

    var status: String {
        state.statusText
    }

    var currentTime: TimeInterval {
        guard let source = currentSource else { return 0 }
        return Double(currentFrame) / source.processingSampleRate
    }

    var canGoToPreviousTrack: Bool {
        guard let currentQueueIndex else { return false }
        return currentQueueIndex > 0 || currentTime > 0
    }

    var canGoToNextTrack: Bool {
        guard let currentQueueIndex else { return false }
        return queue.indices.contains(currentQueueIndex + 1)
    }

    func openAudioFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = SupportedAudioFileType.contentTypes
        panel.allowsOtherFileTypes = false
        panel.message = "Choose a supported audio file for FiPlayer"

        panel.begin { [weak self] response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            Task { @MainActor in
                self?.replaceQueue(with: panel.urls)
            }
        }
    }

    func load(url: URL) {
        replaceQueue(with: [url])
    }

    func playStream(_ inspection: StreamInspection) {
        finishStreamRecording()
        stopAndUnloadCurrentTrack()
        queue = []
        lastQueueError = nil
        currentStream = LiveStreamInfo(inspection: inspection, decodedFormat: nil)
        state = .connecting
        scheduledStreamDuration = 0
        streamRetryCount = 0
        streamGeneration = UUID()
        startStreamAttempt(inspection, generation: streamGeneration)
    }

    func chooseOriginalStreamRecordingDestination() {
        guard let stream = currentStream,
              !streamRecordingState.isActive,
              originalStreamRecorder == nil,
              convertedStreamRecorder == nil else { return }
        let fileExtension: String
        switch stream.inspection.codec {
        case .mp3:
            fileExtension = "mp3"
        case .flac:
            fileExtension = stream.inspection.isOggFLAC ? "oga" : "flac"
        case .aac, .aacPlus:
            fileExtension = "aac"
        case .hls:
            fileExtension = "hls"
        case .opus, .unknown:
            return
        }
        let filename = "\(recordingFilenameBase(for: stream.stationName)).\(fileExtension)"
        chooseRecordingFolder(filename: filename) { [weak self] destinationURL, access in
            self?.startOriginalStreamRecording(to: destinationURL, folderAccess: access)
        }
    }

    func startOriginalStreamRecording(to destinationURL: URL, folderAccess: RecordingFolderAccess? = nil) {
        guard let stream = currentStream,
              !streamRecordingState.isActive,
              originalStreamRecorder == nil,
              convertedStreamRecorder == nil else { return }
        do {
            let recorder = try OriginalStreamRecorder(destinationURL: destinationURL, stream: stream, folderAccess: folderAccess)
            originalStreamRecorder = recorder
            setOriginalRecordingHandler(recorder, on: liveSession)
            if let metadata = stream.nowPlaying {
                recorder.record(metadata: metadata)
            }
            streamRecordingState = .recording(recorder.progress())
        } catch {
            streamRecordingState = .failed(error.localizedDescription)
        }
    }

    func stopStreamRecording() {
        finishStreamRecording()
    }

    func chooseConvertedStreamRecordingDestination(preset: ConvertedRecordingPreset) {
        guard let stream = currentStream,
              !streamRecordingState.isActive,
              stream.decodedFormat != nil,
              originalStreamRecorder == nil,
              convertedStreamRecorder == nil else { return }
        let fileExtension = preset.format.fileExtension
        let filename = "\(recordingFilenameBase(for: stream.stationName)).\(fileExtension)"
        chooseRecordingFolder(filename: filename) { [weak self] destinationURL, access in
            self?.startConvertedStreamRecording(to: destinationURL, preset: preset, folderAccess: access)
        }
    }

    func startConvertedStreamRecording(
        to destinationURL: URL, preset: ConvertedRecordingPreset, folderAccess: RecordingFolderAccess? = nil
    ) {
        guard let stream = currentStream,
              !streamRecordingState.isActive,
              stream.decodedFormat != nil,
              originalStreamRecorder == nil,
              convertedStreamRecorder == nil else { return }
        do {
            let recorder = try ConvertedStreamRecorder(
                destinationURL: destinationURL,
                stream: stream,
                preset: preset,
                folderAccess: folderAccess
            )
            convertedStreamRecorder = recorder
            if let metadata = stream.nowPlaying { recorder.record(metadata: metadata) }
            streamRecordingState = .recording(recorder.progress())
        } catch {
            streamRecordingState = .failed(error.localizedDescription)
        }
    }

    func chooseProcessedStreamRecordingDestination(preset: ConvertedRecordingPreset) {
        guard let stream = currentStream,
              !streamRecordingState.isActive,
              stream.decodedFormat != nil,
              originalStreamRecorder == nil,
              convertedStreamRecorder == nil else { return }
        let fileExtension = preset.format.fileExtension
        let filename = "\(recordingFilenameBase(for: stream.stationName)) Processed.\(fileExtension)"
        chooseRecordingFolder(filename: filename) { [weak self] destinationURL, access in
            self?.startProcessedStreamRecording(to: destinationURL, preset: preset, folderAccess: access)
        }
    }

    func startProcessedStreamRecording(
        to destinationURL: URL, preset: ConvertedRecordingPreset, folderAccess: RecordingFolderAccess? = nil
    ) {
        guard let stream = currentStream,
              !streamRecordingState.isActive,
              stream.decodedFormat != nil,
              originalStreamRecorder == nil,
              convertedStreamRecorder == nil else { return }
        do {
            let recorder = try ConvertedStreamRecorder(
                destinationURL: destinationURL,
                stream: stream,
                preset: preset,
                mode: .processedOutput,
                processingSnapshot: currentProcessingSnapshot(),
                folderAccess: folderAccess
            )
            try output.startProcessedOutputCapture(
                handler: { [weak recorder] buffer in recorder?.appendSynchronously(buffer) },
                failureHandler: { [weak recorder] error in recorder?.fail(error) }
            )
            convertedStreamRecorder = recorder
            if let metadata = stream.nowPlaying { recorder.record(metadata: metadata) }
            streamRecordingState = .recording(recorder.progress())
        } catch {
            _ = output.stopProcessedOutputCapture()
            streamRecordingState = .failed(error.localizedDescription)
        }
    }

    func refreshStreamRecordingStatus() {
        let progress = originalStreamRecorder?.progress() ?? convertedStreamRecorder?.progress()
        guard let progress else { return }
        if let errorMessage = progress.errorMessage {
            let original = originalStreamRecorder
            let converted = convertedStreamRecorder
            originalStreamRecorder = nil
            convertedStreamRecorder = nil
            setOriginalRecordingHandler(nil, on: liveSession)
            if converted?.mode == .processedOutput {
                _ = output.stopProcessedOutputCapture()
            }
            original?.cancel()
            converted?.cancel()
            streamRecordingState = .failed(errorMessage)
        } else {
            streamRecordingState = .recording(progress)
        }
    }

    func replaceQueue(with urls: [URL]) {
        let preparedTracks = prepareQueueTracks(from: urls)
        guard !preparedTracks.isEmpty else { return }

        stopAndUnloadCurrentTrack()
        queue = preparedTracks
        loadQueueItem(at: 0, autoplay: false)
    }

    func appendToQueue(urls: [URL]) {
        let preparedTracks = prepareQueueTracks(from: urls)
        guard !preparedTracks.isEmpty else { return }

        let wasEmpty = queue.isEmpty
        queue.append(contentsOf: preparedTracks)
        if wasEmpty {
            loadQueueItem(at: 0, autoplay: false)
        }
    }

    func playQueueItem(id: QueuedTrack.ID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        loadQueueItem(at: index, autoplay: true)
    }

    func playPreviousTrack() {
        guard let currentQueueIndex else { return }
        if currentTime > 3 || currentQueueIndex == 0 {
            seek(to: 0)
            if state != .playing {
                play()
            }
            return
        }
        loadQueueItem(at: currentQueueIndex - 1, autoplay: true)
    }

    func playNextTrack() {
        guard let currentQueueIndex, queue.indices.contains(currentQueueIndex + 1) else { return }
        loadQueueItem(at: currentQueueIndex + 1, autoplay: true)
    }

    func clearQueue() {
        stopAndUnloadCurrentTrack()
        queue = []
        currentQueueIndex = nil
        lastQueueError = nil
    }

    private func loadQueueItem(at index: Int, autoplay: Bool) {
        guard queue.indices.contains(index) else { return }
        invalidateSchedule()
        output.stop()

        do {
            let source = try sourceLoader.load(url: queue[index].url)
            dspGraph.setEqualizerSampleRate(source.processingSampleRate)
            currentSource = source
            currentTrack = source.trackInfo
            currentStream = nil
            currentQueueIndex = index
            pausedFrame = 0
            scheduledStartFrame = 0
            state = .ready
            if autoplay {
                play()
            }
        } catch {
            currentSource = nil
            currentTrack = nil
            currentQueueIndex = nil
            state = .failed(error.localizedDescription)
        }
    }

    func togglePlayback() {
        guard currentSource != nil || currentStream != nil else {
            openAudioFile()
            return
        }

        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        if currentStream != nil {
            if liveSession == nil {
                retryStream()
                return
            }
            liveSession?.resume()
            do {
                if scheduledStreamDuration > 0 {
                    try output.play()
                    updateOutputFormat()
                    state = .playing
                } else {
                    state = .buffering
                }
            } catch {
                state = .failed("Playback failed: \(error.localizedDescription)")
            }
            return
        }

        guard let source = currentSource else { return }

        if state == .finished || pausedFrame >= source.length {
            pausedFrame = 0
            scheduledStartFrame = 0
            invalidateSchedule()
        }

        do {
            if !isFileScheduled {
                try scheduleCurrentSource(from: pausedFrame)
            }
            try output.play()
            updateOutputFormat()
            state = .playing
        } catch {
            state = .failed("Playback failed: \(error.localizedDescription)")
        }
    }

    func pause() {
        if currentStream != nil {
            guard isPlaying else { return }
            reconnectTask?.cancel()
            reconnectTask = nil
            liveSession?.pause()
            output.pause()
            state = .paused
            return
        }

        guard state == .playing else { return }
        pausedFrame = currentFrame
        output.pause()
        state = .paused
    }

    func stop() {
        if currentStream != nil {
            finishStreamRecording()
            invalidateStream()
            output.stop()
            dspGraph.resetMeter()
            state = .stopped
            return
        }

        invalidateSchedule()
        output.stop()
        pausedFrame = 0
        scheduledStartFrame = 0
        dspGraph.resetMeter()
        state = currentTrack == nil ? .idle : .stopped
    }

    func retryStream() {
        guard let stream = currentStream else { return }
        lastStreamFailure = nil
        setOriginalRecordingHandler(nil, on: liveSession)
        originalStreamRecorder?.endConnection(reason: "Manual retry")
        convertedStreamRecorder?.endConnection(reason: "Manual retry")
        reconnectTask?.cancel()
        reconnectTask = nil
        liveSession?.stop()
        liveSession = nil
        output.stop()
        scheduledStreamDuration = 0
        streamRetryCount = 0
        streamGeneration = UUID()
        dspGraph.resetMeter()
        state = .connecting
        startStreamAttempt(stream.inspection, generation: streamGeneration)
    }

    func refreshDSPMeters(at date: Date = Date()) {
        dspGraph.updateMeter(output.readAndResetDSPMeter(), at: date)
    }

    func readOutputScope() -> [SIMD2<Float>]? { output.readOutputScope() }

    func shutdown() {
        let original = originalStreamRecorder
        let converted = convertedStreamRecorder
        if converted?.mode == .processedOutput {
            let droppedFrames = output.stopProcessedOutputCapture()
            converted?.recordDroppedFrames(droppedFrames)
        }
        originalStreamRecorder = nil
        convertedStreamRecorder = nil
        setOriginalRecordingHandler(nil, on: liveSession)
        invalidateSchedule()
        invalidateStream()
        if let original {
            do {
                streamRecordingState = .completed(try original.finishSynchronously())
            } catch {
                streamRecordingState = .failed(error.localizedDescription)
            }
        } else if let converted {
            do {
                streamRecordingState = .completed(try converted.finishSynchronously())
            } catch {
                streamRecordingState = .failed(error.localizedDescription)
            }
        }
        systemMediaController?.shutdown()
        systemMediaController = nil
        output.shutdown()
        dspGraph.resetMeter()
    }

    func seek(to time: TimeInterval) {
        guard let source = currentSource else { return }
        let target = AVAudioFramePosition(time * source.processingSampleRate)
        let clamped = min(max(target, 0), source.length)
        let shouldResume = state == .playing

        invalidateSchedule()
        output.stop()
        pausedFrame = clamped

        if clamped == source.length {
            state = .finished
            return
        }

        do {
            try scheduleCurrentSource(from: clamped)
            if shouldResume {
                try output.play()
                updateOutputFormat()
                state = .playing
            } else {
                state = .paused
            }
        } catch {
            state = .failed("Could not seek: \(error.localizedDescription)")
        }
    }

    func selectOutputDevice(_ deviceID: AudioObjectID?, forceReconfiguration: Bool = false) {
        guard let deviceID else { return }
        guard forceReconfiguration || deviceID != selectedOutputDeviceID else { return }

        if let stream = currentStream {
            let shouldResume = isPlaying
            invalidateStream()
            output.stop()
            do {
                try output.selectOutputDevice(deviceID)
                selectedOutputDeviceID = deviceID
                updateOutputFormat()
                if shouldResume {
                    playStream(stream.inspection)
                } else {
                    currentStream = stream
                    state = .stopped
                }
            } catch {
                currentStream = stream
                state = .failed(error.localizedDescription)
            }
            return
        }

        let shouldResume = state == .playing
        let resumeFrame = currentFrame
        invalidateSchedule()
        output.stop()

        do {
            try output.selectOutputDevice(deviceID)
            selectedOutputDeviceID = deviceID
            pausedFrame = resumeFrame
            updateOutputFormat()

            guard let source = currentSource else { return }
            guard resumeFrame < source.length else {
                state = .finished
                return
            }
            try scheduleCurrentSource(from: resumeFrame)
            if shouldResume {
                try output.play()
                updateOutputFormat()
                state = .playing
            } else if state != .ready && state != .stopped {
                state = .paused
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private var currentFrame: AVAudioFramePosition {
        guard state == .playing, let renderedFrame = output.renderedFrame else {
            return pausedFrame
        }
        let frameWithinSegment = max(renderedFrame - renderOriginFrame, 0)
        guard let source = currentSource else { return pausedFrame }
        return min(scheduledStartFrame + frameWithinSegment, source.length)
    }

    private func scheduleCurrentSource(from startFrame: AVAudioFramePosition) throws {
        guard let source = currentSource else { return }
        guard startFrame < source.length else {
            pausedFrame = source.length
            state = .finished
            return
        }

        scheduledStartFrame = startFrame
        pausedFrame = startFrame
        renderOriginFrame = 0
        isFileScheduled = true
        let generation = UUID()
        scheduleGeneration = generation
        let queueIndex = currentQueueIndex

        try output.schedule(source: source, from: startFrame) { [weak self] in
            self?.scheduledSegmentDidFinish(
                source: source,
                queueIndex: queueIndex,
                startFrame: startFrame,
                generation: generation
            )
        }

        do {
            try prefetchNextTrack(after: queueIndex, generation: generation)
        } catch {
            prefetchedSource = nil
            prefetchedQueueIndex = nil
            lastQueueError = "Could not prepare the next track: \(error.localizedDescription)"
        }
    }

    private func prefetchNextTrack(after queueIndex: Int?, generation: UUID) throws {
        guard
            let queueIndex,
            queue.indices.contains(queueIndex + 1),
            let currentSource
        else {
            prefetchedSource = nil
            prefetchedQueueIndex = nil
            return
        }

        let nextIndex = queueIndex + 1
        let nextSource = try sourceLoader.load(url: queue[nextIndex].url)
        guard currentSource.canTransitionGaplessly(to: nextSource) else {
            prefetchedSource = nil
            prefetchedQueueIndex = nil
            return
        }

        prefetchedSource = nextSource
        prefetchedQueueIndex = nextIndex
        try output.schedule(source: nextSource, from: 0) { [weak self] in
            self?.scheduledSegmentDidFinish(
                source: nextSource,
                queueIndex: nextIndex,
                startFrame: 0,
                generation: generation
            )
        }
    }

    private func scheduledSegmentDidFinish(
        source: PCMTrackSource,
        queueIndex: Int?,
        startFrame: AVAudioFramePosition,
        generation: UUID
    ) {
        guard scheduleGeneration == generation, currentQueueIndex == queueIndex else { return }

        pausedFrame = source.length
        let completedFrameCount = source.length - startFrame
        if
            let nextSource = prefetchedSource,
            let nextIndex = prefetchedQueueIndex,
            nextIndex == (queueIndex ?? -1) + 1
        {
            renderOriginFrame += completedFrameCount
            currentSource = nextSource
            currentTrack = nextSource.trackInfo
            currentQueueIndex = nextIndex
            scheduledStartFrame = 0
            pausedFrame = 0
            prefetchedSource = nil
            prefetchedQueueIndex = nil
            isFileScheduled = true

            do {
                try prefetchNextTrack(after: nextIndex, generation: generation)
            } catch {
                lastQueueError = "Could not prepare the next track: \(error.localizedDescription)"
            }
            return
        }

        isFileScheduled = false
        if let queueIndex, queue.indices.contains(queueIndex + 1) {
            loadQueueItem(at: queueIndex + 1, autoplay: true)
        } else {
            state = .finished
        }
    }

    private func prepareQueueTracks(from urls: [URL]) -> [QueuedTrack] {
        var errors: [String] = []
        var tracks: [QueuedTrack] = []

        for url in urls {
            do {
                let source = try sourceLoader.load(url: url)
                tracks.append(QueuedTrack(trackInfo: source.trackInfo))
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        lastQueueError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        if tracks.isEmpty, let lastQueueError {
            state = .failed(lastQueueError)
        }
        return tracks
    }

    private func stopAndUnloadCurrentTrack() {
        finishStreamRecording()
        invalidateSchedule()
        invalidateStream()
        output.stop()
        currentSource = nil
        currentTrack = nil
        currentStream = nil
        currentQueueIndex = nil
        pausedFrame = 0
        scheduledStartFrame = 0
        dspGraph.resetMeter()
        state = .idle
    }

    private func invalidateSchedule() {
        scheduleGeneration = UUID()
        isFileScheduled = false
        renderOriginFrame = 0
        prefetchedSource = nil
        prefetchedQueueIndex = nil
    }

    private func setOriginalRecordingHandler(_ recorder: OriginalStreamRecorder?, on session: LiveRadioSessioning?) {
        if let hls = session as? HLSRadioSession {
            if let recorder {
                hls.setOriginalSegmentHandler { [weak recorder] in recorder?.appendHLSSegment($0) }
            } else {
                hls.setOriginalSegmentHandler(nil)
            }
        } else if let recorder {
            session?.onCompressedAudio = { [weak recorder] in recorder?.append($0) }
        } else {
            session?.onCompressedAudio = nil
        }
    }

    private func invalidateStream() {
        streamGeneration = UUID()
        lastStreamFailure = nil
        streamAttemptGeneration = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        liveSession?.stop()
        setOriginalRecordingHandler(nil, on: liveSession)
        liveSession = nil
        scheduledStreamDuration = 0
        streamRetryCount = 0
    }

    private func startStreamAttempt(_ inspection: StreamInspection, generation: UUID) {
        guard streamGeneration == generation, currentStream != nil, state != .paused else { return }
        let attemptGeneration = UUID()
        streamAttemptGeneration = attemptGeneration
        state = .connecting
        currentStream?.measuredBitrateKbps = nil

        do {
            let session = try streamSessionFactory(inspection)
            liveSession = session
            setOriginalRecordingHandler(originalStreamRecorder, on: session)
            session.onBitrate = { [weak self] bitrate in
                guard let self, streamGeneration == generation,
                      streamAttemptGeneration == attemptGeneration,
                      currentStream?.measuredBitrateKbps != bitrate else { return }
                currentStream?.measuredBitrateKbps = bitrate
            }
            session.onFormat = { [weak self] format in
                self?.streamDidResolveFormat(
                    format,
                    generation: generation,
                    attemptGeneration: attemptGeneration
                )
            }
            session.onPCMBuffer = { [weak self] buffer in
                self?.streamDidDecode(
                    buffer,
                    generation: generation,
                    attemptGeneration: attemptGeneration
                )
            }
            session.onMetadata = { [weak self] metadata in
                self?.streamDidUpdateMetadata(
                    metadata,
                    generation: generation,
                    attemptGeneration: attemptGeneration
                )
            }
            session.onFailure = { [weak self] error in
                self?.streamDidFail(
                    error,
                    generation: generation,
                    attemptGeneration: attemptGeneration
                )
            }
            session.start()
        } catch {
            streamDidFail(
                error,
                generation: generation,
                attemptGeneration: attemptGeneration
            )
        }
    }

    private func streamDidResolveFormat(
        _ format: AVAudioFormat,
        generation: UUID,
        attemptGeneration: UUID
    ) {
        guard streamGeneration == generation,
              streamAttemptGeneration == attemptGeneration,
              var currentStream else { return }
        do {
            try output.prepareForStreaming(format: format)
            dspGraph.setEqualizerSampleRate(format.sampleRate)
            currentStream.decodedFormat = AudioFormatInfo(format: format)
            self.currentStream = currentStream
            updateOutputFormat()
            if state != .paused {
                state = .buffering
            }
        } catch {
            streamDidFail(
                error,
                generation: generation,
                attemptGeneration: attemptGeneration
            )
        }
    }

    private func streamDidDecode(
        _ buffer: AVAudioPCMBuffer,
        generation: UUID,
        attemptGeneration: UUID
    ) {
        guard streamGeneration == generation,
              streamAttemptGeneration == attemptGeneration,
              currentStream != nil else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        scheduledStreamDuration += duration
        if convertedStreamRecorder?.mode == .cleanConversion {
            convertedStreamRecorder?.append(buffer)
        }
        output.scheduleStreamBuffer(buffer) { [weak self] in
            self?.streamBufferDidPlay(
                duration: duration,
                generation: generation,
                attemptGeneration: attemptGeneration
            )
        }

        guard state == .buffering, scheduledStreamDuration >= streamStartupDuration else { return }
        do {
            try output.play()
            updateOutputFormat()
            streamRetryCount = 0
            lastStreamFailure = nil
            state = .playing
        } catch {
            streamDidFail(
                error,
                generation: generation,
                attemptGeneration: attemptGeneration
            )
        }
    }

    private func streamDidUpdateMetadata(
        _ metadata: ICYTrackMetadata,
        generation: UUID,
        attemptGeneration: UUID
    ) {
        guard streamGeneration == generation,
              streamAttemptGeneration == attemptGeneration,
              var currentStream else { return }
        currentStream.nowPlaying = metadata
        self.currentStream = currentStream
        originalStreamRecorder?.record(metadata: metadata)
        convertedStreamRecorder?.record(metadata: metadata)
    }

    private func streamBufferDidPlay(
        duration: TimeInterval,
        generation: UUID,
        attemptGeneration: UUID
    ) {
        guard streamGeneration == generation,
              streamAttemptGeneration == attemptGeneration else { return }
        scheduledStreamDuration = max(scheduledStreamDuration - duration, 0)
        liveSession?.acknowledgePlayed(duration: duration)
        if state == .playing, scheduledStreamDuration < 0.01 {
            output.pause()
            state = .buffering
        }
    }

    private func streamDidFail(
        _ error: Error,
        generation: UUID,
        attemptGeneration: UUID
    ) {
        guard streamGeneration == generation,
              streamAttemptGeneration == attemptGeneration else { return }
        streamAttemptGeneration = UUID()
        lastStreamFailure = error.localizedDescription
        setOriginalRecordingHandler(nil, on: liveSession)
        liveSession?.stop()
        liveSession = nil
        originalStreamRecorder?.endConnection(reason: error.localizedDescription)
        convertedStreamRecorder?.endConnection(reason: error.localizedDescription)
        output.stop()
        scheduledStreamDuration = 0
        dspGraph.resetMeter()

        guard state != .paused,
              reconnectPolicy.permitsRetry(after: error),
              let delay = reconnectPolicy.delay(forRetry: streamRetryCount + 1) else {
            state = state == .paused ? .paused : .failed(error.localizedDescription)
            if state != .paused {
                finishStreamRecording()
            }
            return
        }

        streamRetryCount += 1
        state = .reconnecting(
            attempt: streamRetryCount,
            maximum: reconnectPolicy.maximumRetries
        )
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await reconnectSleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled,
                  streamGeneration == generation,
                  let inspection = currentStream?.inspection else { return }
            reconnectTask = nil
            startStreamAttempt(inspection, generation: generation)
        }
    }

    private func updateOutputFormat() {
        outputFormat = output.outputFormat
    }

    private func currentProcessingSnapshot() -> ProcessedRecordingSnapshot {
        ProcessedRecordingSnapshot(
            preampGainDB: dspGraph.preampGainDB,
            isPreampEnabled: dspGraph.isPreampEnabled,
            isEqualizerEnabled: dspGraph.isEqualizerEnabled,
            equalizerSampleRate: dspGraph.equalizerConfiguration.sampleRate,
            equalizerBands: dspGraph.bands
        )
    }

    private func recordCurrentProcessingSnapshot() {
        guard convertedStreamRecorder?.mode == .processedOutput else { return }
        convertedStreamRecorder?.record(processingSnapshot: currentProcessingSnapshot())
    }

    private func finishStreamRecording() {
        guard originalStreamRecorder != nil || convertedStreamRecorder != nil else { return }
        let original = originalStreamRecorder
        let converted = convertedStreamRecorder
        if converted?.mode == .processedOutput {
            let droppedFrames = output.stopProcessedOutputCapture()
            converted?.recordDroppedFrames(droppedFrames)
        }
        originalStreamRecorder = nil
        convertedStreamRecorder = nil
        setOriginalRecordingHandler(nil, on: liveSession)
        let progress = original?.progress() ?? converted?.progress()
        guard let progress else { return }
        streamRecordingState = .finalizing(progress)

        Task { [weak self] in
            do {
                let result: StreamRecordingResult
                if let original {
                    result = try await original.finish()
                } else if let converted {
                    result = try await converted.finish()
                } else {
                    return
                }
                self?.streamRecordingState = .completed(result)
            } catch {
                self?.streamRecordingState = .failed(error.localizedDescription)
            }
        }
    }

    private func chooseRecordingFolder(
        filename: String,
        start: @escaping @MainActor (URL, RecordingFolderAccess) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.title = "Recording Folder"
        panel.message = "Save \(filename) and its JSON log in this folder."
        panel.prompt = "Record Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let folder = panel.url else { return }
            let access = RecordingFolderAccess(folder)
            Task { @MainActor in
                start(folder.appendingPathComponent(filename), access)
            }
        }
    }

    private func recordingFilenameBase(for stationName: String) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/:\\")
        let safeStation = stationName
            .components(separatedBy: invalidCharacters)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(safeStation.isEmpty ? "Internet Radio" : safeStation) \(formatter.string(from: Date()))"
    }
}
