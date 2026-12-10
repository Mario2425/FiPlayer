//
//  ContentView.swift
//  FiPlayer
//
//  Created by Cem Demir Umurbek on 14.06.2026.
//

import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject private var playback: PlaybackEngine
    @EnvironmentObject private var outputDevices: OutputDeviceManager
    @EnvironmentObject private var preferences: AudioPreferences
    @EnvironmentObject private var dspGraph: DSPGraph
    @State private var displayedPlaybackTime: TimeInterval = 0
    @State private var isScrubbing = false
    @State private var configuredSampleRate: Double?

    private let progressTimer = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()
    private let meterTimer = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                transportPanel
                    .frame(minWidth: 520, idealWidth: 660, maxWidth: .infinity)
                Divider()
                devicePanel
                    .frame(minWidth: 340, idealWidth: 400)
            }
        }
        .frame(minWidth: 920, minHeight: 620)
        .onAppear {
            outputDevices.selectPreferredDevice(withUID: preferences.preferredOutputDeviceUID)
            playback.selectOutputDevice(outputDevices.selectedDeviceID)
            setExclusiveMode(preferences.requestsExclusiveMode)
            configuredSampleRate = playback.currentTrack?.sourceFormat.sampleRate
        }
        .onChange(of: outputDevices.selectedDeviceID) { _, deviceID in
            playback.selectOutputDevice(deviceID)
            if preferences.requestsExclusiveMode {
                setExclusiveMode(true)
            }
        }
        .onChange(of: playback.currentTrack?.id) { _, _ in
            displayedPlaybackTime = 0
            guard preferences.requestsExclusiveMode else { return }
            let sampleRate = playback.currentTrack?.sourceFormat.sampleRate
            guard sampleRate != configuredSampleRate else { return }
            configuredSampleRate = sampleRate
            setExclusiveMode(true)
        }
        .onReceive(progressTimer) { _ in
            guard !isScrubbing else { return }
            displayedPlaybackTime = playback.currentTime
        }
        .onReceive(meterTimer) { date in
            playback.refreshDSPMeters(at: date)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            playback.shutdown()
            outputDevices.shutdown()
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("FiPlayer")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                Text("High fidelity playback console")
                    .foregroundStyle(.secondary)
            }

            Spacer()

            StatusBadge(title: playback.status)
            StatusBadge(title: dspStatus)
            StatusBadge(title: outputDevices.exclusiveModeEnabled ? "Exclusive Active" : "Shared Output")
        }
        .padding(24)
    }

    private var dspStatus: String {
        var active: [String] = []
        if dspGraph.isPreampEnabled {
            active.append("Preamp \(formattedGain(dspGraph.preampGainDB))")
        }
        if dspGraph.isEqualizerEnabled {
            active.append("EQ \(dspGraph.enabledBandCount)")
        }
        return active.isEmpty ? "DSP Bypassed" : active.joined(separator: " • ")
    }

    private var transportPanel: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                sectionTitle("Now Playing")
                Spacer()
                Button("Clear Queue") {
                    playback.clearQueue()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(playback.queue.isEmpty)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(playback.currentTrack?.title ?? "No file loaded")
                    .font(.title2.weight(.semibold))
                    .lineLimit(2)
                Text(playback.currentTrack?.formatSummary ?? "Open an audio file to inspect its playback format.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 12) {
                Button {
                    playback.openAudioFile()
                } label: {
                    Label("Open Files", systemImage: "folder")
                }

                Button {
                    playback.playPreviousTrack()
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .disabled(!playback.canGoToPreviousTrack)

                Button {
                    playback.togglePlayback()
                } label: {
                    Label(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
                }
                .keyboardShortcut(.space, modifiers: [])
                .buttonStyle(.borderedProminent)

                Button {
                    playback.playNextTrack()
                } label: {
                    Image(systemName: "forward.end.fill")
                }
                .disabled(!playback.canGoToNextTrack)

                Button {
                    playback.stop()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
            }
            .buttonStyle(.bordered)

            if let track = playback.currentTrack {
                VStack(spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { displayedPlaybackTime },
                            set: { displayedPlaybackTime = $0 }
                        ),
                        in: 0...max(track.duration, 0.01),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                playback.seek(to: displayedPlaybackTime)
                            }
                        }
                    )

                    HStack {
                        Text(displayedPlaybackTime.formattedDuration)
                        Spacer()
                        Text("−\(max(track.duration - displayedPlaybackTime, 0).formattedDuration)")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                Divider()
                MetricGrid(metrics: [
                    Metric(label: "Duration", value: track.duration.formattedDuration),
                    Metric(label: "Source", value: track.sourceFormat.summary),
                    Metric(label: "Processing", value: track.processingFormat.summary),
                    Metric(label: "Output", value: playback.outputFormat?.summary ?? "Unavailable")
                ])
            }

            Divider()

            HStack {
                sectionTitle("Track List")
                Spacer()
                Text("\(playback.queue.count) \(playback.queue.count == 1 ? "track" : "tracks")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if playback.queue.isEmpty {
                ContentUnavailableView {
                    Label("No Tracks", systemImage: "music.note.list")
                } description: {
                    Text("Open audio files or drag them here.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(Array(playback.queue.enumerated()), id: \.element.id) { index, item in
                    QueueTrackRow(
                        number: index + 1,
                        track: item,
                        isCurrent: index == playback.currentQueueIndex,
                        isPlaying: index == playback.currentQueueIndex && playback.isPlaying
                    )
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        playback.playQueueItem(id: item.id)
                    }
                    .listRowBackground(
                        index == playback.currentQueueIndex
                            ? Color.accentColor.opacity(0.14)
                            : Color.clear
                    )
                }
                .listStyle(.inset)
            }

            if let queueError = playback.lastQueueError {
                Text(queueError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(24)
        .dropDestination(for: URL.self) { urls, _ in
            playback.appendToQueue(urls: urls)
            return !urls.isEmpty
        }
    }

    private var devicePanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    sectionTitle("Output")
                    Spacer()
                    Button {
                        outputDevices.refreshDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh output devices")
                }

                Picker("Device", selection: Binding(
                    get: { outputDevices.selectedDeviceID },
                    set: { newValue in
                        outputDevices.selectDevice(newValue)
                        preferences.preferredOutputDeviceUID = outputDevices.selectedDevice?.uid
                    }
                )) {
                    ForEach(outputDevices.devices) { device in
                        Text(device.isDefault ? "\(device.name) (Default)" : device.name)
                            .tag(Optional(device.id))
                    }
                }

                if let device = outputDevices.selectedDevice {
                    VStack(alignment: .leading, spacing: 10) {
                        DeviceRow(label: "Device", value: device.name)
                        DeviceRow(label: "Hardware", value: device.detail)
                        DeviceRow(label: "Nominal Rate", value: "\(Int(device.nominalSampleRate.rounded())) Hz")
                        DeviceRow(label: "Mode", value: outputDevices.exclusiveModeStatus)
                    }
                }

                Toggle("Exclusive Mode", isOn: Binding(
                    get: { preferences.requestsExclusiveMode },
                    set: { setExclusiveMode($0) }
                ))
                .toggleStyle(.switch)

                if let message = outputDevices.lastError {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Exclusive Mode attempts device locking and matches the selected device to the loaded track. The status above reports what Core Audio actually allowed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                HStack {
                    sectionTitle("Preamp")
                    Spacer()
                    Toggle("", isOn: $dspGraph.isPreampEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                HStack(spacing: 10) {
                    Slider(
                        value: $dspGraph.preampGainDB,
                        in: PreampConfiguration.gainRange,
                        step: 0.1
                    )
                    .disabled(!dspGraph.isPreampEnabled)

                    HStack(spacing: 3) {
                        TextField(
                            "Gain",
                            value: $dspGraph.preampGainDB,
                            format: .number.precision(.fractionLength(1))
                        )
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 52)
                        Text("dB")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout.monospacedDigit())
                    .frame(width: 78, alignment: .trailing)
                    .disabled(!dspGraph.isPreampEnabled)

                    Button {
                        dspGraph.preampGainDB = 0
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .help("Reset preamp to 0 dB")
                    .disabled(dspGraph.preampGainDB == 0)
                }

                DSPMeterPanel(monitor: dspGraph.meterMonitor)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    private func setExclusiveMode(_ enabled: Bool) {
        preferences.requestsExclusiveMode = enabled
        outputDevices.setExclusiveMode(enabled)
        configuredSampleRate = playback.currentTrack?.sourceFormat.sampleRate
        if outputDevices.exclusiveModeEnabled,
           preferences.automaticallyMatchesSampleRate,
           let sampleRate = playback.currentTrack?.sourceFormat.sampleRate {
            _ = outputDevices.matchSelectedDeviceSampleRate(to: sampleRate)
        }
        playback.selectOutputDevice(outputDevices.selectedDeviceID, forceReconfiguration: true)
    }

    private func formattedGain(_ value: Double) -> String {
        String(format: "%+.1f dB", value)
    }

}

private struct QueueTrackRow: View {
    let number: Int
    let track: QueuedTrack
    let isCurrent: Bool
    let isPlaying: Bool

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if isCurrent {
                    Image(systemName: isPlaying ? "speaker.wave.2.fill" : "play.fill")
                        .foregroundStyle(.tint)
                } else {
                    Text("\(number)")
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.caption.monospacedDigit())
            .frame(width: 24, alignment: .trailing)

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .lineLimit(1)
                    .fontWeight(isCurrent ? .semibold : .regular)
                Text(track.formatSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Text(track.duration.formattedDuration)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

private struct StatusBadge: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary, in: Capsule())
    }
}

private struct DeviceRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .lineLimit(1)
        }
        .font(.callout)
    }
}

private struct Metric: Identifiable {
    let id = UUID()
    let label: String
    let value: String
}

private struct MetricGrid: View {
    let metrics: [Metric]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
            ForEach(metrics) { metric in
                GridRow {
                    Text(metric.label)
                        .foregroundStyle(.secondary)
                    Text(metric.value)
                        .monospacedDigit()
                }
            }
        }
        .font(.callout)
    }
}

private extension TimeInterval {
    var formattedDuration: String {
        let totalSeconds = max(Int(self.rounded()), 0)
        let hours = totalSeconds / 3_600
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return "\(hours):\(String(format: "%02d", minutes % 60)):\(String(format: "%02d", seconds))"
        }
        return "\(minutes):\(String(format: "%02d", seconds))"
    }
}
