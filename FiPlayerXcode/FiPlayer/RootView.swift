//
//  RootView.swift
//  FiPlayer
//

import SwiftUI

struct RootView: View {
    @EnvironmentObject private var streamController: StreamController

    var body: some View {
        TabView {
            ContentView()
                .tabItem {
                    Label("Player", systemImage: "play.circle")
                }

            EqualizerView()
                .tabItem {
                    Label("EQ", systemImage: "slider.horizontal.3")
                }

            AnalysisView()
                .tabItem {
                    Label("Analyze", systemImage: "waveform.path.ecg")
                }
        }
        .sheet(isPresented: $streamController.isPresented) {
            StreamURLSheet()
                .environmentObject(streamController)
        }
    }
}
