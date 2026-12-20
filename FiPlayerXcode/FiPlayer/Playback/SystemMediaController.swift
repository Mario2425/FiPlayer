//
//  SystemMediaController.swift
//  FiPlayer
//

import Combine
import MediaPlayer

@MainActor
final class SystemMediaController {
    private weak var playback: PlaybackEngine?
    private let commandCenter = MPRemoteCommandCenter.shared()
    private let infoCenter = MPNowPlayingInfoCenter.default()
    private var observation: AnyCancellable?
    private var commandTargets: [(command: MPRemoteCommand, target: Any)] = []

    init(playback: PlaybackEngine) {
        self.playback = playback
        configureCommands()

        observation = Publishers.CombineLatest(
            Publishers.CombineLatest4(
                playback.$currentTrack,
                playback.$state,
                playback.$queue,
                playback.$currentQueueIndex
            ),
            playback.$currentStream
        )
        .sink { [weak self] local, stream in
            let (track, state, queue, currentQueueIndex) = local
            self?.refresh(
                track: track,
                stream: stream,
                state: state,
                queue: queue,
                currentQueueIndex: currentQueueIndex
            )
        }
    }

    func shutdown() {
        observation?.cancel()
        observation = nil
        for registration in commandTargets {
            registration.command.removeTarget(registration.target)
        }
        commandTargets.removeAll()
        infoCenter.nowPlayingInfo = nil
        infoCenter.playbackState = .stopped
    }

    private func configureCommands() {
        register(commandCenter.playCommand) { playback in
            playback.play()
        }
        register(commandCenter.pauseCommand) { playback in
            playback.pause()
        }
        register(commandCenter.togglePlayPauseCommand) { playback in
            playback.togglePlayback()
        }
        register(commandCenter.previousTrackCommand) { playback in
            playback.playPreviousTrack()
        }
        register(commandCenter.nextTrackCommand) { playback in
            playback.playNextTrack()
        }
        register(commandCenter.stopCommand) { playback in
            playback.stop()
        }

        let positionTarget = commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard
                self != nil,
                let positionEvent = event as? MPChangePlaybackPositionCommandEvent
            else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in
                self?.playback?.seek(to: positionEvent.positionTime)
            }
            return .success
        }
        commandTargets.append((commandCenter.changePlaybackPositionCommand, positionTarget))

        commandCenter.skipForwardCommand.isEnabled = false
        commandCenter.skipBackwardCommand.isEnabled = false
        commandCenter.seekForwardCommand.isEnabled = false
        commandCenter.seekBackwardCommand.isEnabled = false
        commandCenter.changePlaybackRateCommand.isEnabled = false
        commandCenter.changeRepeatModeCommand.isEnabled = false
        commandCenter.changeShuffleModeCommand.isEnabled = false
        commandCenter.ratingCommand.isEnabled = false
        commandCenter.likeCommand.isEnabled = false
        commandCenter.dislikeCommand.isEnabled = false
        commandCenter.bookmarkCommand.isEnabled = false
    }

    private func register(
        _ command: MPRemoteCommand,
        action: @escaping @MainActor (PlaybackEngine) -> Void
    ) {
        let target = command.addTarget { [weak self] _ in
            guard self != nil else { return .commandFailed }
            Task { @MainActor [weak self] in
                guard let playback = self?.playback else { return }
                action(playback)
            }
            return .success
        }
        commandTargets.append((command, target))
    }

    private func refresh(
        track: TrackInfo?,
        stream: LiveStreamInfo?,
        state: PlaybackState,
        queue: [QueuedTrack],
        currentQueueIndex: Int?
    ) {
        let hasMedia = track != nil || stream != nil
        commandCenter.playCommand.isEnabled = hasMedia && !playbackIsActive(state)
        commandCenter.pauseCommand.isEnabled = playbackIsActive(state)
        commandCenter.togglePlayPauseCommand.isEnabled = hasMedia
        commandCenter.stopCommand.isEnabled = hasMedia
        commandCenter.previousTrackCommand.isEnabled = track != nil
        commandCenter.nextTrackCommand.isEnabled = playback?.canGoToNextTrack ?? false
        commandCenter.changePlaybackPositionCommand.isEnabled = track != nil

        guard hasMedia else {
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
            return
        }

        let isPlaying = playbackIsActive(state)
        var information: [String: Any] = [
            MPMediaItemPropertyTitle: track?.title ?? stream?.nowPlayingTitle ?? "Internet Radio",
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count
        ]
        if let track {
            information[MPMediaItemPropertyPlaybackDuration] = track.duration
            information[MPNowPlayingInfoPropertyElapsedPlaybackTime] = playback?.currentTime ?? 0
            information[MPNowPlayingInfoPropertyAssetURL] = track.url
        } else if let stream {
            information[MPNowPlayingInfoPropertyIsLiveStream] = true
            information[MPNowPlayingInfoPropertyAssetURL] = stream.inspection.resolvedURL
            information[MPMediaItemPropertyAlbumTitle] = stream.stationName
            if let artist = stream.nowPlayingArtist {
                information[MPMediaItemPropertyArtist] = artist
            }
        }
        if let currentQueueIndex {
            information[MPNowPlayingInfoPropertyPlaybackQueueIndex] = currentQueueIndex
        }

        infoCenter.nowPlayingInfo = information
        switch state {
        case .playing:
            infoCenter.playbackState = .playing
        case .paused:
            infoCenter.playbackState = .paused
        case .connecting, .buffering, .reconnecting:
            infoCenter.playbackState = .playing
        case .idle, .ready, .stopped, .finished, .failed:
            infoCenter.playbackState = .stopped
        }
    }

    private func playbackIsActive(_ state: PlaybackState) -> Bool {
        switch state {
        case .playing, .connecting, .buffering, .reconnecting:
            true
        case .idle, .ready, .paused, .stopped, .finished, .failed:
            false
        }
    }
}
