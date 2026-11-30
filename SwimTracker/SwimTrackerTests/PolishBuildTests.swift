import XCTest
@testable import SwimTracker

final class HeartRateInsightsTests: XCTestCase {
    private func lap(_ hr: Int?, _ secs: Double = 30) -> LapData { LapData(distance: 25, duration: secs, pace: secs / 60 * 4, heartRate: hr) }
    private func data(_ laps: [LapData], avg: Int? = 140, samples: Int? = nil) -> WorkoutDetailedData {
        let set = SwimSet(laps: laps, restAfter: 0, totalDistance: Double(laps.count) * 25, totalDuration: laps.reduce(0) { $0 + $1.duration },
                          strokeType: "Freestyle", averageHeartRate: avg)
        return WorkoutDetailedData(sets: [set], totalDistance: set.totalDistance, totalDuration: set.totalDuration,
                                   averageHeartRate: avg, maxHeartRate: avg.map { $0 + 15 }, heartRateSampleCount: samples)
    }

    func testReliableWhenMostLengthsHaveReadings() {
        let s = HeartRateSummary.from(data([lap(130), lap(135), lap(140), lap(150), lap(nil)]))!
        XCTAssertTrue(s.isReliable)
        XCTAssertNil(s.caveat)
        XCTAssertEqual(s.lapsWithReading, 4)
        XCTAssertEqual(s.zoneMinutes["Aerobic"]!, 1.5, accuracy: 0.001)   // 3 laps × 30 s
        XCTAssertEqual(s.zoneMinutes["Threshold"]!, 0.5, accuracy: 0.001)
    }

    func testPatchyReadingsAreFlagged() {
        let s = HeartRateSummary.from(data([lap(130), lap(nil), lap(nil), lap(nil), lap(nil), lap(140)]))!
        XCTAssertFalse(s.isReliable)
        XCTAssertTrue(s.caveat!.contains("2 of 6 lengths"))
    }

    func testNoHeartRateGivesNil() {
        XCTAssertNil(HeartRateSummary.from(data([lap(nil)], avg: nil)))
    }

    func testWholeSwimAverageNeedsSamples() {
        XCTAssertFalse(HeartRateSummary.from(data([lap(nil)], samples: 3))!.isReliable)
        XCTAssertTrue(HeartRateSummary.from(data([lap(nil)], samples: 40))!.isReliable)
    }

    func testOldDataWithoutSampleCountStillDecodes() throws {
        let json = #"{"sets":[],"totalDistance":100,"totalDuration":120,"averageHeartRate":140}"#
        let d = try JSONDecoder().decode(WorkoutDetailedData.self, from: Data(json.utf8))
        XCTAssertNil(d.heartRateSampleCount)
        XCTAssertEqual(d.averageHeartRate, 140)
    }

    func testTrendSamePaceLowerHeartRate() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func swim(daysAgo: Int, hr: Int) -> ChartSwim {
            ChartSwim(id: daysAgo, date: now.addingTimeInterval(Double(-daysAgo) * 86_400), distance: 1000, minutes: 25, longest: 400,
                      longestMinutes: nil, longestPace: nil, setPacesWithHR: [(2.0, hr), (2.01, hr + 1)],
                      reasons: [], isOpenWater: false, waterTempF: nil)
        }
        let swims = [swim(daysAgo: 40, hr: 150), swim(daysAgo: 35, hr: 152), swim(daysAgo: 10, hr: 144), swim(daysAgo: 5, hr: 145)]
        let t = HeartRateInsights.trend(swims: swims, now: now)!
        XCTAssertEqual(t.delta, -7) // medians 145 vs 152
        XCTAssertTrue(HeartRateInsights.takeaway(t).contains("7 bpm lower"))
        XCTAssertNil(HeartRateInsights.trend(swims: Array(swims.prefix(2)), now: now))
    }
}

final class BestEffortsTests: XCTestCase {
    typealias Lap = BestEfforts.Lap

    func testFastest100UsesConsecutiveLengths() {
        let laps = [Lap(distance: 25, seconds: 32), Lap(distance: 25, seconds: 30), Lap(distance: 25, seconds: 30),
                    Lap(distance: 25, seconds: 31), Lap(distance: 25, seconds: 33)]
        XCTAssertEqual(BestEfforts.bestPace(sets: [laps], over: 100)!, 123, accuracy: 0.01) // 32+30+30+31
    }

    func testGlitchLengthIsIgnored() {
        // One "length" recorded in 9 s (a missed turn split) must not make a 1:14 fastest 100.
        var laps = Array(repeating: Lap(distance: 25, seconds: 31), count: 8)
        laps[3] = Lap(distance: 25, seconds: 9)
        let best = BestEfforts.bestPace(sets: [laps], over: 100)!
        XCTAssertEqual(best, 124, accuracy: 0.01)
    }

