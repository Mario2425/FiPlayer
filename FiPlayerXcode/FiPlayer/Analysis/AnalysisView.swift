//
//  AnalysisView.swift
//  FiPlayer
//

import AppKit
import SwiftUI

struct AnalysisView: View {
    @EnvironmentObject private var analysis: AnalysisController
    @AppStorage("analysis.showTechnicalDetails") private var showTechnicalDetails = false
    @State private var selectedResultID: AudioAnalysisResult.ID?
    @State private var selectedHistoryEntryID: AnalysisHistoryEntry.ID?
    @State private var sortOrder = [KeyPathComparator(\AudioAnalysisResult.title)]
    @State private var workspace = AnalysisWorkspace.current
    @State private var confirmsClearingHistory = false

    private var selectedResult: AudioAnalysisResult? {
        guard let selectedResultID else { return analysis.results.first }
        return analysis.results.first { $0.id == selectedResultID }
    }

    private var sortedResults: [AudioAnalysisResult] {
        analysis.results.sorted(using: sortOrder)
    }

    private var selectedHistoryEntry: AnalysisHistoryEntry? {
        guard let selectedHistoryEntryID else { return analysis.historyEntries.first }
        return analysis.historyEntries.first { $0.id == selectedHistoryEntryID }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()

            switch workspace {
            case .current:
                currentWorkspace
            case .history:
                AnalysisHistoryView(
                    selectedEntryID: $selectedHistoryEntryID,
                    openEntry: openHistoryEntry
                )
            }
        }
        .frame(minWidth: 1_200, minHeight: 680)
        .dropDestination(for: URL.self) { urls, _ in
            analysis.analyze(urls: urls)
            workspace = .current
            return !urls.isEmpty
        }
        .confirmationDialog(
            "Clear all analysis history?",
            isPresented: $confirmsClearingHistory
        ) {
            Button("Clear History", role: .destructive) {
                selectedHistoryEntryID = nil
                analysis.clearHistory()
            }
        }
    }

    @ViewBuilder
    private var currentWorkspace: some View {
        if !analysis.results.isEmpty {
            batchSummary
            Divider()
        }

        if analysis.results.isEmpty && !analysis.isAnalyzing {
            ContentUnavailableView {
                Label("No Analysis Results", systemImage: "waveform.path.ecg")
            } description: {
                if analysis.failures.isEmpty {
                    Text("Analyze audio files to measure their playback levels.")
                } else {
                    Text("\(analysis.failures.count) selected files could not be analyzed.")
                }
            } actions: {
                Button("Analyze Files", action: chooseFiles)
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HSplitView {
                resultList
                    .frame(minWidth: 720, idealWidth: 820)
                resultDetail
                    .frame(minWidth: 380, idealWidth: 500)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Audio Analysis")
                    .font(.title2.weight(.semibold))
                Text("DR and RMS measurements")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("Workspace", selection: $workspace) {
                Text("Current").tag(AnalysisWorkspace.current)
                Text("History").tag(AnalysisWorkspace.history)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)

            if analysis.isAnalyzing {
                VStack(alignment: .trailing, spacing: 4) {
                    ProgressView(value: analysis.progress)
                        .frame(width: 180)
                    Text(analysis.currentFileName ?? "Preparing")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Button {
                    analysis.cancel()
                } label: {
                    Image(systemName: "xmark")
                }
                .help("Cancel analysis")
            }

            switch workspace {
            case .current:
                Button(action: chooseFiles) {
                    Label("Analyze Files", systemImage: "plus")
                }

                Menu {
                    Button("Standard Report") {
                        analysis.exportTextReport(detailLevel: .standard)
                    }
                    Button("Technical Report") {
                        analysis.exportTextReport(detailLevel: .technical)
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(analysis.results.isEmpty)

                Button {
                    selectedResultID = nil
                    analysis.clearResults()
                } label: {
                    Image(systemName: "trash")
                }
                .help("Clear analysis results")
                .disabled(
                    (analysis.results.isEmpty && analysis.failures.isEmpty)
                        || analysis.isAnalyzing
                )
            case .history:
                Button {
                    guard let entry = selectedHistoryEntry else { return }
                    openHistoryEntry(entry)
                } label: {
                    Image(systemName: "arrow.right.circle")
                }
                .help("Open selected analysis")
                .disabled(selectedHistoryEntry == nil)

                Button {
                    guard let id = selectedHistoryEntry?.id else { return }
                    analysis.deleteHistoryEntry(id: id)
                    selectedHistoryEntryID = analysis.historyEntries.first?.id
                } label: {
                    Image(systemName: "trash")
                }
                .help("Delete selected analysis")
                .disabled(selectedHistoryEntry == nil)

                Menu {
                    Button("Clear History", role: .destructive) {
                        confirmsClearingHistory = true
                    }
                    .disabled(analysis.historyEntries.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .help("History options")
            }
        }
        .padding(20)
    }

    private var batchSummary: some View {
        let summary = analysis.batchSummary
        return HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.title)
                    .font(.headline)
                    .lineLimit(1)
                Text("\(summary.successfulTrackCount) tracks")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            BatchMetric(
                label: "Album DR",
                value: AnalysisValueFormatter.dynamicRangeScore(summary.albumDRScore)
            )
            Divider().frame(height: 32)
            BatchMetric(
                label: "Track Range",
                value: trackDRRange(summary)
            )
            Divider().frame(height: 32)
            BatchMetric(
                label: "Duration",
                value: AnalysisValueFormatter.duration(summary.totalDuration)
            )

            if summary.failedTrackCount > 0 {
                Divider().frame(height: 32)
                Label("\(summary.failedTrackCount) failed", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var resultList: some View {
        VStack(spacing: 0) {
            Table(sortedResults, selection: $selectedResultID, sortOrder: $sortOrder) {
                TableColumn("Track", value: \.title) { result in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.title)
                            .lineLimit(1)
                        Text(result.metadata.album ?? result.filename)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .width(min: 190, ideal: 260)

                TableColumn("Artist", value: \.artistSortValue) { result in
                    Text(result.artistSortValue.isEmpty ? "--" : result.artistSortValue)
                        .lineLimit(1)
                }
                .width(min: 100, ideal: 140)

                TableColumn("DR", value: \.dynamicRangeSortValue) { result in
                    Text(AnalysisValueFormatter.dynamicRangeScore(result.dynamicRange.score))
                        .monospacedDigit()
                }
                .width(54)

                TableColumn("RMS", value: \.rmsSortValue) { result in
                    Text(AnalysisValueFormatter.decibels(result.combined.rmsDBFS))
                        .monospacedDigit()
                }
                .width(min: 88, ideal: 96)

                TableColumn("Encoder", value: \.encoderSortValue) { result in
                    Text(result.metadata.encoder ?? "--")
                        .lineLimit(1)
                }
                .width(min: 90, ideal: 130)

                TableColumn("Duration", value: \.duration) { result in
                    Text(AnalysisValueFormatter.duration(result.duration))
                        .monospacedDigit()
                }
                .width(66)
            }

            if !analysis.failures.isEmpty {
                Divider()
                DisclosureGroup("\(analysis.failures.count) files could not be analyzed") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(analysis.failures) { failure in
                            Text("\(failure.url.lastPathComponent): \(failure.message)")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.caption)
                .foregroundStyle(.red)
                .padding(12)
            } else if let error = analysis.lastError {
                Divider()
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
    }

    @ViewBuilder
    private var resultDetail: some View {
        if let result = selectedResult {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(result.title)
                            .font(.title2.weight(.semibold))
                        Text(detailSubtitle(result))
                            .foregroundStyle(.secondary)
                    }

                    summary(result)

                    if result.combined.clippedSampleCount > 0 {
                        Label(
                            "\(result.combined.clippedSampleCount.formatted()) clipped samples detected",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.red)
                    }

                    DisclosureGroup("Technical Details", isExpanded: $showTechnicalDetails) {
                        technicalDetails(result)
                            .padding(.top, 14)
                    }

                }
                .padding(24)
            }
        } else {
            ContentUnavailableView("Select a Result", systemImage: "waveform.path.ecg")
        }
    }

    private func summary(_ result: AudioAnalysisResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Summary")
                .font(.headline)
            HStack(spacing: 12) {
                SummaryMetric(
                    label: "Dynamic Range",
                    value: AnalysisValueFormatter.dynamicRangeScore(result.dynamicRange.score)
                )
                SummaryMetric(
                    label: "RMS",
                    value: AnalysisValueFormatter.decibels(result.combined.rmsDBFS)
                )
            }
        }
    }

    private func technicalDetails(_ result: AudioAnalysisResult) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            TechnicalSection(title: "Source", metrics: [
                ("Codec", result.codecName),
                ("Coding", result.codingKind.rawValue),
                ("Bit Depth", result.sourceBitDepth.map { "\($0)-bit" } ?? "Unknown"),
                ("Sample Rate", "\(Int(result.sampleRate.rounded())) Hz"),
                ("Channels", result.channelCount.formatted()),
                ("Frames", result.frameCount.formatted())
            ])

            TechnicalSection(title: "Metadata", metrics: [
                ("Title", result.metadata.title ?? "Not tagged"),
                ("Artist", result.metadata.artist ?? "Not tagged"),
                ("Album", result.metadata.album ?? "Not tagged"),
                ("Album Artist", result.metadata.albumArtist ?? "Not tagged"),
                ("Track", result.metadata.trackNumber ?? "Not tagged"),
                ("Disc", result.metadata.discNumber ?? "Not tagged"),
                ("Genre", result.metadata.genre ?? "Not tagged"),
                ("Year", result.metadata.year ?? "Not tagged"),
                ("Encoder", result.metadata.encoder ?? "Not tagged")
            ])

            TechnicalSection(title: "Loudness", metrics: [
                ("Integrated", AnalysisValueFormatter.integratedLoudness(result.loudness.integratedLUFS)),
                ("Loudness Range", AnalysisValueFormatter.loudnessRange(result.loudness.loudnessRangeLU)),
                ("True Peak", AnalysisValueFormatter.truePeak(result.loudness.truePeakDBTP)),
                ("Relative Gate", AnalysisValueFormatter.integratedLoudness(result.loudness.relativeGateLUFS))
            ])

            TechnicalSection(title: "Signal", metrics: [
                ("Sample Peak", AnalysisValueFormatter.decibels(result.combined.samplePeakDBFS)),
                ("Crest Factor", AnalysisValueFormatter.crestFactor(result.combined.crestFactorDB)),
                ("DC Offset", AnalysisValueFormatter.signedAmplitude(result.combined.dcOffset)),
                ("Clipped Samples", result.combined.clippedSampleCount.formatted()),
                ("DR Average", AnalysisValueFormatter.dynamicRange(result.dynamicRange.averageDB)),
                ("DR Blocks", result.dynamicRange.channels.first?.blockCount.formatted() ?? "0")
            ])

            VStack(alignment: .leading, spacing: 10) {
                Text("Channels")
                    .font(.subheadline.weight(.semibold))
                ForEach(result.channels) { channel in
                    ChannelAnalysisRow(
                        channel: channel,
                        truePeakDBTP: channel.channelIndex <= result.loudness.channelTruePeakDBTP.count
                            ? result.loudness.channelTruePeakDBTP[channel.channelIndex - 1]
                            : nil
                    )
                }
            }
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = SupportedAudioFileType.contentTypes
        panel.message = "Choose audio files to analyze"
        panel.begin { response in
            guard response == .OK else { return }
            Task { @MainActor in
                analysis.analyze(urls: panel.urls)
                workspace = .current
            }
        }
    }

    private func openHistoryEntry(_ entry: AnalysisHistoryEntry) {
        analysis.openHistoryEntry(entry)
        selectedHistoryEntryID = entry.id
        selectedResultID = nil
        workspace = .current
    }

    private func trackDRRange(_ summary: AudioAnalysisBatchSummary) -> String {
        guard let minimum = summary.minimumTrackDR, let maximum = summary.maximumTrackDR else {
            return "--"
        }
        return "DR\(minimum)-DR\(maximum)"
    }

    private func detailSubtitle(_ result: AudioAnalysisResult) -> String {
        let identity = [result.metadata.artist, result.metadata.album]
            .compactMap { $0 }
            .joined(separator: " · ")
        if identity.isEmpty {
            return "\(result.codecName) · \(AnalysisValueFormatter.duration(result.duration))"
        }
        return "\(identity) · \(result.codecName) · \(AnalysisValueFormatter.duration(result.duration))"
    }
}

private enum AnalysisWorkspace: Hashable {
    case current
    case history
}

private struct BatchMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold))
                .monospacedDigit()
        }
        .frame(minWidth: 72, alignment: .leading)
    }
}

private struct SummaryMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct TechnicalSection: View {
    let title: String
    let metrics: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                ForEach(Array(metrics.enumerated()), id: \.offset) { _, metric in
                    GridRow {
                        Text(metric.0)
                            .foregroundStyle(.secondary)
                        Text(metric.1)
                            .monospacedDigit()
                            .textSelection(.enabled)
                    }
                }
            }
            .font(.callout)
        }
    }
}

private struct ChannelAnalysisRow: View {
    let channel: AudioChannelAnalysis
    let truePeakDBTP: Double?

    var body: some View {
        HStack(spacing: 20) {
            Text("Ch \(channel.channelIndex)")
                .font(.caption.weight(.semibold))
                .frame(width: 38, alignment: .leading)
            measurement("RMS", AnalysisValueFormatter.decibels(channel.metrics.rmsDBFS))
            measurement("Peak", AnalysisValueFormatter.decibels(channel.metrics.samplePeakDBFS))
            measurement("True Peak", AnalysisValueFormatter.truePeak(truePeakDBTP))
            measurement("DR", AnalysisValueFormatter.dynamicRange(channel.dynamicRange.dynamicRangeDB))
        }
        .padding(.vertical, 5)
    }

    private func measurement(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
