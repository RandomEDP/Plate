import AVFoundation
import Observation
import PlateCore
import SwiftUI
import UIKit
import UserNotifications

/// The noise meter: listens with the device's microphone while there's a noise tile on the dashboard, and warns when
/// it's been loud enough for long enough that the people downstairs will probably hear. The sums (A-weighting,
/// limits, when to alert) are `Noise.swift` in PlateCore. Nothing is recorded or kept: each tenth of a second is turned
/// into one number and thrown away.
@MainActor
@Observable
final class NoiseStore {
    enum Status: Equatable {
        case off, listening, denied
        case failed(String)
    }

    private(set) var status: Status = .off
    /// The latest reading, dB(A).
    private(set) var level: Double = 0
    /// The last few minutes, and when it last alerted.
    private(set) var watch = NoiseWatch()
    /// What the dashboard's noise tile is set to.
    var limits = NoiseLimits.standard
    /// The latest warning, shown across the top of the screen for a few seconds.
    var alert: NoiseAlert?

    /// What full scale on this device's microphone is, in dB. Each model's microphone differs, so it's kept on the
    /// device, not in the household.
    var calibration: Double = UserDefaults.standard.object(forKey: "noiseCalibration") as? Double ?? NoiseLimits.defaultCalibration {
        didSet { UserDefaults.standard.set(calibration, forKey: "noiseCalibration") }
    }
    /// Keep listening with Plate in the background (the orange dot stays on). Per device.
    var inBackground: Bool = UserDefaults.standard.bool(forKey: "noiseInBackground") {
        didSet { UserDefaults.standard.set(inBackground, forKey: "noiseInBackground") }
    }

    private let engine = AVAudioEngine()
    private var running = false

    /// The level right now, smoothed over the averaging window, and whether it's mostly bass.
    var average: Double { watch.average ?? level }
    var bass: Bool { watch.bass }
    var limitNow: Double { limits.limit(at: Date(), bass: bass) }
    var verdict: NoiseVerdict { .of(average, limit: limitNow) }

    func start() async {
        guard !running else { return }
        guard await AVAudioApplication.requestRecordPermission() else { status = .denied; return }
        do {
            let session = AVAudioSession.sharedInstance()
            // Measurement mode turns off the automatic gain and noise reduction, which would otherwise keep the level
            // flat whatever the room is doing. Mixing leaves the Music app and Plate's own sounds playing.
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                status = .failed("There's no microphone to listen with.")
                return
            }
            let tap = Self.makeTap(sampleRate: format.sampleRate) { [weak self] a, z in
                Task { @MainActor in self?.take(aMeanSquare: a, zMeanSquare: z) }
            }
            input.installTap(onBus: 0, bufferSize: 4096, format: format, block: tap)
            engine.prepare()
            try engine.start()
            running = true
            watch.reset()
            status = .listening
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            status = .failed("Couldn't start the microphone: \(error.localizedDescription)")
        }
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        status = .off
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Made outside the main actor, because the microphone calls it on its own thread.
    nonisolated private static func makeTap(sampleRate: Double,
                                            send: @escaping @Sendable (Double, Double) -> Void) -> AVAudioNodeTapBlock {
        let filter = FilterBox(AWeighting(sampleRate: sampleRate))
        return { buffer, _ in
            guard let data = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            guard n > 0 else { return }
            var a = 0.0, z = 0.0
            for i in 0..<n {
                let x = Double(data[i])
                let y = filter.weighting.run(x)
                a += y * y
                z += x * x
            }
            send(a / Double(n), z / Double(n))
        }
    }

    private func take(aMeanSquare: Double, zMeanSquare: Double) {
        guard running else { return }
        let a = NoiseLevel.decibels(meanSquare: aMeanSquare, calibration: calibration)
        let z = NoiseLevel.decibels(meanSquare: zMeanSquare, calibration: calibration)
        level = a
        let bassy = a >= 45 && NoiseLevel.isBassHeavy(aWeighted: a, unweighted: z)
        if let found = watch.add(a, bass: bassy, at: Date(), limits: limits) { raise(found) }
    }

    private func raise(_ found: NoiseAlert) {
        alert = found
        if UIApplication.shared.applicationState == .active {
            Feedback.shared.play(.error)
            Feedback.shared.say(found.title)
        } else {
            let content = UNMutableNotificationContent()
            content.title = found.title
            content.body = found.message
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "noise", content: content, trigger: nil))
        }
    }

    /// Asked once, when alerts are first wanted, so a warning can still come with Plate in the background.
    func askToNotify() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// Sets the calibration so this device reads what another meter says right now.
    func calibrate(to reading: Double) {
        calibration += reading - average
        watch.reset()
    }
}

