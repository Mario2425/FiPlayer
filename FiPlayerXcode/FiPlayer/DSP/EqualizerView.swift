//
//  EqualizerView.swift
//  FiPlayer
//

import SwiftUI

private enum EQGraphMode: String, CaseIterable, Identifiable {
    case magnitude = "Magnitude"
    case phase = "Phase"

    var id: String { rawValue }
}

struct EqualizerView: View {
    @EnvironmentObject private var dspGraph: DSPGraph
    @State private var selectedBandID: UUID?
    @State private var graphMode = EQGraphMode.magnitude
    @State private var magnitudeRange = 12.0
    @State private var phaseRange = 360.0

    private var sampleRate: Double { dspGraph.equalizerSampleRate }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            responseSection
            Divider()
            bandSection
        }
        .frame(minWidth: 920, minHeight: 620)
        .onAppear {
            if selectedBandID == nil {
                selectedBandID = dspGraph.bands.first?.id
            }
        }
        .onChange(of: dspGraph.bands.map(\.id)) { _, identifiers in
            if let selectedBandID, identifiers.contains(selectedBandID) { return }
            selectedBandID = identifiers.first
        }
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Parametric Equalizer")
                    .font(.title2.weight(.semibold))
                Text("\(Int(sampleRate.rounded())) Hz  •  \(dspGraph.enabledBandCount) active  •  \(dspGraph.equalizerSectionCount) sections")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Toggle("Equalizer", isOn: $dspGraph.isEqualizerEnabled)
                .toggleStyle(.switch)

            Spacer()

            Picker("Graph", selection: $graphMode) {
                ForEach(EQGraphMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 190)

            Picker("Range", selection: graphMode == .magnitude ? $magnitudeRange : $phaseRange) {
                if graphMode == .magnitude {
                    Text("±6 dB").tag(6.0)
                    Text("±12 dB").tag(12.0)
                    Text("±24 dB").tag(24.0)
                    Text("±36 dB").tag(36.0)
                } else {
                    Text("±180°").tag(180.0)
                    Text("±360°").tag(360.0)
                    Text("±720°").tag(720.0)
                }
            }
            .frame(width: 105)

            Menu {
                ForEach(EQFilterType.liveCases) { type in
                    Button {
                        selectedBandID = dspGraph.addBand(type: type)
                    } label: {
                        Label(type.rawValue, systemImage: type.systemImage)
                    }
                    .disabled(!dspGraph.canAddBand(type: type))
                }
            } label: {
                Image(systemName: "plus")
            }
            .help("Add filter")

            Button {
                dspGraph.resetEqualizer()
                selectedBandID = dspGraph.bands.first?.id
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .help("Reset equalizer")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var responseSection: some View {
        EQResponseGraph(
            bands: $dspGraph.bands,
            isEnabled: dspGraph.isEqualizerEnabled,
            selectedBandID: $selectedBandID,
            mode: graphMode,
            verticalRange: graphMode == .magnitude ? magnitudeRange : phaseRange,
            sampleRate: sampleRate
        )
        .frame(minHeight: 270, idealHeight: 340, maxHeight: 390)
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var bandSection: some View {
        VStack(spacing: 0) {
            EQBandColumnHeader()
            Divider()

            if dspGraph.bands.isEmpty {
                ContentUnavailableView {
                    Label("No Filters", systemImage: "slider.horizontal.3")
                } actions: {
                    Button("Add Bell Filter") {
                        selectedBandID = dspGraph.addBand()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach($dspGraph.bands) { $band in
                            EQBandRow(
                                band: $band,
                                sampleRate: sampleRate,
                                isSelected: selectedBandID == band.id,
                                onSelect: { selectedBandID = band.id },
                                onDuplicate: {
                                    selectedBandID = dspGraph.duplicateBand(id: band.id)
                                },
                                onDelete: {
                                    dspGraph.removeBand(id: band.id)
                                }
                            )
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(minHeight: 210, maxHeight: .infinity)
    }
}

private struct EQResponseGraph: View {
    @Binding var bands: [EQBand]
    let isEnabled: Bool
    @Binding var selectedBandID: UUID?
    let mode: EQGraphMode
    let verticalRange: Double
    let sampleRate: Double

    private let minimumFrequency = 10.0
    private let frequencyTicks = [20.0, 50, 100, 200, 500, 1_000, 2_000, 5_000, 10_000, 20_000, 40_000]

    var body: some View {
        GeometryReader { geometry in
            let plot = plotRect(in: geometry.size)
            ZStack {
                Canvas { context, _ in
                    drawGrid(context: &context, plot: plot)
                    drawResponses(context: &context, plot: plot)
                }

                ForEach(Array(bands.enumerated()), id: \.element.id) { index, band in
                    let point = controlPoint(for: band, plot: plot)
                    Button {
                        selectedBandID = band.id
                    } label: {
                        ZStack {
                            Circle()
                                .fill(selectedBandID == band.id ? Color.accentColor : Color(nsColor: .controlColor))
                            Circle()
                                .stroke(Color.primary.opacity(0.72), lineWidth: 1)
                            Text("\(index + 1)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(selectedBandID == band.id ? Color.white : Color.primary)
                        }
                        .frame(width: 22, height: 22)
                        .opacity(band.isEnabled ? 1 : 0.45)
                    }
                    .buttonStyle(.plain)
                    .position(point)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                selectedBandID = band.id
                                updateBand(at: index, location: value.location, plot: plot)
                            }
                    )
                    .help("Band \(index + 1): \(band.filterType.rawValue)")
                }
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.42))
            .overlay {
                Rectangle().stroke(Color.primary.opacity(0.16), lineWidth: 1)
            }
            .clipped()
        }
    }

    private func plotRect(in size: CGSize) -> CGRect {
        CGRect(x: 54, y: 14, width: max(size.width - 70, 1), height: max(size.height - 44, 1))
    }

    private var maximumFrequency: Double {
        max(min(sampleRate * 0.5 * 0.98, 40_000), 20)
    }

    private func xPosition(frequency: Double, plot: CGRect) -> CGFloat {
        let lower = log10(minimumFrequency)
        let upper = log10(maximumFrequency)
        let normalized = (log10(min(max(frequency, minimumFrequency), maximumFrequency)) - lower) / (upper - lower)
        return plot.minX + plot.width * normalized
    }

    private func frequency(atX x: CGFloat, plot: CGRect) -> Double {
        let normalized = min(max((x - plot.minX) / plot.width, 0), 1)
        let lower = log10(minimumFrequency)
        let upper = log10(maximumFrequency)
        return pow(10, lower + Double(normalized) * (upper - lower))
    }

    private func yPosition(value: Double, plot: CGRect) -> CGFloat {
        let clamped = min(max(value, -verticalRange), verticalRange)
        return plot.midY - CGFloat(clamped / verticalRange) * plot.height * 0.5
    }

    private func value(atY y: CGFloat, plot: CGRect) -> Double {
        let normalized = Double((plot.midY - y) / (plot.height * 0.5))
        return min(max(normalized * verticalRange, -verticalRange), verticalRange)
    }

    private func controlPoint(for band: EQBand, plot: CGRect) -> CGPoint {
        let value: Double
        if mode == .magnitude {
            value = band.filterType.supportsGain ? band.gain : 0
        } else {
            let configuration = EqualizerConfiguration(bands: [band], isEnabled: true, sampleRate: sampleRate)
            value = configuration.phaseDegrees(frequency: band.frequency, sampleRate: sampleRate)
        }
        return CGPoint(x: xPosition(frequency: band.frequency, plot: plot), y: yPosition(value: value, plot: plot))
    }

    private func updateBand(at index: Int, location: CGPoint, plot: CGRect) {
        guard bands.indices.contains(index) else { return }
        bands[index].frequency = frequency(atX: location.x, plot: plot)
        if mode == .magnitude, bands[index].filterType.supportsGain {
            bands[index].gain = value(atY: location.y, plot: plot)
        }
        bands[index] = bands[index].sanitized(for: sampleRate)
    }

    private func drawGrid(context: inout GraphicsContext, plot: CGRect) {
        let gridColor = Color.primary.opacity(0.12)
        for frequency in frequencyTicks where frequency <= maximumFrequency {
            let x = xPosition(frequency: frequency, plot: plot)
            var line = Path()
            line.move(to: CGPoint(x: x, y: plot.minY))
            line.addLine(to: CGPoint(x: x, y: plot.maxY))
            context.stroke(line, with: .color(gridColor), lineWidth: 1)
            context.draw(
                Text(formatFrequency(frequency))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary),
                at: CGPoint(x: x, y: plot.maxY + 15),
                anchor: .center
            )
        }

        let step = verticalRange <= 12 ? verticalRange / 4 : verticalRange / 3
        var value = -verticalRange
        while value <= verticalRange + 0.000_1 {
            let y = yPosition(value: value, plot: plot)
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: y))
            line.addLine(to: CGPoint(x: plot.maxX, y: y))
            context.stroke(
                line,
                with: .color(value == 0 ? Color.primary.opacity(0.36) : gridColor),
                lineWidth: value == 0 ? 1.25 : 1
            )
            let label = mode == .magnitude
                ? String(format: "%+.0f", value)
                : String(format: "%+.0f°", value)
            context.draw(
                Text(label)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary),
                at: CGPoint(x: plot.minX - 8, y: y),
                anchor: .trailing
            )
            value += step
        }
    }

    private func drawResponses(context: inout GraphicsContext, plot: CGRect) {
        for band in bands where band.isEnabled {
            let configuration = EqualizerConfiguration(bands: [band], isEnabled: true, sampleRate: sampleRate)
            let selected = band.id == selectedBandID
            context.stroke(
                responsePath(configuration: configuration, plot: plot),
                with: .color(selected ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.16)),
                style: StrokeStyle(lineWidth: selected ? 1.5 : 1)
            )
        }

        let aggregate = EqualizerConfiguration(bands: bands, isEnabled: true, sampleRate: sampleRate)
        context.stroke(
            responsePath(configuration: aggregate, plot: plot),
            with: .color(isEnabled ? Color.primary.opacity(0.92) : Color.secondary.opacity(0.55)),
            style: StrokeStyle(lineWidth: 2, dash: isEnabled ? [] : [6, 4])
        )
    }

    private func responsePath(configuration: EqualizerConfiguration, plot: CGRect) -> Path {
        var path = Path()
        let sampleCount = max(Int(plot.width.rounded()), 2)
        var previousWrappedPhase: Double?
        var unwrappedPhase = 0.0
        for index in 0..<sampleCount {
            let fraction = Double(index) / Double(sampleCount - 1)
            let x = plot.minX + plot.width * fraction
            let frequency = frequency(atX: x, plot: plot)
            let value: Double
            if mode == .magnitude {
                value = configuration.magnitudeDB(frequency: frequency, sampleRate: sampleRate)
            } else {
                let wrapped = configuration.phaseDegrees(frequency: frequency, sampleRate: sampleRate)
                if let previousWrappedPhase {
                    var delta = wrapped - previousWrappedPhase
                    if delta > 180 { delta -= 360 }
                    if delta < -180 { delta += 360 }
                    unwrappedPhase += delta
                } else {
                    unwrappedPhase = wrapped
                }
                previousWrappedPhase = wrapped
                value = unwrappedPhase
            }
            let point = CGPoint(x: x, y: yPosition(value: value, plot: plot))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    private func formatFrequency(_ frequency: Double) -> String {
        frequency >= 1_000
            ? String(format: frequency.truncatingRemainder(dividingBy: 1_000) == 0 ? "%.0fk" : "%.1fk", frequency / 1_000)
            : String(format: "%.0f", frequency)
    }
}

private struct EQBandColumnHeader: View {
    var body: some View {
        HStack(spacing: 12) {
            Text("On").frame(width: 34)
            Text("Filter").frame(width: 145, alignment: .leading)
            Text("Frequency").frame(width: 110, alignment: .trailing)
            Text("Gain").frame(width: 92, alignment: .trailing)
            Text("Q").frame(width: 82, alignment: .trailing)
            Text("Slope / Order").frame(width: 120, alignment: .leading)
            Spacer()
            Color.clear.frame(width: 64)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .textCase(.uppercase)
        .padding(.horizontal, 24)
        .padding(.vertical, 9)
    }
}

private struct EQBandRow: View {
    @Binding var band: EQBand
    let sampleRate: Double
    let isSelected: Bool
    let onSelect: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: $band.isEnabled)
                .labelsHidden()
                .frame(width: 34)

            Picker("Filter", selection: $band.filterType) {
                ForEach(EQFilterType.allCases) { type in
                    Label(type.rawValue, systemImage: type.systemImage).tag(type)
                }
            }
            .labelsHidden()
            .frame(width: 145)

            valueField(value: $band.frequency, suffix: "Hz", fractionDigits: 0)
                .frame(width: 110)

            if band.filterType.supportsGain {
                valueField(value: $band.gain, suffix: "dB", fractionDigits: 1)
                    .frame(width: 92)
            } else {
                unavailableField.frame(width: 92)
            }

            if band.filterType.supportsQ {
                valueField(value: $band.q, suffix: "", fractionDigits: 2)
                    .frame(width: 82)
            } else {
                unavailableField.frame(width: 82)
            }

            Group {
                if band.filterType.supportsSlope {
                    Picker("Slope", selection: $band.slope) {
                        ForEach(EQFilterSlope.allCases) { slope in
                            Text(slope.title).tag(slope)
                        }
                    }
                    .labelsHidden()
                } else if band.filterType.supportsOrder {
                    Picker("Order", selection: $band.allPassOrder) {
                        ForEach(EQAllPassOrder.allCases) { order in
                            Text(order.title).tag(order)
                        }
                    }
                    .labelsHidden()
                } else {
                    unavailableField
                }
            }
            .frame(width: 120)

            Spacer()

            HStack(spacing: 4) {
                Button(action: onDuplicate) {
                    Image(systemName: "plus.square.on.square")
                }
                .help("Duplicate filter")
                Button(action: onDelete) {
                    Image(systemName: "trash")
                }
                .help("Delete filter")
            }
            .buttonStyle(.borderless)
            .frame(width: 64)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .opacity(band.isEnabled ? 1 : 0.62)
        .onSubmit {
            band = band.sanitized(for: sampleRate)
        }
    }

    private func valueField(
        value: Binding<Double>,
        suffix: String,
        fractionDigits: Int
    ) -> some View {
        HStack(spacing: 4) {
            TextField(
                "Value",
                value: value,
                format: .number.precision(.fractionLength(fractionDigits))
            )
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            Text(suffix)
                .foregroundStyle(.secondary)
        }
        .font(.callout.monospacedDigit())
    }

    private var unavailableField: some View {
        Text("—")
            .font(.callout.monospacedDigit())
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
    }
}
