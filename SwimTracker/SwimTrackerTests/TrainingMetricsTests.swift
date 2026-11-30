import XCTest
@testable import SwimTracker

final class TrainingMetricsTests: XCTestCase {
    private let cal = SeasonCalendar.calendar
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }
    private var profile: AthleteProfile {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 29)   // Sunday
        p.minimumWeekSwims = 2
        p.minimumSwimMinutes = 20
        p.currentLongestOverride = 350
        return p
    }
    private func swim(_ d: Date, minutes: Double = 30, longest: Double = 300) -> SessionPoint {
        SessionPoint(date: d, durationMinutes: minutes, distance: longest * 2, longestContinuous: longest, longestContinuousSeconds: longest / 25 * 30)
    }

    func testAdviceRules() {
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 0), .onTrack)
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 1), .repeatLastWeek)
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 2), .stepBack(percent: 20))
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 3), .stepBack(percent: 20))
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 5), .stepBack(percent: 30))
    }

    func testKeptWeekNeedsTwoSwimsOfTwentyMinutes() {
        XCTAssertTrue(TrainingMetrics.weekIsKept(swims: [swim(.now), swim(.now)], profile: profile))
        XCTAssertFalse(TrainingMetrics.weekIsKept(swims: [swim(.now), swim(.now, minutes: 15)], profile: profile))
        XCTAssertFalse(TrainingMetrics.weekIsKept(swims: [swim(.now)], profile: profile))
    }

    func testStreakAndMissedWeeks() {
        // Weeks 0 and 1 kept, week 2 missed, today is in week 3.
        let sessions = [
            swim(date(2026, 11, 30)), swim(date(2026, 12, 2)),
            swim(date(2026, 12, 7), longest: 400), swim(date(2026, 12, 9), longest: 450)
        ]
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: profile, today: date(2026, 12, 21))
        XCTAssertEqual(m.completeWeeks, 3)
        XCTAssertEqual(m.keptWeeksTotal, 2)
        XCTAssertEqual(m.keptStreak, 0)
        XCTAssertEqual(m.consecutiveMissedWeeks, 1)
        XCTAssertEqual(m.advice, .repeatLastWeek)
        XCTAssertEqual(m.suggestedLongSwim, 450)
        XCTAssertEqual(m.currentLongestContinuous, 450)
        XCTAssertTrue(m.currentLongestIsFromLog)
    }

    func testStepBackAfterTwoMissedWeeksRoundsToPoolLength() {
        let sessions = [swim(date(2026, 11, 30), longest: 500), swim(date(2026, 12, 2), longest: 500)]
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: profile, today: date(2026, 12, 21))
        XCTAssertEqual(m.consecutiveMissedWeeks, 2)
        XCTAssertEqual(m.advice, .stepBack(percent: 20))
        XCTAssertEqual(m.suggestedLongSwim, 400)
    }

    func testRestartWeeksAreNotMissedWeeks() {
        // Nothing kept yet this season: no step-back nagging, override used.
        let m = TrainingMetrics.compute(sessions: [], workouts: [], profile: profile, today: date(2026, 12, 21))
        XCTAssertEqual(m.advice, .onTrack)
        XCTAssertEqual(m.currentLongestContinuous, 350)
        XCTAssertFalse(m.currentLongestIsFromLog)
        XCTAssertNil(m.daysSinceLastSwim)
    }

    func testSessionsBeforeSeasonStartAreIgnoredForCurrentLongest() {
        let old = swim(date(2026, 8, 1), longest: 3000)
        let m = TrainingMetrics.compute(sessions: [old], workouts: [], profile: profile, today: date(2026, 12, 1))
        XCTAssertEqual(m.currentLongestContinuous, 350)
        XCTAssertEqual(m.daysSinceLastSwim, 122)
    }

    func testCurrentWeekCountsTowardStreakOnceKept() {
        let sessions = [
            swim(date(2026, 11, 30)), swim(date(2026, 12, 2)),
            swim(date(2026, 12, 7)), swim(date(2026, 12, 8))
        ]
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: profile, today: date(2026, 12, 10))
        XCTAssertEqual(m.keptStreak, 2)
    }

    func testPlannedVersusDone() {
        let workouts = [
            WorkoutPoint(date: date(2026, 11, 30), isCompleted: true),
            WorkoutPoint(date: date(2026, 12, 2), isCompleted: false),
            WorkoutPoint(date: date(2026, 12, 5), isCompleted: true)
        ]
        let m = TrainingMetrics.compute(sessions: [], workouts: workouts, profile: profile, today: date(2026, 12, 8))
        XCTAssertEqual(m.recentWeeks.last?.plannedWorkouts, 3)
        XCTAssertEqual(m.recentWeeks.last?.completedWorkouts, 2)
    }
}