    func testMetreLengthInYardSwimIsIgnored() {
        var laps = Array(repeating: Lap(distance: 25, seconds: 30), count: 8)
        laps[2] = Lap(distance: 54.7, seconds: 30) // a 50 m length (54.7 yd) in a 25 yd swim
        let best = BestEfforts.bestPace(sets: [laps], over: 100)!
        XCTAssertEqual(best, 120, accuracy: 0.01)
    }

    func testRestBreaksTheEffort() {
        let a = Array(repeating: Lap(distance: 25, seconds: 30), count: 20)
        XCTAssertNil(BestEfforts.bestPace(sets: [a, a], over: 1000), "two 500s are not a 1,000")
        XCTAssertEqual(BestEfforts.bestPace(sets: [a, a], over: 500)!, 120, accuracy: 0.01)
    }

    func testImplausiblyFastIsRejected() {
        XCTAssertNil(BestEfforts.bestPace(sets: [[Lap(distance: 100, seconds: 50)]], over: 100))
    }

    func testComparisonMarkers() {
        var p = AthleteProfile.default
        let now = Date()
        p.trainingStartDate = Calendar.current.date(byAdding: .day, value: -60, to: now)!
        let laps = { (s: Double) in Array(repeating: Lap(distance: 25, seconds: s), count: 8) }
        let swims = [
            RecordsComparison.Swim(date: now.addingTimeInterval(-200 * 86_400), distance: 2000, minutes: 50, longest: 2000, sets: [laps(28)]),
            RecordsComparison.Swim(date: now.addingTimeInterval(-40 * 86_400), distance: 1000, minutes: 30, longest: 800, sets: [laps(30)]),
            RecordsComparison.Swim(date: now.addingTimeInterval(-5 * 86_400), distance: 1000, minutes: 30, longest: 600, sets: [laps(31)]),
        ]
        let c = RecordsComparison.compute(swims: swims, profile: p, now: now)
        let longest = c.records.first { $0.title == "Longest continuous" }!
        XCTAssertEqual(longest.cells.map(\.value), [600, 800, 2000])
        XCTAssertEqual(longest.cells[1].marker, nil, "40% of best is not worth a marker")
        let fast = c.records.first { $0.title.hasPrefix("Fastest 100") }!
        XCTAssertEqual(fast.cells[2].value!, 112, accuracy: 0.01)
        XCTAssertEqual(fast.cells[0].marker, "90% of best")
        let mile = c.records.first { $0.title.hasPrefix("Fastest 1,000") }!
        XCTAssertNil(mile.cells[0].value)
        XCTAssertEqual(mile.cells[0].text, "–")
        XCTAssertEqual(c.totals.first { $0.title == "Swims" }!.cells.map(\.value), [1, 2, 3])
    }
}

final class MonthlyProgressTests: XCTestCase {
    private let cal = Calendar.current
    private func d(_ y: Int, _ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: 9))! }

    func testCumulativeAndComparison() {
        let swims = [
            MonthlyProgress.Swim(date: d(2026, 10, 2), yards: 1000, longest: 400),
            MonthlyProgress.Swim(date: d(2026, 10, 20), yards: 1500, longest: 600),
            MonthlyProgress.Swim(date: d(2026, 11, 3), yards: 1200, longest: 500),
            MonthlyProgress.Swim(date: d(2026, 11, 9), yards: 800, longest: 700),
        ]
        let months = MonthlyProgress.months(swims, monthsBack: 1, now: d(2026, 11, 10))
        XCTAssertEqual(months.count, 2)
        let nov = months[1]
        XCTAssertTrue(nov.isCurrent)
        XCTAssertEqual(nov.daysElapsed, 10)
        XCTAssertEqual(nov.yards, 2000)
        XCTAssertEqual(nov.yards(through: 5), 1200)
        let c = MonthlyProgress.compare(nov, previous: months[0], swims: swims)
        XCTAssertEqual(c.previousYards, 1000, "October days 1–10")
        XCTAssertEqual(c.longest, 700)
        XCTAssertEqual(c.previousLongest, 400)
        XCTAssertEqual(c.toBeat, 500)
        XCTAssertEqual(c.daysLeft, 20)
    }

    func testGridLevelsAndFutureDays() {
        XCTAssertEqual([0, 500, 1000, 1499, 1500, 2000, 4000].map { SwimGrid.level($0) }, [0, 1, 2, 2, 3, 4, 4])
        let now = d(2026, 11, 10) // a Tuesday
        let swims = [MonthlyProgress.Swim(date: d(2026, 11, 9), yards: 1800, longest: 600, minutes: 40),
                     MonthlyProgress.Swim(date: d(2026, 11, 8), yards: 900, longest: 600, minutes: 30)]
        let weeks = SwimGrid.weeks(swims, keptRule: { $0.count >= 2 }, now: now)
        XCTAssertEqual(weeks.count, 53)
        let last = weeks.last!
        XCTAssertTrue(last.kept)
        XCTAssertEqual(last.cells.filter(\.isFuture).count, 4) // Wed–Sat
        XCTAssertEqual(last.cells.first { cal.isDate($0.date, inSameDayAs: d(2026, 11, 9)) }?.level, 3)
        XCTAssertTrue(SwimGrid.summary(weeks).contains("swam on 2 days"))
    }
}

