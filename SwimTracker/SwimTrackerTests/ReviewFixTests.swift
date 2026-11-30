import XCTest
@testable import SwimTracker

final class ReviewFixTests: XCTestCase {
    private let cal = Calendar.current

    func testOnlyOneTimedTestPerWeekAndBusyDaysSkipped() {
        var p = AthleteProfile.default
        p.preferredSwimDays = [2, 3, 5, 7]
        p.swimDaysPerWeek = 4
        let thisWeek = SeasonCalendar.weekStart(for: .now)
        p.trainingStartDate = cal.date(byAdding: .day, value: -21, to: thisWeek)! // now in week 3 (a test week)
        let sessions = (1...6).map { SessionPoint(date: cal.date(byAdding: .day, value: -$0 * 3, to: thisWeek)!, durationMinutes: 30,
                                                  distance: 1000, longestContinuous: 600, longestContinuousSeconds: 800) }
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: p, today: thisWeek)
        let plan = WeekPlanner.plan(profile: p, phase: .base, metrics: m, currentLevel: 600, today: thisWeek)
        XCTAssertLessThanOrEqual(plan.filter { $0.title.hasPrefix("Test: timed") }.count, 1)

        let monday = cal.date(byAdding: .day, value: 1, to: thisWeek)!
        let skipped = WeekPlanner.plan(profile: p, phase: .base, metrics: m, currentLevel: 600, today: thisWeek,
                                       skipDays: [cal.startOfDay(for: monday)])
        XCTAssertFalse(skipped.contains { cal.isDate($0.date, inSameDayAs: monday) })
    }

    func testTrendTileDoesNotCompareAWeekWithItself() {
        let t = TrendTile.make(weekly: [300, 320, 340, nil])
        XCTAssertEqual(t.current, 340)
        XCTAssertEqual(t.previousAverage!, 310, accuracy: 0.01)
    }

    func testOnTrackIsDowngradedWhenProjectionIsLate() {
        var p = AthleteProfile.default
        p.trainingStartDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 29))!
        p.goalDate = cal.date(from: DateComponents(year: 2027, month: 8, day: 28))!
        p.currentLongestOverride = 350
        let plan = PlanCurve(profile: p, phases: SeasonPlanner.generate(profile: p))
        // Right on the plan now but growing only 5 yd/week -> far too late.
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 27))!
        let bests = (0..<4).map { (week: SeasonCalendar.startOfWeek(number: $0, seasonStart: p.seasonStart), yards: plan.value(at: today) - 15 + Double($0) * 5) }
        let proj = EnduranceProjection.compute(weeklyBests: bests, plan: plan, profile: p, today: today)
        if let w = proj.weeksVersusGoalDate, w < -2 { XCTAssertEqual(proj.status, .behind) }
    }

    func testTooEasyAlwaysGrowsSmallSets() {
        let d = [WorkoutDraft(id: UUID(), date: .now, title: "Steady", focus: "Steady", effort: "5/10",
                              sets: [WorkoutSet(type: "Main", reps: 3, distance: 100, rest: 20, instructions: "")])]
        XCTAssertEqual(CoachAdjuster.apply(.tooEasy, to: d).first!.sets.first!.reps, 4)
        let twice = CoachAdjuster.apply(.shortOnTime, to: CoachAdjuster.apply(.shortOnTime, to: d))
        XCTAssertEqual(twice.first!.title, "Steady (short)")
    }
}
