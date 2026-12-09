import Foundation

// The noise meter tile: how loud the flat is, measured with the device's microphone, and whether the people
// downstairs are likely to hear it. The sums live here so they can be tested; `App/Home/NoiseMeter.swift` feeds in the
// microphone.
//
// How the limits were chosen (Ethan asked "at what point would my downstairs neighbours hear me", 9 December 2026):
// - A floor between flats built or converted since 2003 has to cut airborne sound by at least 45 dB (43 dB in a
//   conversion) under Building Regulations Part E. Older floors are often worse, and bass gets through more easily.
// - A quiet living room downstairs sits around 30 to 35 dB(A) in the day (BS 8233 asks for 35); a bedroom at night
//   around 25 to 30 dB(A). Sound becomes noticeable once what comes through the floor reaches that.
// - The Noise Act 1996 lets the council act on night noise (23:00 to 07:00) of 34 dB(A) or more inside a neighbour's
//   home: well past "audible".
// - So sound in the room above of roughly 70 to 80 dB(A) is heard downstairs by day, 55 to 65 dB(A) at night. A phone's
//   microphone is only good to about ±5 dB, so the limits sit at the cautious end: 70 by day, 60 at night, 5 lower
//   again when the sound is mostly bass (music, films). Everyday comparisons: talking 60, the TV at a normal
//   volume 60 to 65, loud music 75 to 85.
// - Footsteps and things dropped travel through the structure rather than the air. A microphone can't judge those.

/// A-weighting (IEC 61672): how much each pitch counts towards loudness as people hear it. Very low and very high
/// sounds count for less. A cascade of first-order sections made from the analogue filter by the bilinear transform,
/// so it works at whatever rate the microphone runs.
public struct AWeighting: Sendable {
    /// One first-order section: y[n] = b0·x[n] + b1·x[n-1] − a1·y[n-1].
    struct Section: Sendable {
        var b0: Double, b1: Double, a1: Double
        var x1 = 0.0, y1 = 0.0

        /// s / (s + a): lets high sounds through.
        static func highPass(_ a: Double, k: Double) -> Section {
            Section(b0: k / (k + a), b1: -k / (k + a), a1: (a - k) / (k + a))
        }
        /// 1 / (s + a): lets low sounds through.
        static func lowPass(_ a: Double, k: Double) -> Section {
            Section(b0: 1 / (k + a), b1: 1 / (k + a), a1: (a - k) / (k + a))
        }

        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 - a1 * y1
            x1 = x; y1 = y
            return y
        }

        /// The size of this section's response at `w` radians per sample.
        func magnitude(_ w: Double) -> Double {
            // (b0 + b1·e^-jw) / (1 + a1·e^-jw)
            let c = cos(w), s = sin(w)
            let nr = b0 + b1 * c, ni = -b1 * s
            let dr = 1 + a1 * c, di = -a1 * s
            return (nr * nr + ni * ni).squareRoot() / (dr * dr + di * di).squareRoot()
        }
    }

    public let sampleRate: Double
    var sections: [Section]
    var gain: Double = 1

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        let k = 2 * sampleRate
        func w(_ f: Double) -> Double { 2 * Double.pi * f }
        // The standard's corner frequencies.
        let f1 = w(20.598997), f2 = w(107.65265), f3 = w(737.86223), f4 = w(12194.217)
        sections = [
            .highPass(f1, k: k), .highPass(f1, k: k), .highPass(f2, k: k), .highPass(f3, k: k),
            .lowPass(f4, k: k), .lowPass(f4, k: k),
        ]
        // Scaled so 1 kHz passes unchanged, as the standard says.
        gain = 1 / rawMagnitude(at: 1000)
    }

    private func rawMagnitude(at frequency: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        return sections.reduce(1) { $0 * $1.magnitude(w) }
    }

    /// How many decibels a pure tone at `frequency` gains (or, mostly, loses) going through the filter.
    public func response(at frequency: Double) -> Double {
        20 * log10(max(1e-12, gain * rawMagnitude(at: frequency)))
    }

    public mutating func run(_ x: Double) -> Double {
        var y = x * gain
        for i in sections.indices { y = sections[i].run(y) }
        return y
    }

    /// Filters a block of samples, carrying on from the last block.
    public mutating func run(_ samples: [Float]) -> [Float] {
        samples.map { Float(run(Double($0))) }
    }
}

public enum NoiseLevel {
    /// A microphone's raw reading turned into decibels. `meanSquare` is the average of the squared samples (full
    /// scale is 1); `calibration` is what full scale is in dB, which depends on the device (see `NoiseLimits`).
    public static func decibels(meanSquare: Double, calibration: Double) -> Double {
        guard meanSquare > 0 else { return 0 }
        return max(0, 10 * log10(meanSquare) + calibration)
    }

