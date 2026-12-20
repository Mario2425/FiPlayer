//
//  AudioPreferencesView.swift
//  FiPlayer
//

import SwiftUI

struct AudioPreferencesView: View {
    @EnvironmentObject private var preferences: AudioPreferences
    @EnvironmentObject private var outputDevices: OutputDeviceManager
    @EnvironmentObject private var playback: PlaybackEngine

    var body: some View {
        TabView {
            Form {
                Picker("Preferred output", selection: preferredDeviceBinding) {
                    ForEach(outputDevices.devices) { device in
                        Text(device.isDefault ? "\(device.name) (System Default)" : device.name)
                            .tag(Optional(device.uid))
                    }
                }

                Toggle("Request Exclusive Mode", isOn: $preferences.requestsExclusiveMode)
                    .onChange(of: preferences.requestsExclusiveMode) { _, enabled in
                        applyExclusiveMode(enabled)
                    }

                Toggle("Automatically match the source sample rate", isOn: $preferences.automaticallyMatchesSampleRate)
                    .onChange(of: preferences.automaticallyMatchesSampleRate) { _, _ in
                        applyExclusiveMode(preferences.requestsExclusiveMode)
                    }

                LabeledContent("Exclusive status", value: outputDevices.exclusiveModeStatus)

                Section("DSD") {
                    Text("DSD-to-PCM, DoP, and native DSD controls will appear here when their playback paths are implemented and verifiable.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .padding()
            .tabItem {
                Label("Audio", systemImage: "hifispeaker.2")
            }
        }
        .frame(width: 520, height: 360)
    }

    private var preferredDeviceBinding: Binding<String?> {
        Binding(
            get: { preferences.preferredOutputDeviceUID },
            set: { uid in
                preferences.preferredOutputDeviceUID = uid
                outputDevices.selectPreferredDevice(withUID: uid)
                playback.selectOutputDevice(outputDevices.selectedDeviceID)
            }
        )
    }

    private func applyExclusiveMode(_ enabled: Bool) {
        outputDevices.setExclusiveMode(enabled)
        if enabled,
           outputDevices.exclusiveModeEnabled,
           preferences.automaticallyMatchesSampleRate,
           let sampleRate = playback.currentTrack?.sourceFormat.sampleRate
                ?? playback.currentStream?.decodedFormat?.sampleRate {
            _ = outputDevices.matchSelectedDeviceSampleRate(to: sampleRate)
        }

        playback.selectOutputDevice(outputDevices.selectedDeviceID, forceReconfiguration: true)
    }
}
