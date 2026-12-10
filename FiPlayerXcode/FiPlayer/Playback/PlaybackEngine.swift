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
    @Published private(set) var state: PlaybackState = .idle
    @Published private(set) var outputFormat: AudioFormatInfo?
    @Published private(set) var selectedOutputDeviceID: AudioObjectID?
    @Published private(set) var queue: [QueuedTrack] = []
    @Published private(set) var currentQueueIndex: Int?
    @Published private(set) var lastQueueError: String?

    private let sourceLoader: PCMSourceLoading
    private let output: any PCMOutputRouting
    private let dspGraph: DSPGraph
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

    init(
        sourceLoader: PCMSourceLoading = SystemPCMSourceLoader(),
        output: (any PCMOutputRouting)? = nil,
        dspGraph: DSPGraph? = nil,
        enableSystemMediaControls: Bool = true
    ) {
        let resolvedDSPGraph = dspGraph ?? DSPGraph()
        self.sourceLoader = sourceLoader
        self.output = output ?? PCMOutputEngine()
        self.dspGraph = resolvedDSPGraph
        self.output.configurePreamp(resolvedDSPGraph.configuration)
        self.output.configureEqualizer(resolvedDSPGraph.equalizerConfiguration)
        resolvedDSPGraph.$preampGainDB
            .combineLatest(resolvedDSPGraph.$isPreampEnabled)
            .sink { [weak self] gainDB, isEnabled in
                self?.output.configurePreamp(
                    PreampConfiguration(gainDB: gainDB, isEnabled: isEnabled)
                )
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
        }
        .store(in: &dspCancellables)
        updateOutputFormat()
        if enableSystemMediaControls {
            systemMediaController = SystemMediaController(playback: self)
        }
    }

    var isPlaying: Bool {
        state == .playing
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
        guard currentSource != nil else {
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
        guard state == .playing else { return }
        pausedFrame = currentFrame
        output.pause()
        state = .paused
    }

    func stop() {
        invalidateSchedule()
        output.stop()
        pausedFrame = 0
        scheduledStartFrame = 0
        dspGraph.resetMeter()
        state = currentTrack == nil ? .idle : .stopped
    }

    func refreshDSPMeters(at date: Date = Date()) {
        dspGraph.updateMeter(output.readAndResetDSPMeter(), at: date)
    }

    func shutdown() {
        invalidateSchedule()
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
        invalidateSchedule()
        output.stop()
        currentSource = nil
        currentTrack = nil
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

    private func updateOutputFormat() {
        outputFormat = output.outputFormat
    }
}
