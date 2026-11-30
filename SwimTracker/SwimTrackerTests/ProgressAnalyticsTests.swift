import XCTest
@testable import SwimTracker

final class ProgressAnalyticsTests: XCTestCase {
    private let cal = SeasonCalendar.calendar
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }

    private var profile: AthleteProfile {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 29)
        p.eventDate = date(2027, 9, 25)
        p.goalDate = date(2027, 8, 28)
        p.goalDistance = 3200
        p.currentLongestOverride = 350
        return p
    }
    private var plan: PlanCurve { PlanCurve(profile: profile, phases: SeasonPlanner.generate(profile: profile)) }

    /// Weekly bests for `weeks` weeks starting at the season start, growing by `gain` from `start`.
    private func bests(start: Double, gain: Double, weeks: Int) -> [(week: Date, yards: Double)] {
        (0..<weeks).map { (week: SeasonCalendar.startOfWeek(number: $0, seasonStart: profile.seasonStart), yards: start + gain * Double($0)) }
    }

    func testFasterProgressProjectsEarlierAndIsAhead() {
        let today = date(2027, 1, 31)
        let slow = EnduranceProjection.compute(weeklyBests: bests(start: 350, gain: 30, weeks: 9), plan: plan, profile: profile, today: today)
        let fast = EnduranceProjection.compute(weeklyBests: bests(start: 350, gain: 90, weeks: 9), plan: plan, profile: profile, today: today)
        XCTAssertNotNil(slow.projectedGoalDate)
        XCTAssertNotNil(fast.projectedGoalDate)
        XCTAssertLessThan(fast.projectedGoalDate!, slow.projectedGoalDate!)
        XCTAssertGreaterThan(fast.weeksVersusGoalDate!, slow.weeksVersusGoalDate!)
        XCTAssertEqual(fast.status, .ahead)
        XCTAssertGreaterThan(fast.adaptiveLine(from: today, to: profile.goalDate, goal: 3200).last!.yards,
                             slow.adaptiveLine(from: today, to: profile.goalDate, goal: 3200).last!.yards - 1)
    }

    func testSlowerProgressIsBehindAndLater() {
        let today = date(2027, 3, 28)
        let p = EnduranceProjection.compute(weeklyBests: bests(start: 350, gain: 10, weeks: 17), plan: plan, profile: profile, today: today)
        XCTAssertEqual(p.status, .behind)
        XCTAssertLessThan(p.weeksVersusGoalDate ?? 0, 0)
        XCTAssertTrue(p.summary(goal: 3200).contains("after your goal date"))
    }

    func testNoDataSingleSwimAndDecline() {
        let today = date(2026, 12, 10)
        let none = EnduranceProjection.compute(weeklyBests: [], plan: plan, profile: profile, today: today)
        XCTAssertEqual(none.status, .noData)
        XCTAssertNil(none.projectedGoalDate)

        let single = EnduranceProjection.compute(weeklyBests: [(profile.seasonStart, 300)], plan: plan, profile: profile, today: today)
        XCTAssertEqual(single.currentLevel, 300)
        XCTAssertNil(single.weeklyGain)
        XCTAssertNil(single.projectedGoalDate)

        let declining = EnduranceProjection.compute(weeklyBests: bests(start: 600, gain: -50, weeks: 5), plan: plan, profile: profile, today: date(2027, 1, 3))
        XCTAssertNil(declining.weeklyGain, "a falling trend must not project forever")
        XCTAssertNil(declining.projectedGoalDate)
        XCTAssertFalse(declining.adaptiveLine(from: today, to: profile.goalDate, goal: 3200).isEmpty)
    }

    func testLongGapUsesLastWeeksWithSwimsAndNeverProjectsIntoThePast() {
        let early = bests(start: 350, gain: 50, weeks: 4)
        let today = date(2027, 4, 1)
        let p = EnduranceProjection.compute(weeklyBests: early, plan: plan, profile: profile, today: today)
        if let d = p.projectedGoalDate { XCTAssertGreaterThanOrEqual(d, cal.startOfDay(for: today)) }
        XCTAssertEqual(p.status, .behind)
    }

    func testOneOutlierDoesNotDominateTheLevel() {
        var b = bests(start: 400, gain: 0, weeks: 5)
        b[2].yards = 1500
        let p = EnduranceProjection.compute(weeklyBests: b, plan: plan, profile: profile, today: date(2027, 1, 3))
        XCTAssertLessThan(p.currentLevel!, 800)
    }

    func testPlanCurveGoesThroughMilestones() {
        XCTAssertEqual(plan.value(at: profile.seasonStart), 350, accuracy: 0.1)
        XCTAssertEqual(plan.value(at: date(2028, 1, 1)), 3200, accuracy: 0.1)
        let base = SeasonPlanner.generate(profile: profile).first { $0.kind == .base }!
        XCTAssertEqual(plan.value(at: base.endDate), 1760, accuracy: 1)
    }

    func testTrendTileDelta() {
        let t = TrendTile.make(weekly: [300, 320, nil, 340, 400])
        XCTAssertEqual(t.current, 400)
        XCTAssertEqual(t.previousAverage!, 320, accuracy: 0.01)
        XCTAssertEqual(t.delta!, 80, accuracy: 0.01)
        XCTAssertNil(TrendTile.make(weekly: []).current)
    }

    func testPersonalRecords() {
        let swims = [
            PersonalRecords.Swim(date: date(2026, 12, 1), distance: 1000, minutes: 30, longest: 400, setPaces: [(400, 560)]),
            PersonalRecords.Swim(date: date(2026, 12, 8), distance: 1500, minutes: 40, longest: 1000, setPaces: [(1000, 1300), (100, 110)])
        ]
        let records = PersonalRecords.compute(swims: swims, weeks: [])
        XCTAssertEqual(records.first { $0.title == "Longest continuous" }?.value, "1,000 yd")
        XCTAssertEqual(records.first { $0.title == "Fastest 100 pace" }?.value, "1:50 /100yd")
        XCTAssertEqual(records.first { $0.title == "Fastest 1,000 pace" }?.value, "2:10 /100yd")
    }
}

