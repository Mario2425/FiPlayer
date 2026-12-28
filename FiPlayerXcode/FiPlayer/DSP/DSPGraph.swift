//
//  DSPGraph.swift
//  FiPlayer
//
//  Created by Codex on 14.06.2026.
//

import Foundation

struct PreampConfiguration: Equatable, Sendable {
    static let gainRange = -24.0...12.0

    let gainDB: Double
    let isEnabled: Bool

    init(gainDB: Double, isEnabled: Bool) {
        self.gainDB = min(max(gainDB, Self.gainRange.lowerBound), Self.gainRange.upperBound)
        self.isEnabled = isEnabled
    }

    var effectiveGainDB: Double {
        isEnabled ? gainDB : 0
    }

    var linearGain: Double {
        pow(10, effectiveGainDB / 20)
    }
}

struct StereoPeakLevels: Equatable, Sendable {
    let left: Double
    let right: Double

    init(left: Double, right: Double) {
        self.left = max(left, 0)
        self.right = max(right, 0)
    }

    init(mono peak: Double) {
        self.init(left: peak, right: peak)
    }

    static let silence = StereoPeakLevels(mono: 0)

    var maximum: Double { max(left, right) }

    func mergingMaximum(with other: StereoPeakLevels) -> StereoPeakLevels {
        StereoPeakLevels(
            left: max(left, other.left),
            right: max(right, other.right)
        )
    }
}

struct DSPMeterSnapshot: Equatable, Sendable {
    let input: StereoPeakLevels
    let output: StereoPeakLevels
    let inputWasObserved: Bool
    let outputWasObserved: Bool

    init(
        input: StereoPeakLevels,
        output: StereoPeakLevels,
        inputWasObserved: Bool = true,
        outputWasObserved: Bool = true
    ) {
        self.input = input
        self.output = output
        self.inputWasObserved = inputWasObserved
        self.outputWasObserved = outputWasObserved
    }

    init(inputPeak: Double, outputPeak: Double) {
        self.init(input: StereoPeakLevels(mono: inputPeak), output: StereoPeakLevels(mono: outputPeak))
    }

    static let silence = DSPMeterSnapshot(
        input: .silence,
        output: .silence,
        inputWasObserved: false,
        outputWasObserved: false
    )

    var inputPeak: Double { input.maximum }
    var outputPeak: Double { output.maximum }
    var inputPeakDBFS: Double? { Self.decibels(inputPeak) }
    var outputPeakDBFS: Double? { Self.decibels(outputPeak) }
    var headroomDB: Double? { outputPeakDBFS.map { -$0 } }
    var isClipping: Bool { outputPeak > 1 }

    func mergingMaximum(with other: DSPMeterSnapshot) -> DSPMeterSnapshot {
        DSPMeterSnapshot(
            input: input.mergingMaximum(with: other.input),
            output: output.mergingMaximum(with: other.output),
            inputWasObserved: inputWasObserved || other.inputWasObserved,
            outputWasObserved: outputWasObserved || other.outputWasObserved
        )
    }

    private static func decibels(_ amplitude: Double) -> Double? {
        guard amplitude.isFinite, amplitude > 0 else { return nil }
        return 20 * log10(amplitude)
    }
}

enum PreampDSP {
    static func process(_ samples: [Double], configuration: PreampConfiguration) -> [Double] {
        let gain = configuration.linearGain
        return samples.map { $0 * gain }
    }
}

private struct DSPMeterMonitorState: Equatable {
    let meter: DSPMeterSnapshot
    let displayedOutput: StereoMeterDisplay
    let isClipWarningVisible: Bool

    static let silence = DSPMeterMonitorState(
        meter: .silence,
        displayedOutput: .silence,
        isClipWarningVisible: false
    )
}

@MainActor
final class DSPMeterMonitor: ObservableObject {
    @Published private var state = DSPMeterMonitorState.silence

    private var ballistics = StereoMeterBallistics()
    private var numericAccumulator = DSPMeterSnapshot.silence
    private var lastNumericUpdate: Date?
    private var lastOutputObservation: TimeInterval?
    private var lastClipDate: Date?
    private let numericUpdateInterval: TimeInterval = 0.25
    private let clipHoldDuration: TimeInterval = 2

    var meter: DSPMeterSnapshot { state.meter }
    var displayedOutput: StereoMeterDisplay { state.displayedOutput }
    var isClipWarningVisible: Bool { state.isClipWarningVisible }

    func update(_ snapshot: DSPMeterSnapshot, at date: Date) {
        let timestamp = date.timeIntervalSinceReferenceDate
        let display: StereoMeterDisplay
        if snapshot.outputWasObserved {
            lastOutputObservation = timestamp
            display = ballistics.update(snapshot.output, at: timestamp)
        } else if let lastOutputObservation, timestamp - lastOutputObservation >= 0.05 {
            display = ballistics.update(.silence, at: timestamp)
        } else {
            ballistics.skipUnobservedInterval(to: timestamp)
            display = ballistics.display
        }
        numericAccumulator = numericAccumulator.mergingMaximum(with: snapshot)
        let numericMeter: DSPMeterSnapshot
        if let lastNumericUpdate {
            if date.timeIntervalSince(lastNumericUpdate) >= numericUpdateInterval {
                numericMeter = numericAccumulator
                numericAccumulator = .silence
                self.lastNumericUpdate = date
            } else {
                numericMeter = state.meter
            }
        } else {
            numericMeter = snapshot
            numericAccumulator = .silence
            lastNumericUpdate = date
        }

        var isWarningVisible = state.isClipWarningVisible
        if snapshot.isClipping {
            lastClipDate = date
            isWarningVisible = true
        } else if let lastClipDate, date.timeIntervalSince(lastClipDate) >= clipHoldDuration {
            isWarningVisible = false
            self.lastClipDate = nil
        }
        let nextState = DSPMeterMonitorState(
            meter: numericMeter,
            displayedOutput: display,
            isClipWarningVisible: isWarningVisible
        )
        if state != nextState { state = nextState }
    }

