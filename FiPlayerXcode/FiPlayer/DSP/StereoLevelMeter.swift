//
//  StereoLevelMeter.swift
//  FiPlayer
//

import SwiftUI

struct DSPMeterPanel: View {
    @ObservedObject var monitor: DSPMeterMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StereoLevelMeter(
                display: monitor.displayedOutput,
                resetIndicators: monitor.resetIndicators
            )

            VStack(alignment: .leading, spacing: 8) {
                MeterValueRow(
                    label: "Input Peak",
                    value: formattedPeak(monitor.meter.inputPeakDBFS)
                )
                MeterValueRow(
                    label: "Output Peak",
                    value: formattedPeak(monitor.meter.outputPeakDBFS)
                )
                MeterValueRow(
                    label: "Headroom",
                    value: formattedHeadroom(monitor.meter.headroomDB)
                )
            }

            if monitor.isClipWarningVisible {
                Label("DSP output exceeded 0 dBFS", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.red)
            }
        }
    }

    private func formattedPeak(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.1f dBFS", value)
    }

    private func formattedHeadroom(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%+.1f dB", value)
    }
}

struct StereoLevelMeter: View {
    let display: StereoMeterDisplay
    let resetIndicators: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Stereo Output")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                Button(action: resetIndicators) {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.plain)
                .help("Reset peak hold and clip indicators")
            }

            MeterScaleLabels()
                .frame(height: 14)

            MeterChannel(
                name: "L",
                levelDB: display.leftDB,
                heldPeakDB: display.leftPeakHoldDB,
                isClipped: display.leftClipped
            )
            MeterChannel(
                name: "R",
                levelDB: display.rightDB,
                heldPeakDB: display.rightPeakHoldDB,
                isClipped: display.rightClipped
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Stereo output level meter")
    }
}

private struct MeterValueRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .lineLimit(1)
                .monospacedDigit()
        }
        .font(.callout)
    }
}

private struct MeterScaleLabels: View {
    var body: some View {
        GeometryReader { geometry in
            let leading = MeterChannel.labelWidth + MeterChannel.spacing
            let trailing = MeterChannel.clipWidth + MeterChannel.spacing
            let meterWidth = max(geometry.size.width - leading - trailing, 0)
            let ticks = meterWidth < 420 ? StereoMeterScale.compactTicks : StereoMeterScale.ticks

            ZStack(alignment: .topLeading) {
                ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
                    let x = leading + (StereoMeterScale.position(for: tick) * meterWidth)
                    Text(label(for: tick))
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .position(x: x, y: 7)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func label(for value: Double?) -> String {
        guard let value else { return "-∞" }
        if value > 0 { return "+\(Int(value))" }
        return "\(Int(value))"
    }
}

private struct MeterChannel: View {
    static let labelWidth = 14.0
    static let clipWidth = 10.0
    static let spacing = 6.0

    let name: String
    let levelDB: Double
    let heldPeakDB: Double
    let isClipped: Bool

    var body: some View {
        HStack(spacing: Self.spacing) {
            Text(name)
                .font(.caption.weight(.semibold).monospaced())
                .foregroundStyle(.secondary)
                .frame(width: Self.labelWidth, alignment: .leading)

            MonitorSurface { context, bounds in
                drawMeter(context: context, size: bounds.size)
            }
            .frame(height: 14)

            Circle()
                .fill(isClipped ? Color.red : Color.secondary.opacity(0.22))
                .overlay {
                    Circle().stroke(.white.opacity(isClipped ? 0.4 : 0.08), lineWidth: 0.5)
                }
                .frame(width: Self.clipWidth, height: Self.clipWidth)
                .help(isClipped ? "Clipping detected" : "No clipping detected")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) channel")
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        guard levelDB.isFinite else { return "Silence" }
        let clipping = isClipped ? ", clipping detected" : ""
        return String(format: "%.1f decibels full scale%@", levelDB, clipping)
    }

    private func drawMeter(context: CGContext, size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        let track = CGPath(roundedRect: bounds, cornerWidth: 2, cornerHeight: 2, transform: nil)
        context.addPath(track)
        context.setFillColor(NSColor.black.withAlphaComponent(0.28).cgColor)
        context.fillPath()

        let levelPosition = StereoMeterScale.position(for: levelDB)
        drawZone(
            context: context,
            size: size,
            from: 0,
            to: StereoMeterScale.position(for: -12),
            level: levelPosition,
            color: .systemGreen
        )
        drawZone(
            context: context,
            size: size,
            from: StereoMeterScale.position(for: -12),
            to: StereoMeterScale.position(for: -3),
            level: levelPosition,
            color: .systemOrange
        )
        drawZone(
            context: context,
            size: size,
            from: StereoMeterScale.position(for: -3),
            to: 1,
            level: levelPosition,
            color: .systemRed
        )

        let zeroX = StereoMeterScale.position(for: 0) * size.width
        context.move(to: CGPoint(x: zeroX, y: 0))
        context.addLine(to: CGPoint(x: zeroX, y: size.height))
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
        context.setLineWidth(1)
        context.strokePath()

        if heldPeakDB.isFinite {
            let markerX = StereoMeterScale.position(for: heldPeakDB) * size.width
            let marker = CGRect(x: max(markerX - 1, 0), y: 0, width: 1, height: size.height / 2)
            context.setFillColor(NSColor.white.withAlphaComponent(0.7).cgColor)
            context.fill(marker)
        }

        context.addPath(track)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        context.setLineWidth(0.5)
        context.strokePath()
    }

    private func drawZone(
        context: CGContext,
        size: CGSize,
        from start: Double,
        to end: Double,
        level: Double,
        color: NSColor
    ) {
        let visibleEnd = min(level, end)
        guard visibleEnd > start else { return }
        let rect = CGRect(
            x: start * size.width,
            y: 0,
            width: (visibleEnd - start) * size.width,
            height: size.height
        )
        context.setFillColor(color.cgColor)
        context.fill(rect)
    }
}