final class WeekPlannerTests: XCTestCase {
    private let cal = Calendar.current
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 9))! }

    private func metrics(_ p: AthleteProfile, sessions: [SessionPoint] = [], today: Date) -> TrainingMetrics {
        TrainingMetrics.compute(sessions: sessions, workouts: [], profile: p, today: today)
    }

    func testReturningWeekUsesSwimDaysAndShortLongSwim() {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 29)
        let today = date(2026, 11, 29) // Sunday
        let plan = WeekPlanner.plan(profile: p, phase: .rebuild, metrics: metrics(p, today: today), currentLevel: nil, today: today)
        XCTAssertEqual(plan.count, 3)
        let weekdays = plan.map { cal.component(.weekday, from: $0.date) }
        XCTAssertEqual(weekdays, [2, 4, 7]) // Mon, Wed, Sat
        let long = plan.first { $0.kind == .long }!
        XCTAssertEqual(cal.component(.weekday, from: long.date), 7)
        XCTAssertEqual(long.sets.first { $0.type == "Main" }!.distance, 350) // week one = the stated level
        XCTAssertTrue(plan.allSatisfy { $0.totalDistance % 25 == 0 && $0.totalDistance > 0 && !$0.shortVersion.isEmpty })
        XCTAssertTrue(plan.contains { $0.kind == .technique })
    }

    func testNoLongSwimTheDayAfterHeavyLegs() {
        var p = AthleteProfile.default
        p.preferredSwimDays = [2, 4, 7]
        p.heavyLegDays = [6] // Friday legs -> Saturday is off-limits for the long swim
        XCTAssertEqual(WeekPlanner.longSwimDay(days: WeekPlanner.swimDays(profile: p), profile: p), 4)
    }

    func testNeverPlansInThePastAndFillsMissingDays() {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 29)
        p.preferredSwimDays = [2]
        p.swimDaysPerWeek = 3
        let today = date(2026, 12, 2) // Wednesday
        let plan = WeekPlanner.plan(profile: p, phase: .base, metrics: metrics(p, today: today), currentLevel: 600, today: today)
        XCTAssertTrue(plan.allSatisfy { $0.date >= cal.startOfDay(for: today) })
        XCTAssertEqual(WeekPlanner.swimDays(profile: p).count, 3)
    }

    func testProgressingWeekGrowsLongSwim() {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 1)
        let today = date(2026, 12, 6)
        let swims = (0..<10).map { i in
            SessionPoint(date: cal.date(byAdding: .day, value: -i * 3 - 1, to: today)!, durationMinutes: 30, distance: 1000, longestContinuous: 600, longestContinuousSeconds: 800)
        }
        let m = metrics(p, sessions: swims, today: today)
        let plan = WeekPlanner.plan(profile: p, phase: .base, metrics: m, currentLevel: 600, today: today)
        let long = plan.first { $0.kind == .long }!.sets.first { $0.type == "Main" }!.distance
        XCTAssertGreaterThan(long, 600)
    }
}
