//
//  EQBand.swift
//  FiPlayer
//

import Foundation

enum EQFilterType: String, CaseIterable, Codable, Identifiable, Sendable {
    case bell = "Bell"
    case lowShelf = "Low Shelf"
    case highShelf = "High Shelf"
    case lowPass = "Low Pass"
    case highPass = "High Pass"
    case bandPass = "Band Pass"
    case notch = "Notch"
    case allPass = "All Pass"
    case tiltShelf = "Tilt Shelf"

    var id: String { rawValue }

    static var liveCases: [EQFilterType] {
        allCases.filter { $0 != .allPass }
    }

    var supportsGain: Bool {
        switch self {
        case .bell, .lowShelf, .highShelf, .tiltShelf:
            true
        case .lowPass, .highPass, .bandPass, .notch, .allPass:
            false
        }
    }

    var supportsQ: Bool {
        switch self {
        case .bell, .bandPass, .notch, .allPass, .lowPass, .highPass:
            true
        case .lowShelf, .highShelf, .tiltShelf:
            false
        }
    }

    var supportsSlope: Bool { self == .lowPass || self == .highPass }
    var supportsOrder: Bool { self == .allPass }

    var systemImage: String {
        switch self {
        case .bell: "waveform.path"
        case .lowShelf: "chart.line.downtrend.xyaxis"
        case .highShelf: "chart.line.uptrend.xyaxis"
        case .lowPass: "line.diagonal.arrow"
        case .highPass: "line.diagonal"
        case .bandPass: "arrow.left.and.right"
        case .notch: "arrow.down.to.line.compact"
        case .allPass: "phase"
        case .tiltShelf: "arrow.up.right"
        }
    }
}

enum EQFilterSlope: Int, CaseIterable, Codable, Identifiable, Sendable {
    case six = 1
    case twelve = 2
    case eighteen = 3
    case twentyFour = 4
    case thirtySix = 6
    case fortyEight = 8

    var id: Int { rawValue }
    var decibelsPerOctave: Int { rawValue * 6 }
    var title: String { "\(decibelsPerOctave) dB/oct" }
}

enum EQAllPassOrder: Int, CaseIterable, Codable, Identifiable, Sendable {
    case first = 1
    case second = 2

    var id: Int { rawValue }
    var title: String { rawValue == 1 ? "1st" : "2nd" }
}

