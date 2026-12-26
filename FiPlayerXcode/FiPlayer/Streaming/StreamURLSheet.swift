//
//  StreamURLSheet.swift
//  FiPlayer
//

import SwiftUI

struct StreamURLSheet: View {
    @EnvironmentObject private var controller: StreamController
    @EnvironmentObject private var playback: PlaybackEngine
    @FocusState private var isURLFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(.tint)
                Text("Open Stream URL")
                    .font(.title2.weight(.semibold))
            }

            TextField("https://station.example/live", text: $controller.urlText)
                .textFieldStyle(.roundedBorder)
                .focused($isURLFocused)
                .onSubmit { controller.inspect() }

            Group {
                if controller.isInspecting {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Inspecting stream…")
                    }
                    .foregroundStyle(.secondary)
                } else if let inspection = controller.inspection {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("Station", value: inspection.stationName ?? "Not reported")
                        LabeledContent("Delivery", value: inspection.delivery.rawValue)
                        LabeledContent("Format", value: inspection.formatSummary)
                        if let genre = inspection.genre {
                            LabeledContent("Genre", value: genre)
                        }
                        LabeledContent("Resolved URL", value: inspection.resolvedURL.absoluteString)
                        if !inspection.isPlayableStream {
                            Label(
                                unsupportedMessage(for: inspection),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.callout)
                } else if let errorMessage = controller.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)

            HStack {
                Spacer()
                Button("Cancel") { controller.dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let inspection = controller.inspection {
                    Button("Play Stream") {
                        playback.playStream(inspection)
                        controller.dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!inspection.isPlayableStream)
                } else {
                    Button("Inspect") { controller.inspect() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(controller.isInspecting || controller.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear { isURLFocused = true }
    }

    private func unsupportedMessage(for inspection: StreamInspection) -> String {
        if inspection.contentType?.lowercased().contains("ogg") == true {
            return "FiPlayer supports Ogg FLAC and mono or stereo Ogg Opus. Other Ogg formats are not supported yet."
        }
        return "This stream's audio format is not supported yet."
    }
}