    /// The level that carries the same energy as all of these together (Leq): loud moments count for more than
    /// a straight average would give them, as they do to the ear.
    public static func average(_ levels: [Double]) -> Double? {
        guard !levels.isEmpty else { return nil }
        let energy = levels.reduce(0) { $0 + pow(10, $1 / 10) } / Double(levels.count)
        return 10 * log10(energy)
    }

    /// Mostly bass, so it carries through a floor more than its A-weighted level suggests: the unweighted level
    /// is well above the A-weighted one (music and films with a lot of low end; ordinary talking is 3 to 6 dB).
    public static func isBassHeavy(aWeighted: Double, unweighted: Double) -> Bool {
        unweighted - aWeighted >= 10
    }

    /// Something to compare a level with, so the number means something.
    public static func like(_ db: Double) -> String {
        switch db {
        case ..<30: return "Silent room"
        case ..<40: return "Quiet room"
        case ..<50: return "Fridge hum, quiet chat"
        case ..<60: return "Normal talking"
        case ..<67: return "TV at a normal volume"
        case ..<75: return "Loud TV, raised voices"
        case ..<85: return "Loud music"
        case ..<95: return "Party, shouting"
        default: return "Very loud: bad for your ears"
        }
    }
}

/// When the people downstairs are likely to hear you, and what to do about it. Kept in the tile's options, so they
/// sync with the household; how the device's microphone reads (`calibration`) is per device and kept on the device.
public struct NoiseLimits: Hashable, Sendable {
    /// Above this (dB(A), averaged over `seconds`) downstairs will probably hear it, 07:00 to 23:00.
    public var day: Double
    /// The same at night, when it's quieter downstairs and people are asleep.
    public var night: Double
    /// Minutes after midnight that night starts and ends (23:00 and 07:00, as the Noise Act and BS 8233 use).
    public var nightStarts: Int
    public var nightEnds: Int
    /// How long it has to stay loud before Plate says so, so a dropped pan or a laugh doesn't set it off.
    public var seconds: Double
    /// At least this long between alerts.
    public var quietMinutes: Double
    /// Whether to alert at all, or just show the level.
    public var alerts: Bool

    public static let standard = NoiseLimits(day: 70, night: 60, nightStarts: 23 * 60, nightEnds: 7 * 60,
                                             seconds: 10, quietMinutes: 10, alerts: true)
    /// The "might hear it" band starts this far below the limit.
    public static let warningBand = 8.0
    /// Bass travels through floors more easily, so mostly-bass sound counts this much louder.
    public static let bassPenalty = 5.0
    /// What full scale on the microphone is, in dB SPL, before anyone calibrates: about right for recent iPhones
    /// and iPads in measurement mode, but only to within several dB, hence the calibration setting.
    public static let defaultCalibration = 120.0

    public init(day: Double, night: Double, nightStarts: Int, nightEnds: Int, seconds: Double, quietMinutes: Double, alerts: Bool) {
        self.day = day; self.night = night; self.nightStarts = nightStarts; self.nightEnds = nightEnds
        self.seconds = seconds; self.quietMinutes = quietMinutes; self.alerts = alerts
    }

    /// Read from a tile's options; anything missing or nonsense takes the standard value.
    public init(options: [String: String]) {
        let s = NoiseLimits.standard
        func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            guard let v = options[key].flatMap(Double.init), v.isFinite else { return fallback }
            return min(range.upperBound, max(range.lowerBound, v))
        }
        day = number("day", s.day, 40...100)
        night = number("night", s.night, 30...100)
        nightStarts = Int(number("nightFrom", Double(s.nightStarts), 0...1439))
        nightEnds = Int(number("nightTo", Double(s.nightEnds), 0...1439))
        seconds = number("seconds", s.seconds, 1...120)
        quietMinutes = number("gap", s.quietMinutes, 1...240)
        alerts = options["alerts"] != "0"
    }

    /// Writes the settings back into a tile's options, leaving its other options alone.
    public func write(into options: inout [String: String]) {
        func text(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
        options["day"] = text(day)
        options["night"] = text(night)
        options["nightFrom"] = String(nightStarts)
        options["nightTo"] = String(nightEnds)
        options["seconds"] = text(seconds)
        options["gap"] = text(quietMinutes)
        options["alerts"] = alerts ? nil : "0"
    }

    public func isNight(_ date: Date, calendar: Calendar = .plate) -> Bool {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if nightStarts == nightEnds { return false }
        // Usually wraps past midnight (23:00 to 07:00); a night that doesn't (01:00 to 06:00) works too.
        return nightStarts > nightEnds ? (m >= nightStarts || m < nightEnds) : (m >= nightStarts && m < nightEnds)
    }

    /// The limit right now, lowered when the sound is mostly bass.
    public func limit(at date: Date, bass: Bool = false, calendar: Calendar = .plate) -> Double {
        (isNight(date, calendar: calendar) ? night : day) - (bass ? Self.bassPenalty : 0)
    }

    /// "23:00", for the settings and the explanation.
    public static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d", (minutes / 60) % 24, minutes % 60)
    }
}