struct EQBand: Identifiable, Equatable, Codable, Sendable {
    var id: UUID
    var filterType: EQFilterType
    var frequency: Double
    var gain: Double
    var q: Double
    var slope: EQFilterSlope
    var allPassOrder: EQAllPassOrder
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        filterType: EQFilterType = .bell,
        frequency: Double = 1_000,
        gain: Double = 0,
        q: Double = 0.707_106_781_186_547_6,
        slope: EQFilterSlope = .twelve,
        allPassOrder: EQAllPassOrder = .second,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.filterType = filterType
        self.frequency = frequency
        self.gain = gain
        self.q = q
        self.slope = slope
        self.allPassOrder = allPassOrder
        self.isEnabled = isEnabled
    }

    func sanitized(for sampleRate: Double) -> EQBand {
        var copy = self
        let nyquistLimit = max(sampleRate * 0.5 * 0.98, 20)
        copy.frequency = min(max(frequency.isFinite ? frequency : 1_000, 10), nyquistLimit)
        copy.gain = min(max(gain.isFinite ? gain : 0, -24), 24)
        copy.q = min(max(q.isFinite ? q : 0.707_106_781_186_547_6, 0.1), 24)
        return copy
    }

    var sectionCost: Int {
        switch filterType {
        case .lowPass, .highPass:
            (slope.rawValue + 1) / 2
        case .tiltShelf:
            2
        case .bell, .lowShelf, .highShelf, .bandPass, .notch, .allPass:
            1
        }
    }

    func coefficients(sampleRate: Double) -> [BiquadCoefficients] {
        guard isEnabled, sampleRate.isFinite, sampleRate > 0 else { return [] }
        let band = sanitized(for: sampleRate)

        switch band.filterType {
        case .bell:
            return [.bell(frequency: band.frequency, gainDB: band.gain, q: band.q, sampleRate: sampleRate)]
        case .lowShelf:
            return [.lowShelf(frequency: band.frequency, gainDB: band.gain, slope: 1, sampleRate: sampleRate)]
        case .highShelf:
            return [.highShelf(frequency: band.frequency, gainDB: band.gain, slope: 1, sampleRate: sampleRate)]
        case .lowPass:
            return Self.cutCoefficients(isHighPass: false, band: band, sampleRate: sampleRate)
        case .highPass:
            return Self.cutCoefficients(isHighPass: true, band: band, sampleRate: sampleRate)
        case .bandPass:
            return [.bandPass(frequency: band.frequency, q: band.q, sampleRate: sampleRate)]
        case .notch:
            return [.notch(frequency: band.frequency, q: band.q, sampleRate: sampleRate)]
        case .allPass:
            if band.allPassOrder == .first {
                return [.firstOrderAllPass(frequency: band.frequency, sampleRate: sampleRate)]
            }
            return [.allPass(frequency: band.frequency, q: band.q, sampleRate: sampleRate)]
        case .tiltShelf:
            return [
                .lowShelf(frequency: band.frequency, gainDB: -band.gain * 0.5, slope: 1, sampleRate: sampleRate),
                .highShelf(frequency: band.frequency, gainDB: band.gain * 0.5, slope: 1, sampleRate: sampleRate)
            ]
        }
    }

    private static func cutCoefficients(
        isHighPass: Bool,
        band: EQBand,
        sampleRate: Double
    ) -> [BiquadCoefficients] {
        let order = band.slope.rawValue
        var result: [BiquadCoefficients] = []
        if order.isMultiple(of: 2) == false {
            result.append(
                isHighPass
                    ? .firstOrderHighPass(frequency: band.frequency, sampleRate: sampleRate)
                    : .firstOrderLowPass(frequency: band.frequency, sampleRate: sampleRate)
            )
        }

        let pairCount = order / 2
        guard pairCount > 0 else { return result }
        let resonanceScale = band.q / 0.707_106_781_186_547_6
        for index in 0..<pairCount {
            let angle = Double(2 * index + 1) * .pi / Double(2 * order)
            let butterworthQ = 1 / (2 * sin(angle))
            let sectionQ = min(max(butterworthQ * resonanceScale, 0.1), 24)
            result.append(
                isHighPass
                    ? .highPass(frequency: band.frequency, q: sectionQ, sampleRate: sampleRate)
                    : .lowPass(frequency: band.frequency, q: sectionQ, sampleRate: sampleRate)
            )
        }
        return result
    }
}

struct BiquadCoefficients: Equatable, Sendable {
    let b0: Double
    let b1: Double
    let b2: Double
    let a1: Double
    let a2: Double

    static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    func response(frequency: Double, sampleRate: Double) -> ComplexValue {
        guard frequency.isFinite, sampleRate > 0 else { return .one }
        let omega = 2 * Double.pi * min(max(frequency, 0), sampleRate * 0.5) / sampleRate
        let z1 = ComplexValue(real: cos(omega), imaginary: -sin(omega))
        let z2 = z1 * z1
        let numerator = ComplexValue(real: b0) + z1 * b1 + z2 * b2
        let denominator = ComplexValue.one + z1 * a1 + z2 * a2
        return numerator / denominator
    }

    var polesAreStable: Bool {
        abs(a2) < 1 && (1 + a1 + a2) > 0 && (1 - a1 + a2) > 0
    }

    static func bell(frequency: Double, gainDB: Double, q: Double, sampleRate: Double) -> Self {
        let values = common(frequency: frequency, q: q, sampleRate: sampleRate)
        let amplitude = pow(10, gainDB / 40)
        return normalized(
            b0: 1 + values.alpha * amplitude,
            b1: -2 * values.cosine,
            b2: 1 - values.alpha * amplitude,
            a0: 1 + values.alpha / amplitude,
            a1: -2 * values.cosine,
            a2: 1 - values.alpha / amplitude
        )
    }

    static func lowPass(frequency: Double, q: Double, sampleRate: Double) -> Self {
        let values = common(frequency: frequency, q: q, sampleRate: sampleRate)
        return normalized(
            b0: (1 - values.cosine) * 0.5,
            b1: 1 - values.cosine,
            b2: (1 - values.cosine) * 0.5,
            a0: 1 + values.alpha,
            a1: -2 * values.cosine,
            a2: 1 - values.alpha
        )
    }