final class AppearanceTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "appearance-test-\(UUID())"
        return UserDefaults(suiteName: name)!
    }

    func testDefaultsToDark() {
        let d = defaults()
        AppAppearance.migrate(d)
        XCTAssertEqual(d.string(forKey: AppAppearance.key), "dark")
    }

    func testKeepsOldLightChoice() {
        let d = defaults()
        d.set(false, forKey: "isDarkMode")
        AppAppearance.migrate(d)
        XCTAssertEqual(d.string(forKey: AppAppearance.key), "light")
    }

    func testKeepsOldDarkChoiceAndNewChoiceWins() {
        let d = defaults()
        d.set(true, forKey: "isDarkMode")
        AppAppearance.migrate(d)
        XCTAssertEqual(d.string(forKey: AppAppearance.key), "dark")
        d.set("system", forKey: AppAppearance.key)
        AppAppearance.migrate(d)
        XCTAssertEqual(d.string(forKey: AppAppearance.key), "system")
    }
}

final class StartingLevelTests: XCTestCase {
    private let cal = Calendar.current
    private func d(_ y: Int, _ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: 9))! }

    private func longSwims(profile p: AthleteProfile, sessions: [SessionPoint], level: Double?, today: Date) -> [Int] {
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: p, today: today)
        return WeekPlanner.plan(profile: p, phase: .rebuild, metrics: m, currentLevel: level, today: today)
            .filter { $0.kind == .long }.map { $0.sets.reduce(0) { $0 + $1.reps * $1.distance } }
    }

    /// VJ-like history: 2,000 yd best in May, about 550 yd in September, nothing since; estimate 350 → week one long swim about 350.
    func testOldBestDoesNotInflateStatedLevel() {
        var p = AthleteProfile.default
        p.currentLongestOverride = 350
        let today = d(2026, 11, 30)
        p.trainingStartDate = today
        let history = [SessionPoint(date: d(2026, 5, 2), durationMinutes: 60, distance: 2400, longestContinuous: 2000, longestContinuousSeconds: 2700),
                       SessionPoint(date: d(2026, 9, 12), durationMinutes: 25, distance: 900, longestContinuous: 550, longestContinuousSeconds: 700)]
        let long = longSwims(profile: p, sessions: history, level: 2000, today: today)
        XCTAssertEqual(long.count, 1)
        let main = long[0]
        XCTAssertGreaterThanOrEqual(main, 325)
        XCTAssertLessThanOrEqual(main, 375 + 300, "main 350 plus warm-up and cool-down at most")
    }

    func testRecentSwimUsesMeasuredLevel() {
        var p = AthleteProfile.default
        p.currentLongestOverride = 350
        let today = d(2026, 11, 30)
        p.trainingStartDate = d(2026, 11, 1)
        let recent = [SessionPoint(date: d(2026, 11, 21), durationMinutes: 30, distance: 1200, longestContinuous: 600, longestContinuousSeconds: 780),
                      SessionPoint(date: d(2026, 11, 25), durationMinutes: 30, distance: 1200, longestContinuous: 600, longestContinuousSeconds: 780)]
        let m = TrainingMetrics.compute(sessions: recent, workouts: [], profile: p, today: today)
        let plan = WeekPlanner.plan(profile: p, phase: .rebuild, metrics: m, currentLevel: 600, today: today)
        let longMain = plan.first { $0.kind == .long }?.sets.map(\.distance).max() ?? 0
        XCTAssertGreaterThan(longMain, 350, "a swim in the last 8 weeks beats the stated estimate")
    }
}

final class AboutYouUpgradeTests: XCTestCase {
    func testUneditedOldDefaultIsReplacedEditedKept() throws {
        let d = UserDefaults(suiteName: "about-\(UUID())")!
        var p = AthleteProfile.default
        p.athleteNotes = AthleteProfile.previousDefaultAthleteNotes
        d.set(try JSONEncoder().encode(p), forKey: ProfileStore.storageKey)
        XCTAssertEqual(ProfileStore(defaults: d).profile.athleteNotes, AthleteProfile.defaultAthleteNotes)
        XCTAssertTrue(AthleteProfile.defaultAthleteNotes.contains("2,000 yd"))

        p.athleteNotes = "My own words"
        d.set(try JSONEncoder().encode(p), forKey: ProfileStore.storageKey)
        XCTAssertEqual(ProfileStore(defaults: d).profile.athleteNotes, "My own words")
    }
}
