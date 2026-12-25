import XCTest
@testable import SwimTracker

/// Season simulations under awkward conditions: layoffs, swimming ahead, fewer swims, moved events.
final class SeasonEdgeCaseTests: XCTestCase {
    struct WeekResult { var week: Int; var phase: PhaseKind; var longYards: Int; var swims: Int; var title: String }

    /// Runs the built-in plan week by week. `skip` = season weeks with no swims; `factor` scales what is swum vs planned.
    func simulate(profile start: AthleteProfile, skip: Set<Int> = [], factor: Double = 1.0, moveEvent: (week: Int, to: Date)? = nil) -> [WeekResult] {
        let cal = Calendar.current
        var profile = start
        var phases = SeasonPlanner.generate(profile: profile)
        var sessions: [SessionPoint] = []
        var out: [WeekResult] = []
        var day = SeasonCalendar.weekStart(for: profile.trainingStartDate)
        var week = 0
        while day < profile.eventDate && week < 80 {
            if let mv = moveEvent, mv.week == week {
                profile.eventDate = mv.to
                phases = SeasonPlanner.generate(profile: profile)
            }
            let metrics = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: profile, today: day)
            let bests = ProgressSnapshot.weeklyBests(sessions, since: profile.seasonStart)
            let proj = EnduranceProjection.compute(weeklyBests: bests, plan: PlanCurve(profile: profile, phases: phases), profile: profile, today: day)
            let phase = SeasonPlanner.currentPhase(in: phases, on: day)?.kind ?? .rebuild
            let plan = WeekPlanner.plan(profile: profile, phase: phase, metrics: metrics,
                                        currentLevel: proj.currentLevel ?? metrics.currentLongestContinuous, today: day)
            for p in plan {
                XCTAssertGreaterThanOrEqual(p.date, cal.startOfDay(for: day), "planned in the past")
                XCTAssertGreaterThan(p.totalDistance, 0)
                XCTAssertLessThanOrEqual(p.sets.map(\.distance).max() ?? 0, Int(profile.goalDistance * 1.2) + 25, "absurd set distance")
            }
            if !skip.contains(week) {
                for p in plan {
                    let main = Double(p.sets.filter { $0.type == "Main" }.map(\.distance).max() ?? 0) * factor
                    sessions.append(SessionPoint(date: cal.date(byAdding: .hour, value: 18, to: p.date)!, durationMinutes: max(Double(p.totalDistance) / 100 * 2.5, 21),
                                                 distance: Double(p.totalDistance) * factor, longestContinuous: main, longestContinuousSeconds: main / 100 * 140))
                }
            }
            let long = plan.first { $0.kind == .long }
            out.append(WeekResult(week: week, phase: phase, longYards: long?.sets.first { $0.type == "Main" }?.distance ?? 0, swims: plan.count, title: long?.title ?? ""))
            day = cal.date(byAdding: .day, value: 7, to: day)!
            week += 1
        }
        return out
    }

    private func base() -> AthleteProfile {
        var p = AthleteProfile.default
        p.trainingStartDate = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 29))!
        p.currentLongestOverride = 350
        return p
    }

    func testThreeWeekLayoffStepsBack() {
        let r = simulate(profile: base(), skip: [14, 15, 16])
        let before = r[13].longYards
        let after = r[17].longYards
        XCTAssertLessThan(after, before + 1, "after 3 weeks off the long swim must not grow (\(before) -> \(after))")
        XCTAssertGreaterThan(after, 0)
        XCTAssertGreaterThan(r.last!.longYards, 0)
    }

    func testOneMissedWeekRepeats() {
        let r = simulate(profile: base(), skip: [10])
        let dump = r[7...13].map { "w\($0.week) \($0.title) \($0.longYards)" }.joined(separator: "; ")
        XCTAssertLessThanOrEqual(r[11].longYards, r[9].longYards + 75, dump)
        XCTAssertFalse(r[11].title.hasPrefix("Test"), "no test swim right after a missed week: \(dump)")
    }

    func testSwimmingFarAheadIsCappedAndNeverAbsurd() {
        let r = simulate(profile: base(), factor: 1.6)
        XCTAssertTrue(r.allSatisfy { $0.longYards <= 3600 }, "max long \(r.map(\.longYards).max()!)")
    }

    func testTwoSwimsAWeekStillHasALongSwim() {
        var p = base()
        p.swimDaysPerWeek = 2
        p.preferredSwimDays = [3, 7]
        let r = simulate(profile: p)
        XCTAssertTrue(r.dropLast(WeekPlanner.finalStretchWeeks).allSatisfy { $0.swims == 2 })
        XCTAssertTrue(r.suffix(WeekPlanner.finalStretchWeeks).allSatisfy { $0.swims == 3 }, "three a week for the final 12 weeks")
        XCTAssertTrue(r.dropFirst().allSatisfy { $0.longYards > 0 })
    }

    func testFourStrengthDaysNeverPutsLongSwimAfterHeavyLegs() {
        var p = base()
        p.strengthDays = [1, 3, 5, 6]
        p.heavyLegDays = [6, 3]
        let day = WeekPlanner.longSwimDay(days: WeekPlanner.swimDays(profile: p), profile: p)
        XCTAssertNotEqual(day, 7)
        XCTAssertNotEqual(day, 4)
        _ = simulate(profile: p)
    }

    func testEventMovedEarlierAndLaterMidSeason() {
        let cal = Calendar.current
        let earlier = simulate(profile: base(), moveEvent: (12, cal.date(from: DateComponents(year: 2027, month: 7, day: 10))!))
        XCTAssertEqual(earlier.last?.phase, .taper)
        let later = simulate(profile: base(), moveEvent: (12, cal.date(from: DateComponents(year: 2027, month: 10, day: 30))!))
        XCTAssertEqual(later.last?.phase, .taper)
        XCTAssertGreaterThan(later.count, earlier.count)
    }

    func testEventOnlyEightWeeksAway() {
        var p = base()
        p.eventDate = Calendar.current.date(byAdding: .day, value: 56, to: p.trainingStartDate)!
        p.goalDate = Calendar.current.date(byAdding: .day, value: 42, to: p.trainingStartDate)!
        let phases = SeasonPlanner.generate(profile: p)
        XCTAssertEqual(phases.last?.kind, .taper)
        for (a, b) in zip(phases, phases.dropFirst()) { XCTAssertEqual(SeasonCalendar.days(from: a.endDate, to: b.startDate), 1) }
        let r = simulate(profile: p)
        XCTAssertEqual(r.count, 8)
    }

    func testDaylightSavingWeeksKeepSevenDays() {
        // US DST starts Mar 14 2027 and ends Nov 7 2027.
        let cal = Calendar.current
        for start in [DateComponents(year: 2027, month: 3, day: 14), DateComponents(year: 2027, month: 11, day: 7)] {
            let s = cal.date(from: start)!
            let w0 = SeasonCalendar.weekStart(for: s)
            let w1 = SeasonCalendar.startOfWeek(number: 1, seasonStart: w0)
            XCTAssertEqual(cal.dateComponents([.day], from: w0, to: w1).day, 7)
            XCTAssertEqual(SeasonCalendar.weekNumber(of: cal.date(byAdding: .day, value: 6, to: w0)!, seasonStart: w0), 0)
            XCTAssertEqual(SeasonCalendar.weekNumber(of: w1, seasonStart: w0), 1)
        }
    }
}