/// How a level compares with the limit.
public enum NoiseVerdict: String, Hashable, Sendable {
    case fine, mightHear, willHear

    public static func of(_ level: Double, limit: Double) -> NoiseVerdict {
        if level >= limit { return .willHear }
        if level >= limit - NoiseLimits.warningBand { return .mightHear }
        return .fine
    }

    public var title: String {
        switch self {
        case .fine: return "Fine for downstairs"
        case .mightHear: return "Downstairs might hear this"
        case .willHear: return "Downstairs will probably hear this"
        }
    }

    public var symbol: String {
        switch self {
        case .fine: return "checkmark.circle.fill"
        case .mightHear: return "exclamationmark.circle.fill"
        case .willHear: return "speaker.wave.3.fill"
        }
    }
}

/// What Plate tells you when it's been too loud for long enough.
public struct NoiseAlert: Hashable, Sendable {
    public var level: Double
    public var limit: Double
    public var night: Bool
    public var bass: Bool
    public var at: Date

    public var title: String { night ? "Too loud for this time of night" : "Downstairs can probably hear you" }

    public var message: String {
        var s = "It's been about \(Int(level.rounded())) dB for a while, over the \(Int(limit.rounded())) dB limit"
        s += night ? " for the night." : "."
        s += bass ? " It's mostly bass, which carries through the floor: try turning the bass down." : " Try turning it down a little."
        return s
    }
}

/// Keeps the last few minutes of readings and decides when to alert. Readings come in several times a second.
public struct NoiseWatch: Sendable {
    public struct Reading: Hashable, Sendable {
        public var at: Date
        public var level: Double
        public var bass: Bool
    }

    /// One point a second for the last `historySeconds`, for the graph.
    public private(set) var history: [Reading] = []
    public private(set) var lastAlert: Date?
    /// The readings in the averaging window.
    private var window: [Reading] = []
    /// Readings for the second being built up into `history`.
    private var pending: [Reading] = []
    public var historySeconds: Double = 300

    public init() {}

    /// The level over the averaging window (Leq), if there's anything in it.
    public var average: Double? { NoiseLevel.average(window.map(\.level)) }
    /// Mostly bass over the window.
    public var bass: Bool { !window.isEmpty && window.filter(\.bass).count * 2 > window.count }
    /// The loudest second in the history.
    public var peak: Double? { history.map(\.level).max() }

    /// Starts again, as when the microphone is switched off and on.
    public mutating func reset() {
        window = []; pending = []; history = []
    }

    /// Adds a reading and says whether to alert now.
    @discardableResult
    public mutating func add(_ level: Double, bass: Bool = false, at now: Date, limits: NoiseLimits,
                             calendar: Calendar = .plate) -> NoiseAlert? {
        let r = Reading(at: now, level: level, bass: bass)
        window.append(r)
        window.removeAll { now.timeIntervalSince($0.at) > limits.seconds }

        if let first = pending.first, now.timeIntervalSince(first.at) >= 1 {
            history.append(Reading(at: first.at, level: NoiseLevel.average(pending.map(\.level)) ?? first.level,
                                   bass: pending.filter(\.bass).count * 2 > pending.count))
            pending = []
        }
        pending.append(r)
        history.removeAll { now.timeIntervalSince($0.at) > historySeconds }

        guard limits.alerts, let avg = average,
              // Only once the whole window has been heard: a few loud readings just after starting don't count.
              let oldest = window.first, now.timeIntervalSince(oldest.at) >= limits.seconds * 0.9
        else { return nil }
        let bassy = self.bass
        let limit = limits.limit(at: now, bass: bassy, calendar: calendar)
        // Loud for most of the window, not one bang: a dropped pan is loud enough to lift the average on its own.
        let loud = window.filter { $0.level >= limit - 5 }.count
        guard avg >= limit, loud * 2 >= window.count else { return nil }
        if let last = lastAlert, now.timeIntervalSince(last) < limits.quietMinutes * 60 { return nil }
        lastAlert = now
        return NoiseAlert(level: avg, limit: limit, night: limits.isNight(now, calendar: calendar), bass: bassy, at: now)
    }
}

extension NoiseLimits {
    /// The few lines under the meter explaining where the limits come from.
    public var explanation: String {
        """
        Plate warns when it's been over \(Int(day)) dB for \(Int(seconds)) seconds by day, or over \(Int(night)) dB \
        from \(Self.clock(nightStarts)) to \(Self.clock(nightEnds)), and \(Int(Self.bassPenalty)) dB sooner when the \
        sound is mostly bass. A floor between flats cuts sound by about 45 dB if it meets today's building rules \
        (often less in older conversions, and less for bass), and a quiet flat downstairs is about 30 to 35 dB by \
        day and 25 to 30 at night, so that's around when they start to hear you. Footsteps travel through the \
        floor itself, which a microphone can't judge. A phone's microphone is only accurate to a few dB: compare it \
        with another meter (the Apple Watch Noise app, say) and set the calibration if it's out.
        """
    }
}