    func reset() {
        ballistics.reset()
        numericAccumulator = .silence
        lastNumericUpdate = nil
        lastOutputObservation = nil
        lastClipDate = nil
        state = .silence
    }

    func resetIndicators() {
        ballistics.resetIndicators()
        lastClipDate = nil
        state = DSPMeterMonitorState(
            meter: state.meter,
            displayedOutput: ballistics.display,
            isClipWarningVisible: false
        )
    }
}

@MainActor
final class DSPGraph: ObservableObject {
    private enum Keys {
        static let preampGainDB = "dsp.preampGainDB"
        static let preampEnabled = "dsp.preampEnabled"
        static let equalizerEnabled = "dsp.equalizerEnabled"
        static let equalizerBands = "dsp.equalizerBands"
    }

    @Published var preampGainDB: Double {
        didSet {
            let clamped = min(
                max(preampGainDB, PreampConfiguration.gainRange.lowerBound),
                PreampConfiguration.gainRange.upperBound
            )
            if clamped != preampGainDB {
                preampGainDB = clamped
                return
            }
            defaults.set(preampGainDB, forKey: Keys.preampGainDB)
        }
    }

    @Published var isPreampEnabled: Bool {
        didSet { defaults.set(isPreampEnabled, forKey: Keys.preampEnabled) }
    }

    @Published var isEqualizerEnabled: Bool {
        didSet { defaults.set(isEqualizerEnabled, forKey: Keys.equalizerEnabled) }
    }

    @Published var bands: [EQBand] {
        didSet {
            guard reservedEqualizerSectionCount <= EqualizerConfiguration.maximumSectionCount else {
                bands = oldValue
                return
            }
            guard let encoded = try? JSONEncoder().encode(bands) else { return }
            defaults.set(encoded, forKey: Keys.equalizerBands)
        }
    }

    @Published private(set) var equalizerSampleRate: Double = 48_000

    let meterMonitor = DSPMeterMonitor()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedGain = defaults.object(forKey: Keys.preampGainDB) as? Double ?? 0
        preampGainDB = min(
            max(storedGain, PreampConfiguration.gainRange.lowerBound),
            PreampConfiguration.gainRange.upperBound
        )
        isPreampEnabled = defaults.object(forKey: Keys.preampEnabled) as? Bool ?? true
        isEqualizerEnabled = defaults.object(forKey: Keys.equalizerEnabled) as? Bool ?? false
        if
            let data = defaults.data(forKey: Keys.equalizerBands),
            let storedBands = try? JSONDecoder().decode([EQBand].self, from: data),
            !storedBands.isEmpty
        {
            bands = storedBands
        } else {
            bands = [EQBand()]
        }
    }

    var configuration: PreampConfiguration {
        PreampConfiguration(gainDB: preampGainDB, isEnabled: isPreampEnabled)
    }

    var meter: DSPMeterSnapshot { meterMonitor.meter }
    var displayedOutputMeter: StereoMeterDisplay { meterMonitor.displayedOutput }
    var isClipWarningVisible: Bool { meterMonitor.isClipWarningVisible }

    var enabledBandCount: Int {
        bands.filter(\.isEnabled).count
    }

    var equalizerConfiguration: EqualizerConfiguration {
        EqualizerConfiguration(
            bands: bands,
            isEnabled: isEqualizerEnabled,
            sampleRate: equalizerSampleRate
        )
    }

    var equalizerSectionCount: Int {
        bands.flatMap { $0.coefficients(sampleRate: equalizerSampleRate) }.count
    }

    var reservedEqualizerSectionCount: Int {
        bands.reduce(0) { $0 + $1.sectionCost }
    }

    func updateMeter(_ snapshot: DSPMeterSnapshot, at date: Date = Date()) {
        meterMonitor.update(snapshot, at: date)
    }

    func resetMeter() {
        meterMonitor.reset()
    }

    func resetMeterIndicators() {
        meterMonitor.resetIndicators()
    }

    func setEqualizerSampleRate(_ sampleRate: Double) {
        guard sampleRate.isFinite, sampleRate > 0, sampleRate != equalizerSampleRate else { return }
        equalizerSampleRate = sampleRate
    }

    func canAddBand(type: EQFilterType = .bell) -> Bool {
        let candidate = EQBand(filterType: type)
        return reservedEqualizerSectionCount + candidate.sectionCost
            <= EqualizerConfiguration.maximumSectionCount
    }

    @discardableResult
    func addBand(type: EQFilterType = .bell, frequency: Double = 1_000) -> UUID? {
        guard canAddBand(type: type) else { return nil }
        let band = EQBand(filterType: type, frequency: frequency)
        bands.append(band)
        return band.id
    }

    func removeBands(at offsets: IndexSet) {
        bands.remove(atOffsets: offsets)
    }

    func removeBand(id: UUID) {
        bands.removeAll { $0.id == id }
    }

    @discardableResult
    func duplicateBand(id: UUID) -> UUID? {
        guard let index = bands.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = bands[index]
        guard reservedEqualizerSectionCount + copy.sectionCost
            <= EqualizerConfiguration.maximumSectionCount
        else { return nil }
        copy.id = UUID()
        bands.insert(copy, at: bands.index(after: index))
        return copy.id
    }

    func resetEqualizer() {
        bands = [EQBand()]
        isEqualizerEnabled = false
    }
}
