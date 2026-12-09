import XCTest
@testable import PlateCore

/// The noise meter: A-weighting, levels, limits by day and night, and when it alerts.
final class NoiseTests: XCTestCase {
    private func at(_ h: Int, _ m: Int = 0, _ s: Double = 0) -> Date {
        Calendar.plate.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: h, minute: m))!.addingTimeInterval(s)
    }

    // MARK: A-weighting

    func testAWeightingMatchesTheStandard() {
        // IEC 61672's table, at 48 kHz (what iPhones record at).
        let a = AWeighting(sampleRate: 48_000)
        XCTAssertEqual(a.response(at: 1000), 0, accuracy: 0.01)
        XCTAssertEqual(a.response(at: 50), -30.2, accuracy: 0.5)
        XCTAssertEqual(a.response(at: 100), -19.1, accuracy: 0.5)
        XCTAssertEqual(a.response(at: 250), -8.6, accuracy: 0.3)
        XCTAssertEqual(a.response(at: 500), -3.2, accuracy: 0.2)
        XCTAssertEqual(a.response(at: 2000), 1.2, accuracy: 0.2)
        XCTAssertEqual(a.response(at: 4000), 1.0, accuracy: 0.4)
        // The bilinear transform bends the very top a little; it still falls away.
        XCTAssertEqual(a.response(at: 10_000), -2.5, accuracy: 2.5)
    }

    func testAWeightingWorksAtOtherRates() {
        // iPads and Bluetooth mics can run at 44.1 kHz.
        let a = AWeighting(sampleRate: 44_100)
        XCTAssertEqual(a.response(at: 1000), 0, accuracy: 0.01)
        XCTAssertEqual(a.response(at: 100), -19.1, accuracy: 0.5)
    }

    func testFilteringAToneGivesItsWeightedLevel() {
        // A real signal through the filter loses what the response says.
        func level(_ freq: Double) -> Double {
            var a = AWeighting(sampleRate: 48_000)
            let n = 48_000
            let samples = (0..<n).map { Float(0.5 * sin(2 * Double.pi * freq * Double($0) / 48_000)) }
            let out = a.run(samples).suffix(n / 2)   // after it settles
            let ms = out.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(out.count)
            return NoiseLevel.decibels(meanSquare: ms, calibration: 100)
        }
        let unweighted = NoiseLevel.decibels(meanSquare: 0.125, calibration: 100)
        XCTAssertEqual(level(1000), unweighted, accuracy: 0.1)
        XCTAssertEqual(level(100), unweighted - 19.1, accuracy: 0.6)
    }

    // MARK: Levels

    func testDecibelsFromTheMicrophone() {
        XCTAssertEqual(NoiseLevel.decibels(meanSquare: 1, calibration: 120), 120, accuracy: 0.001)
        XCTAssertEqual(NoiseLevel.decibels(meanSquare: 0.01, calibration: 120), 100, accuracy: 0.001)
        XCTAssertEqual(NoiseLevel.decibels(meanSquare: 0, calibration: 120), 0, "Silence isn't minus infinity")
        XCTAssertEqual(NoiseLevel.decibels(meanSquare: 1e-20, calibration: 120), 0, "Never below zero")
    }

    func testAverageIsByEnergy() {
        // Two equal levels average to themselves; a loud moment pulls the average up more than plain arithmetic would.
        XCTAssertEqual(NoiseLevel.average([60, 60])!, 60, accuracy: 0.001)
        XCTAssertEqual(NoiseLevel.average([60, 80])!, 77, accuracy: 0.1)
        XCTAssertNil(NoiseLevel.average([]))
    }

    func testBassHeavy() {
        XCTAssertTrue(NoiseLevel.isBassHeavy(aWeighted: 62, unweighted: 75))
        XCTAssertFalse(NoiseLevel.isBassHeavy(aWeighted: 62, unweighted: 66), "Talking")
    }

    func testComparisons() {
        XCTAssertEqual(NoiseLevel.like(25), "Silent room")
        XCTAssertEqual(NoiseLevel.like(62), "TV at a normal volume")
        XCTAssertEqual(NoiseLevel.like(80), "Loud music")
        XCTAssertEqual(NoiseLevel.like(120), "Very loud: bad for your ears")
    }

    // MARK: Limits

    func testStandardLimitsByDayAndNight() {
        let l = NoiseLimits.standard
        XCTAssertEqual(l.limit(at: at(14)), 70)
        XCTAssertEqual(l.limit(at: at(22, 59)), 70)
        XCTAssertEqual(l.limit(at: at(23)), 60, "Night starts at 23:00")
        XCTAssertEqual(l.limit(at: at(3)), 60)
        XCTAssertEqual(l.limit(at: at(6, 59)), 60)
        XCTAssertEqual(l.limit(at: at(7)), 70, "and ends at 07:00")
        XCTAssertEqual(l.limit(at: at(14), bass: true), 65, "Bass counts louder")
        XCTAssertEqual(l.limit(at: at(1), bass: true), 55)
    }

    func testANightThatDoesntWrapMidnight() {
        var l = NoiseLimits.standard
        l.nightStarts = 60; l.nightEnds = 6 * 60
        XCTAssertFalse(l.isNight(at(0, 30)))
        XCTAssertTrue(l.isNight(at(2)))
        XCTAssertFalse(l.isNight(at(6)))
        l.nightEnds = 60
        XCTAssertFalse(l.isNight(at(2)), "Same start and end: no night")
    }

    func testLimitsRoundTripThroughTileOptions() {
        var l = NoiseLimits.standard
        l.day = 65; l.night = 52.5; l.nightStarts = 22 * 60 + 30; l.nightEnds = 8 * 60; l.seconds = 20; l.quietMinutes = 5; l.alerts = false
        var options = ["other": "kept"]
        l.write(into: &options)
        XCTAssertEqual(NoiseLimits(options: options), l)
        XCTAssertEqual(options["other"], "kept")
        XCTAssertEqual(options["day"], "65")
    }

    func testMissingOrSillyOptionsFallBack() {
        XCTAssertEqual(NoiseLimits(options: [:]), .standard)
        let odd = NoiseLimits(options: ["day": "loud", "night": "5", "seconds": "9999"])
        XCTAssertEqual(odd.day, 70)
        XCTAssertEqual(odd.night, 30, "Kept to a sensible range")
        XCTAssertEqual(odd.seconds, 120)
    }

    func testVerdict() {
        XCTAssertEqual(NoiseVerdict.of(55, limit: 70), .fine)
        XCTAssertEqual(NoiseVerdict.of(63, limit: 70), .mightHear)
        XCTAssertEqual(NoiseVerdict.of(70, limit: 70), .willHear)
    }

    func testClock() {
        XCTAssertEqual(NoiseLimits.clock(23 * 60), "23:00")
        XCTAssertEqual(NoiseLimits.clock(7 * 60 + 5), "07:05")
    }

    // MARK: Alerts

    /// Ten readings a second for `seconds`, starting at `start`.
    private func feed(_ w: inout NoiseWatch, _ level: Double, from start: Date, seconds: Double, bass: Bool = false,
                      limits: NoiseLimits = .standard) -> [NoiseAlert] {
        var alerts: [NoiseAlert] = []
        for i in 0..<Int(seconds * 10) {
            if let a = w.add(level, bass: bass, at: start.addingTimeInterval(Double(i) / 10), limits: limits) { alerts.append(a) }
        }
        return alerts
    }

    func testStayingLoudAlertsOnce() {
        var w = NoiseWatch()
        let alerts = feed(&w, 75, from: at(20), seconds: 60)
        XCTAssertEqual(alerts.count, 1, "Once, then quiet for ten minutes")
        XCTAssertEqual(alerts[0].level, 75, accuracy: 0.01)
        XCTAssertEqual(alerts[0].limit, 70)
        XCTAssertFalse(alerts[0].night)
        // It waits for the whole ten seconds first.
        XCTAssertGreaterThanOrEqual(alerts[0].at.timeIntervalSince(at(20)), 9)
    }

    func testAlertsAgainAfterTheQuietGap() {
        var w = NoiseWatch()
        XCTAssertEqual(feed(&w, 75, from: at(20), seconds: 20).count, 1)
        XCTAssertEqual(feed(&w, 75, from: at(20, 5), seconds: 20).count, 0, "Five minutes on: still too soon")
        XCTAssertEqual(feed(&w, 75, from: at(20, 11), seconds: 20).count, 1)
    }

    func testABriefBangDoesntAlert() {
        var w = NoiseWatch()
        _ = feed(&w, 45, from: at(20), seconds: 20)
        XCTAssertTrue(feed(&w, 90, from: at(20, 0, 20), seconds: 0.5).isEmpty, "A dropped pan")
        XCTAssertTrue(feed(&w, 45, from: at(20, 0, 20.5), seconds: 10).isEmpty)
    }

    func testQuieterLimitAtNight() {
        var w = NoiseWatch()
        XCTAssertTrue(feed(&w, 64, from: at(21), seconds: 30).isEmpty, "Fine for the evening")
        var n = NoiseWatch()
        let alerts = feed(&n, 64, from: at(23, 30), seconds: 30)
        XCTAssertEqual(alerts.count, 1)
        XCTAssertTrue(alerts[0].night)
        XCTAssertEqual(alerts[0].title, "Too loud for this time of night")
    }

    func testBassAlertsSooner() {
        var w = NoiseWatch()
        XCTAssertTrue(feed(&w, 67, from: at(20), seconds: 30).isEmpty)
        var b = NoiseWatch()
        let alerts = feed(&b, 67, from: at(20), seconds: 30, bass: true)
        XCTAssertEqual(alerts.count, 1)
        XCTAssertTrue(alerts[0].bass)
        XCTAssertTrue(alerts[0].message.contains("bass"))
    }

    func testAlertsCanBeTurnedOff() {
        var l = NoiseLimits.standard
        l.alerts = false
        var w = NoiseWatch()
        XCTAssertTrue(feed(&w, 90, from: at(20), seconds: 30, limits: l).isEmpty)
        XCTAssertEqual(w.average!, 90, accuracy: 0.01, "Still measures")
    }

    func testHistoryKeepsASecondPerPointForFiveMinutes() {
        var w = NoiseWatch()
        _ = feed(&w, 50, from: at(20), seconds: 400)
        XCTAssertEqual(Double(w.history.count), 300, accuracy: 2)
        XCTAssertEqual(w.history.last!.level, 50, accuracy: 0.01)
        XCTAssertEqual(w.peak!, 50, accuracy: 0.01)
        w.reset()
        XCTAssertTrue(w.history.isEmpty)
        XCTAssertNil(w.average)
    }

    func testNoiseTileIsSingleAndTapsForDetails() {
        XCTAssertTrue(TileKind.noise.isSingle)
        XCTAssertEqual(TileTap.action(for: .noise), .details)
        XCTAssertEqual(DashboardTile.defaultSize(for: .noise), .wide)
        XCTAssertEqual(TileKind.noise.symbol, "waveform")
    }

    func testExplanationNamesTheLimits() {
        let text = NoiseLimits.standard.explanation
        XCTAssertTrue(text.contains("70 dB"))
        XCTAssertTrue(text.contains("60 dB"))
        XCTAssertTrue(text.contains("23:00 to 07:00"))
    }
}