    static func highPass(frequency: Double, q: Double, sampleRate: Double) -> Self {
        let values = common(frequency: frequency, q: q, sampleRate: sampleRate)
        return normalized(
            b0: (1 + values.cosine) * 0.5,
            b1: -(1 + values.cosine),
            b2: (1 + values.cosine) * 0.5,
            a0: 1 + values.alpha,
            a1: -2 * values.cosine,
            a2: 1 - values.alpha
        )
    }

    static func bandPass(frequency: Double, q: Double, sampleRate: Double) -> Self {
        let values = common(frequency: frequency, q: q, sampleRate: sampleRate)
        return normalized(
            b0: values.alpha,
            b1: 0,
            b2: -values.alpha,
            a0: 1 + values.alpha,
            a1: -2 * values.cosine,
            a2: 1 - values.alpha
        )
    }

    static func notch(frequency: Double, q: Double, sampleRate: Double) -> Self {
        let values = common(frequency: frequency, q: q, sampleRate: sampleRate)
        return normalized(
            b0: 1,
            b1: -2 * values.cosine,
            b2: 1,
            a0: 1 + values.alpha,
            a1: -2 * values.cosine,
            a2: 1 - values.alpha
        )
    }

    static func allPass(frequency: Double, q: Double, sampleRate: Double) -> Self {
        let values = common(frequency: frequency, q: q, sampleRate: sampleRate)
        return normalized(
            b0: 1 - values.alpha,
            b1: -2 * values.cosine,
            b2: 1 + values.alpha,
            a0: 1 + values.alpha,
            a1: -2 * values.cosine,
            a2: 1 - values.alpha
        )
    }

    static func firstOrderLowPass(frequency: Double, sampleRate: Double) -> Self {
        let k = tan(.pi * frequency / sampleRate)
        let normalization = 1 / (1 + k)
        return Self(b0: k * normalization, b1: k * normalization, b2: 0, a1: (k - 1) * normalization, a2: 0)
    }

    static func firstOrderHighPass(frequency: Double, sampleRate: Double) -> Self {
        let k = tan(.pi * frequency / sampleRate)
        let normalization = 1 / (1 + k)
        return Self(b0: normalization, b1: -normalization, b2: 0, a1: (k - 1) * normalization, a2: 0)
    }

    static func firstOrderAllPass(frequency: Double, sampleRate: Double) -> Self {
        let k = tan(.pi * frequency / sampleRate)
        let coefficient = (k - 1) / (k + 1)
        return Self(b0: coefficient, b1: 1, b2: 0, a1: coefficient, a2: 0)
    }

    static func lowShelf(frequency: Double, gainDB: Double, slope: Double, sampleRate: Double) -> Self {
        shelf(frequency: frequency, gainDB: gainDB, slope: slope, sampleRate: sampleRate, isHigh: false)
    }

    static func highShelf(frequency: Double, gainDB: Double, slope: Double, sampleRate: Double) -> Self {
        shelf(frequency: frequency, gainDB: gainDB, slope: slope, sampleRate: sampleRate, isHigh: true)
    }

    private static func shelf(
        frequency: Double,
        gainDB: Double,
        slope: Double,
        sampleRate: Double,
        isHigh: Bool
    ) -> Self {
        let omega = 2 * Double.pi * frequency / sampleRate
        let cosine = cos(omega)
        let sine = sin(omega)
        let amplitude = pow(10, gainDB / 40)
        let safeSlope = min(max(slope, 0.1), 1)
        let alpha = sine * 0.5 * sqrt((amplitude + 1 / amplitude) * (1 / safeSlope - 1) + 2)
        let beta = 2 * sqrt(amplitude) * alpha

        if isHigh {
            return normalized(
                b0: amplitude * ((amplitude + 1) + (amplitude - 1) * cosine + beta),
                b1: -2 * amplitude * ((amplitude - 1) + (amplitude + 1) * cosine),
                b2: amplitude * ((amplitude + 1) + (amplitude - 1) * cosine - beta),
                a0: (amplitude + 1) - (amplitude - 1) * cosine + beta,
                a1: 2 * ((amplitude - 1) - (amplitude + 1) * cosine),
                a2: (amplitude + 1) - (amplitude - 1) * cosine - beta
            )
        }
        return normalized(
            b0: amplitude * ((amplitude + 1) - (amplitude - 1) * cosine + beta),
            b1: 2 * amplitude * ((amplitude - 1) - (amplitude + 1) * cosine),
            b2: amplitude * ((amplitude + 1) - (amplitude - 1) * cosine - beta),
            a0: (amplitude + 1) + (amplitude - 1) * cosine + beta,
            a1: -2 * ((amplitude - 1) + (amplitude + 1) * cosine),
            a2: (amplitude + 1) + (amplitude - 1) * cosine - beta
        )
    }

