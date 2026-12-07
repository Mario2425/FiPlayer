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

        observation = Publishers.CombineLatest4(
            playback.$currentTrack,
            playback.$state,
            playback.$queue,
            playback.$currentQueueIndex
        )
        .sink { [weak self] track, state, queue, currentQueueIndex in
            self?.refresh(
                track: track,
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
        state: PlaybackState,
        queue: [QueuedTrack],
        currentQueueIndex: Int?
    ) {
        let hasTrack = track != nil
        commandCenter.playCommand.isEnabled = hasTrack && state != .playing
        commandCenter.pauseCommand.isEnabled = state == .playing
        commandCenter.togglePlayPauseCommand.isEnabled = hasTrack
        commandCenter.stopCommand.isEnabled = hasTrack
        commandCenter.previousTrackCommand.isEnabled = hasTrack
        commandCenter.nextTrackCommand.isEnabled = playback?.canGoToNextTrack ?? false
        commandCenter.changePlaybackPositionCommand.isEnabled = hasTrack

        guard let track else {
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
            return
        }

        let isPlaying = state == .playing
        var information: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: playback?.currentTime ?? 0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyAssetURL: track.url,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count
        ]
        if let currentQueueIndex {
            information[MPNowPlayingInfoPropertyPlaybackQueueIndex] = currentQueueIndex
        }

        infoCenter.nowPlayingInfo = information
        switch state {
        case .playing:
            infoCenter.playbackState = .playing
        case .paused:
            infoCenter.playbackState = .paused
        case .idle, .ready, .stopped, .finished, .failed:
            infoCenter.playbackState = .stopped
        }
    }
}
