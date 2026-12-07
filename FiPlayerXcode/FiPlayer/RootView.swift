//
//  RootView.swift
//  FiPlayer
//

import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            ContentView()
                .tabItem {
                    Label("Player", systemImage: "play.circle")
                }

            AnalysisView()
                .tabItem {
                    Label("Analyze", systemImage: "waveform.path.ecg")
                }
        }
    }
}