    private static func common(frequency: Double, q: Double, sampleRate: Double) -> (cosine: Double, alpha: Double) {
        let omega = 2 * Double.pi * frequency / sampleRate
        return (cos(omega), sin(omega) / (2 * max(q, 0.000_001)))
    }

    private static func normalized(
        b0: Double,
        b1: Double,
        b2: Double,
        a0: Double,
        a1: Double,
        a2: Double
    ) -> Self {
        guard a0.isFinite, abs(a0) > Double.leastNonzeroMagnitude else { return .identity }
        return Self(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }
}

struct EqualizerConfiguration: Equatable, Sendable {
    static let maximumSectionCount = 128

    let bands: [EQBand]
    let sampleRate: Double
    let sections: [BiquadCoefficients]
    let isBypassed: Bool

    init(bands: [EQBand], isEnabled: Bool, sampleRate: Double) {
        self.bands = bands
        self.sampleRate = sampleRate
        sections = Array(bands.flatMap { $0.coefficients(sampleRate: sampleRate) }.prefix(Self.maximumSectionCount))
        isBypassed = !isEnabled
    }

    static let bypassed = EqualizerConfiguration(bands: [], isEnabled: false, sampleRate: 48_000)

    func response(frequency: Double, sampleRate: Double) -> ComplexValue {
        guard !isBypassed else { return .one }
        return sections.reduce(.one) { result, coefficients in
            result * coefficients.response(frequency: frequency, sampleRate: sampleRate)
        }
    }

    func magnitudeDB(frequency: Double, sampleRate: Double) -> Double {
        20 * log10(max(response(frequency: frequency, sampleRate: sampleRate).magnitude, 1e-12))
    }

    func phaseDegrees(frequency: Double, sampleRate: Double) -> Double {
        response(frequency: frequency, sampleRate: sampleRate).phase * 180 / .pi
    }
}

struct ComplexValue: Equatable, Sendable {
    let real: Double
    let imaginary: Double

    init(real: Double, imaginary: Double = 0) {
        self.real = real
        self.imaginary = imaginary
    }

    static let one = ComplexValue(real: 1)

    var magnitude: Double { hypot(real, imaginary) }
    var phase: Double { atan2(imaginary, real) }

    static func + (lhs: ComplexValue, rhs: ComplexValue) -> ComplexValue {
        ComplexValue(real: lhs.real + rhs.real, imaginary: lhs.imaginary + rhs.imaginary)
    }

    static func * (lhs: ComplexValue, rhs: ComplexValue) -> ComplexValue {
        ComplexValue(
            real: lhs.real * rhs.real - lhs.imaginary * rhs.imaginary,
            imaginary: lhs.real * rhs.imaginary + lhs.imaginary * rhs.real
        )
    }

    static func * (lhs: ComplexValue, rhs: Double) -> ComplexValue {
        ComplexValue(real: lhs.real * rhs, imaginary: lhs.imaginary * rhs)
    }

    static func / (lhs: ComplexValue, rhs: ComplexValue) -> ComplexValue {
        let denominator = rhs.real * rhs.real + rhs.imaginary * rhs.imaginary
        guard denominator > Double.leastNonzeroMagnitude else {
            return ComplexValue(real: .infinity, imaginary: .infinity)
        }
        return ComplexValue(
            real: (lhs.real * rhs.real + lhs.imaginary * rhs.imaginary) / denominator,
            imaginary: (lhs.imaginary * rhs.real - lhs.real * rhs.imaginary) / denominator
        )
    }
}
