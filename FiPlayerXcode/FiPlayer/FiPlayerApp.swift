//
//  FiPlayerApp.swift
//  FiPlayer
//
//  Created by Cem Demir Umurbek on 14.06.2026.
//

import SwiftUI

@main
struct FiPlayerApp: App {
    @StateObject private var playbackEngine: PlaybackEngine
    @StateObject private var outputDeviceManager: OutputDeviceManager
    @StateObject private var dspGraph: DSPGraph
    @StateObject private var audioPreferences: AudioPreferences
    @StateObject private var analysisController = AnalysisController()
    @StateObject private var streamController = StreamController()

    init() {
        let preferences = AudioPreferences()
        let dspGraph = DSPGraph()
        _audioPreferences = StateObject(wrappedValue: preferences)
        _dspGraph = StateObject(wrappedValue: dspGraph)
        _playbackEngine = StateObject(wrappedValue: PlaybackEngine(dspGraph: dspGraph))
        _outputDeviceManager = StateObject(
            wrappedValue: OutputDeviceManager(preferredDeviceUID: preferences.preferredOutputDeviceUID)
        )
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(playbackEngine)
                .environmentObject(outputDeviceManager)
                .environmentObject(dspGraph)
                .environmentObject(audioPreferences)
                .environmentObject(analysisController)
                .environmentObject(streamController)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Open Stream URL…") {
                    streamController.present()
                }
                .keyboardShortcut("l", modifiers: .command)
            }
        }

        Settings {
            AudioPreferencesView()
                .environmentObject(playbackEngine)
                .environmentObject(outputDeviceManager)
                .environmentObject(audioPreferences)
        }
    }
}