/// The filter's running state, used only on the microphone's thread.
private final class FilterBox: @unchecked Sendable {
    var weighting: AWeighting
    init(_ w: AWeighting) { weighting = w }
}

/// Keeps the microphone on while there's a noise tile and Plate is open (or in the background, if that's switched on).
struct NoiseKeeper: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(NoiseStore.self) private var noise
    @Environment(\.scenePhase) private var phase

    private var tile: DashboardTile? { model.household.dashboard.tiles.first { $0.kind == .noise } }

    func body(content: Content) -> some View {
        content
            .task(id: Key(tile: tile?.options, phase: phase, background: noise.inBackground)) {
                guard let tile else { noise.stop(); return }
                noise.limits = NoiseLimits(options: tile.options)
                switch phase {
                case .active:
                    await noise.start()
                    if noise.limits.alerts { await noise.askToNotify() }
                case .background where !noise.inBackground:
                    noise.stop()
                default: break
                }
            }
    }

    private struct Key: Equatable {
        var tile: [String: String]?
        var phase: ScenePhase
        var background: Bool
    }
}

/// The warning across the top of the screen.
struct NoiseAlertBanner: ViewModifier {
    @Environment(NoiseStore.self) private var noise

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let a = noise.alert {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "speaker.wave.3.fill").font(.title2).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.title).font(.headline)
                        Text(a.message).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .frame(maxWidth: 520)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(radius: 6, y: 3)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .onTapGesture { withAnimation { noise.alert = nil } }
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: a.at) {
                    try? await Task.sleep(for: .seconds(8))
                    withAnimation { if noise.alert?.at == a.at { noise.alert = nil } }
                }
            }
        }
    }
}

// MARK: The tile

struct NoiseTile: View {
    let tile: DashboardTile
    @Environment(NoiseStore.self) private var noise

    var body: some View {
        let verdict = noise.verdict
        TileCard(lit: verdict == .willHear, litColor: verdict == .willHear ? RGB(0.93, 0.36, 0.25) : nil) {
            VStack(alignment: .leading, spacing: 4) {
                TileHeader(title: tile.name("Noise"), symbol: "waveform")
                Spacer(minLength: 0)
                switch noise.status {
                case .listening:
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(Int(noise.average.rounded()))").font(.system(size: 44, weight: .bold)).monospacedDigit()
                            .contentTransition(.numericText())
                        Text("dB").font(.headline).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        NoiseBar(level: noise.level, limit: noise.limitNow).frame(width: 14)
                    }
                    Label(verdict.title, systemImage: verdict.symbol).font(.subheadline).lineLimit(1).minimumScaleFactor(0.7)
                case .off:
                    Text("Starting the microphone…").font(.subheadline).foregroundStyle(.secondary)
                case .denied:
                    Text("Plate isn't allowed the microphone. Turn it on in Settings → Plate.").font(.subheadline).foregroundStyle(.secondary)
                case .failed(let why):
                    Text(why).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .animation(.easeOut(duration: 0.2), value: Int(noise.average))
        }
    }
}

/// A thin upright bar: how loud now, with a mark at the limit.
struct NoiseBar: View {
    let level: Double
    let limit: Double
    private let floor = 30.0, top = 95.0

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                Capsule().fill(.secondary.opacity(0.25))
                Capsule().fill(NoiseVerdict.of(level, limit: limit).color).frame(height: height(level, g.size.height))
                Rectangle().fill(.primary).frame(height: 2).offset(y: -height(limit, g.size.height))
            }
        }
        .frame(minHeight: 40)
    }

    private func height(_ db: Double, _ h: Double) -> Double { h * min(1, max(0, (db - floor) / (top - floor))) }
}

extension NoiseVerdict {
    var color: Color {
        switch self {
        case .fine: return .green
        case .mightHear: return .orange
        case .willHear: return .red
        }
    }
}

// MARK: Tap for more

struct NoiseDetailView: View {
    @Environment(NoiseStore.self) private var noise

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(Int(noise.average.rounded()))").font(.system(size: 72, weight: .bold)).monospacedDigit()
                            .contentTransition(.numericText())
                        Text("dB").font(.title2).foregroundStyle(.secondary)
                    }
                    Label(noise.verdict.title, systemImage: noise.verdict.symbol)
                        .font(.headline).foregroundStyle(noise.verdict.color)
                    Text(NoiseLevel.like(noise.average)).font(.subheadline).foregroundStyle(.secondary)
                    if noise.bass { Text("Mostly bass: that carries through the floor more.").font(.footnote).foregroundStyle(.orange) }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .animation(.easeOut(duration: 0.2), value: Int(noise.average))
            }
            Section {
                NoiseGraph(history: noise.watch.history, limit: noise.limitNow).frame(height: 140)
                if let peak = noise.watch.peak {
                    LabeledContent("Loudest", value: "\(Int(peak.rounded())) dB")
                }
                LabeledContent(noise.limits.isNight(Date()) ? "Limit tonight" : "Limit now", value: "\(Int(noise.limitNow.rounded())) dB")
                if let last = noise.watch.lastAlert {
                    LabeledContent("Last warning", value: last.formatted(date: .omitted, time: .shortened))
                }
            } header: { Text("Last five minutes") }
            Section("Where the limits come from") {
                Text(noise.limits.explanation).font(.callout)
            }
        }
    }
}

