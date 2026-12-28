import SwiftUI

struct OutputOscilloscope: View {
    let isPlaying: Bool
    let readSamples: () -> [SIMD2<Float>]?
    @State private var samples: [SIMD2<Float>] = []
    @State private var traceOpacity = 0.0
    @State private var lastSignal: Date?
    @State private var refresh = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Output Scope").fontWeight(.semibold).textCase(.uppercase)
                Spacer()
                Text("20 ms").monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                VStack {
                    Text("L").frame(maxHeight: .infinity)
                    Text("R").frame(maxHeight: .infinity)
                }
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 13)

                MonitorSurface { context, bounds in draw(in: context, size: bounds.size) }
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 4))
                .overlay {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                }
            }
            .frame(height: 48)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stereo output oscilloscope, 20 milliseconds")
        .onReceive(refresh, perform: update)
    }

    private func update(at date: Date) {
        if isPlaying, let latest = readSamples(),
           latest.contains(where: { abs($0.x) > 0.000_01 || abs($0.y) > 0.000_01 }) {
            samples = latest
            traceOpacity = 1
            lastSignal = date
        } else if let lastSignal {
            let elapsed = date.timeIntervalSince(lastSignal)
            let opacity = max(0, min(1, 1 - (elapsed - 0.045) / 0.16))
            if traceOpacity != opacity { traceOpacity = opacity }
            if opacity == 0 {
                samples = []
                self.lastSignal = nil
            }
        }
    }

    private func draw(in context: CGContext, size: CGSize) {
        let grid = CGMutablePath()
        for division in 1..<4 {
            let x = size.width * CGFloat(division) / 4
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: size.height))
            let y = size.height * CGFloat(division) / 4
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
        }
        context.addPath(grid)
        context.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.17).cgColor)
        context.setLineWidth(0.5)
        context.strokePath()

        drawTrace(samples, in: context, size: size, opacity: traceOpacity)
    }

    private func drawTrace(_ samples: [SIMD2<Float>], in context: CGContext, size: CGSize, opacity: Double) {
        guard opacity > 0, samples.count > 1 else { return }
        let step = size.width / CGFloat(samples.count - 1)
        let verticalScale = max(size.height / 4 - 2, 0)
        for channel in 0..<2 {
            let trace = CGMutablePath()
            let middle = size.height * (channel == 0 ? 0.25 : 0.75)
            for (index, pair) in samples.enumerated() {
                let sample = pair[channel]
                let amplitude = sample.isFinite ? CGFloat(max(-1, min(1, sample))) : 0
                let point = CGPoint(x: step * CGFloat(index), y: middle - amplitude * verticalScale)
                if index == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
            }
            let color: NSColor = channel == 0 ? .labelColor : .systemCyan
            context.addPath(trace)
            context.setStrokeColor(color.withAlphaComponent(opacity).cgColor)
            context.setLineWidth(1)
            context.strokePath()
        }
    }
}
