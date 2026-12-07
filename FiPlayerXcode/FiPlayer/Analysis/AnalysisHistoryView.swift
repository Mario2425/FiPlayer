//
//  AnalysisHistoryView.swift
//  FiPlayer
//

import SwiftUI

struct AnalysisHistoryView: View {
    @EnvironmentObject private var analysis: AnalysisController
    @Binding var selectedEntryID: AnalysisHistoryEntry.ID?
    let openEntry: (AnalysisHistoryEntry) -> Void

    private var selectedEntry: AnalysisHistoryEntry? {
        guard let selectedEntryID else { return analysis.historyEntries.first }
        return analysis.historyEntries.first { $0.id == selectedEntryID }
    }

    var body: some View {
        if analysis.historyEntries.isEmpty {
            ContentUnavailableView {
                Label("No Analysis History", systemImage: "clock.arrow.circlepath")
            } description: {
                if let error = analysis.lastError {
                    Text(error)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HSplitView {
                historyTable
                    .frame(minWidth: 720, idealWidth: 820)
                historyDetail
                    .frame(minWidth: 380, idealWidth: 500)
            }
            .onAppear {
                if selectedEntryID == nil {
                    selectedEntryID = analysis.historyEntries.first?.id
                }
            }
        }
    }

    private var historyTable: some View {
        Table(analysis.historyEntries, selection: $selectedEntryID) {
            TableColumn("Session") { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .lineLimit(1)
                    Text(entry.completedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 220, ideal: 320)

            TableColumn("Tracks") { entry in
                Text(entry.summary.successfulTrackCount.formatted())
                    .monospacedDigit()
            }
            .width(60)

            TableColumn("Album DR") { entry in
                Text(AnalysisValueFormatter.dynamicRangeScore(entry.summary.albumDRScore))
                    .monospacedDigit()
            }
            .width(76)

            TableColumn("Duration") { entry in
                Text(AnalysisValueFormatter.duration(entry.summary.totalDuration))
                    .monospacedDigit()
            }
            .width(76)

            TableColumn("Codec") { entry in
                Text(entry.summary.codecSummary)
                    .lineLimit(1)
            }
            .width(min: 90, ideal: 140)
        }
    }

    @ViewBuilder
    private var historyDetail: some View {
        if let entry = selectedEntry {
            let summary = entry.summary
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.title)
                            .font(.title2.weight(.semibold))
                        Text(entry.completedAt.formatted(date: .long, time: .shortened))
                            .foregroundStyle(.secondary)
                    }

                    Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
                        historyMetric("Tracks", summary.successfulTrackCount.formatted())
                        historyMetric(
                            "Album DR",
                            AnalysisValueFormatter.dynamicRangeScore(summary.albumDRScore)
                        )
                        historyMetric("Duration", AnalysisValueFormatter.duration(summary.totalDuration))
                        historyMetric("Sample Rate", summary.sampleRateSummary)
                        historyMetric("Codec", summary.codecSummary)
                        historyMetric("Encoder", summary.encoderSummary)
                        if summary.failedTrackCount > 0 {
                            historyMetric("Failed", summary.failedTrackCount.formatted())
                        }
                    }

                    Button {
                        openEntry(entry)
                    } label: {
                        Label("Open Session", systemImage: "arrow.right.circle")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView("Select a Session", systemImage: "clock")
        }
    }

    private func historyMetric(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            Text(value)
                .monospacedDigit()
                .textSelection(.enabled)
        }
        .font(.callout)
    }
}