/// One bar a second, coloured by how it compares with the limit, with the limit as a line.
struct NoiseGraph: View {
    let history: [NoiseWatch.Reading]
    let limit: Double
    private let floor = 30.0, top = 95.0

    var body: some View {
        Canvas { ctx, size in
            func y(_ db: Double) -> Double { size.height * (1 - min(1, max(0, (db - floor) / (top - floor)))) }
            let slots = 300.0
            let w = size.width / slots
            for (i, r) in history.suffix(Int(slots)).enumerated() {
                let x = size.width - Double(min(history.count, Int(slots)) - i) * w
                let rect = CGRect(x: x, y: y(r.level), width: max(1, w - 0.5), height: size.height - y(r.level))
                ctx.fill(Path(rect), with: .color(NoiseVerdict.of(r.level, limit: limit).color.opacity(0.8)))
            }
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y(limit)))
            line.addLine(to: CGPoint(x: size.width, y: y(limit)))
            ctx.stroke(line, with: .color(.primary.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        .overlay(alignment: .topLeading) {
            if history.isEmpty { Text("Listening…").font(.footnote).foregroundStyle(.secondary) }
        }
        .accessibilityLabel("A graph of the last five minutes' noise")
    }
}

// MARK: Settings

/// The noise tile's own settings, in its editor.
struct NoiseSettings: View {
    @Binding var options: [String: String]
    @Environment(NoiseStore.self) private var noise
    @State private var reading = ""

    private var limits: Binding<NoiseLimits> {
        Binding(get: { NoiseLimits(options: options) }, set: { $0.write(into: &options) })
    }

    var body: some View {
        @Bindable var noise = noise
        Section {
            Toggle("Warn me", isOn: limits.alerts)
            Stepper("Day: \(Int(limits.wrappedValue.day)) dB", value: limits.day, in: 40...100, step: 1)
            Stepper("Night: \(Int(limits.wrappedValue.night)) dB", value: limits.night, in: 30...100, step: 1)
            DatePicker("Night starts", selection: time(\.nightStarts), displayedComponents: .hourAndMinute)
            DatePicker("Night ends", selection: time(\.nightEnds), displayedComponents: .hourAndMinute)
            Stepper("Loud for \(Int(limits.wrappedValue.seconds)) seconds", value: limits.seconds, in: 3...120, step: 1)
            Stepper("Then quiet for \(Int(limits.wrappedValue.quietMinutes)) minutes", value: limits.quietMinutes, in: 1...120, step: 1)
            Button("Back to the standard limits") { NoiseLimits.standard.write(into: &options) }
        } header: { Text("When downstairs will hear") } footer: {
            Text("Standard: 70 dB by day and 60 at night (23:00 to 07:00), 5 sooner for bass-heavy sound. Talking is about 60 dB, the TV at a normal volume 60 to 65, loud music 75 and up.")
        }
        Section {
            LabeledContent("Reading now", value: "\(Int(noise.average.rounded())) dB")
            HStack {
                TextField("Another meter says…", text: $reading).keyboardType(.decimalPad)
                Button("Match it") {
                    if let v = Double(reading.replacingOccurrences(of: ",", with: ".")) { noise.calibrate(to: v); reading = "" }
                }
                .disabled(Double(reading.replacingOccurrences(of: ",", with: ".")) == nil || noise.status != .listening)
            }
            Stepper("Adjust: \(noise.calibration - NoiseLimits.defaultCalibration >= 0 ? "+" : "")\(Int((noise.calibration - NoiseLimits.defaultCalibration).rounded())) dB",
                    value: $noise.calibration, in: 80...160, step: 1)
            Toggle("Keep listening in the background", isOn: $noise.inBackground)
        } header: { Text("This device's microphone") } footer: {
            Text("Phone and iPad microphones aren't made for measuring, so the reading can be a few dB out. Hold this device next to another sound meter (the Apple Watch Noise app, say) with music playing, type what it says and tap Match it. A quiet room at night should read about 30. In the background the microphone's orange dot stays on.")
        }
    }

    private func time(_ key: WritableKeyPath<NoiseLimits, Int>) -> Binding<Date> {
        Binding(
            get: {
                let m = limits.wrappedValue[keyPath: key]
                return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
            },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                limits.wrappedValue[keyPath: key] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            })
    }
}
