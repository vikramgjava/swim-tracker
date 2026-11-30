import XCTest
@testable import SwimTracker

final class MilestoneTests: XCTestCase {
    private let cal = Calendar.current
    private func daysAgo(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: .now)! }
    private func swim(_ ago: Int, longest: Double, minutes: Double = 30, ow: Bool = false, temp: Double? = nil, test: Bool = false,
                      distance: Double? = nil, reasons: Set<StopReason> = []) -> MilestoneSwim {
        MilestoneSwim(date: daysAgo(ago), distance: distance ?? longest * 2, minutes: minutes, longest: longest,
                      longestMinutes: longest / 100 * 2.2, isOpenWater: ow, waterTempF: temp, isTimeTrial: test, reasons: reasons)
    }

    func testBadges() {
        let swims = [swim(30, longest: 450), swim(20, longest: 520), swim(10, longest: 1100, test: true), swim(5, longest: 800, ow: true)]
        let b = Badges.compute(swims: swims, weeks: [])
        XCTAssertNotNil(b.first { $0.title == "First 500 yd" }?.earnedOn)
        XCTAssertNotNil(b.first { $0.title == "First 1,000 yd" }?.earnedOn)
        XCTAssertNil(b.first { $0.title == "First mile" }?.earnedOn)
        XCTAssertNotNil(b.first { $0.title == "First timed test" }?.earnedOn)
        XCTAssertNotNil(b.first { $0.title == "First open water" }?.earnedOn)
    }

    func testReadiness() {
        var profile = AthleteProfile.default
        profile.qualifyingMinutesPerMile = 40
        let swims = [
            swim(40, longest: 2700, minutes: 70),
            swim(30, longest: 600, minutes: 20, ow: true, temp: 58, distance: 1800),
            swim(20, longest: 600, ow: true, temp: 60),
            swim(10, longest: 1000, minutes: 20, test: true, distance: 1000)
        ]
        let items = RaceReadiness.items(swims: swims, profile: profile, phases: SeasonPlanner.generate(profile: profile))
        XCTAssertTrue(items.first { $0.title.hasPrefix("Race distance") }!.done)
        XCTAssertTrue(items.first { $0.title.hasPrefix("Mile under") }!.done) // 20 min / 1000 yd → ~37.3 min mile
        XCTAssertFalse(items.first { $0.title.contains("open water swims") }!.done)
        XCTAssertTrue(items.first { $0.title.hasPrefix("2 cold") }!.done)
        XCTAssertTrue(items.first { $0.title.hasPrefix("A practice mile") }!.done)
    }

    func testRecapOfLastWeek() {
        let lastWeekStart = cal.date(byAdding: .day, value: -7, to: SeasonCalendar.weekStart(for: .now))!
        let mid = cal.date(byAdding: .day, value: 2, to: lastWeekStart)!
        let swims = [
            MilestoneSwim(date: mid, distance: 1000, minutes: 30, longest: 500, longestMinutes: 11, isOpenWater: false, waterTempF: nil, isTimeTrial: false, reasons: [.breath]),
            MilestoneSwim(date: cal.date(byAdding: .day, value: 1, to: mid)!, distance: 1200, minutes: 35, longest: 550, longestMinutes: 12, isOpenWater: false, waterTempF: nil, isTimeTrial: false, reasons: [.breath, .arms])
        ]
        let r = WeeklyRecap.make(swims: swims, weeks: [], records: [], plannedNextWeek: 3)!
        XCTAssertTrue(r.kept)
        XCTAssertEqual(r.swims, 2)
        XCTAssertEqual(r.yards, 2200)
        XCTAssertEqual(r.longest, 550)
        XCTAssertEqual(r.topStopReason, "Breath")
        XCTAssertTrue(r.headline.hasPrefix("Week kept"))
    }

    func testTestWeekAndVariedFormats() {
        XCTAssertTrue(WeekPlanner.isTestWeek(3))
        XCTAssertFalse(WeekPlanner.isTestWeek(4))
        var p = AthleteProfile.default
        p.trainingStartDate = cal.date(byAdding: .day, value: -21, to: SeasonCalendar.weekStart(for: .now))! // week 3 now
        let today = cal.startOfDay(for: .now)
        let sessions = (1...6).map { SessionPoint(date: cal.date(byAdding: .day, value: -$0 * 3, to: today)!, durationMinutes: 30, distance: 1000, longestContinuous: 600, longestContinuousSeconds: 800) }
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: p, today: today)
        let plan = WeekPlanner.plan(profile: p, phase: .base, metrics: m, currentLevel: 600, today: today)
        XCTAssertTrue(plan.contains { $0.title.hasPrefix("Test: ") } || plan.isEmpty)
    }
}
