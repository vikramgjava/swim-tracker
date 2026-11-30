import XCTest
@testable import SwimTracker

/// Simulates a whole season: each week the athlete swims the built-in plan exactly as written.
/// Writes the week-by-week long swim table to SEASON_TABLE_PATH when set.
final class SeasonSimulationTests: XCTestCase {
    func testWholeSeasonProgressionIsSane() throws {
        let cal = Calendar.current
        var profile = AthleteProfile.default
        profile.trainingStartDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 29))!
        profile.currentLongestOverride = 350
        let phases = SeasonPlanner.generate(profile: profile)
        var sessions: [SessionPoint] = []
        var table = "week,start,phase,long_title,long_yd,total_week_yd,level\n"
        var longs: [(week: Int, phase: PhaseKind, yards: Int, title: String)] = []
        var day = SeasonCalendar.weekStart(for: profile.trainingStartDate)
        var week = 0
        while day < profile.eventDate {
            let metrics = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: profile, today: day)
            let bests = ProgressSnapshot.weeklyBests(sessions, since: profile.seasonStart)
            let proj = EnduranceProjection.compute(weeklyBests: bests, plan: PlanCurve(profile: profile, phases: phases), profile: profile, today: day)
            let phase = SeasonPlanner.currentPhase(in: phases, on: day)!.kind
            let plan = WeekPlanner.plan(profile: profile, phase: phase, metrics: metrics,
                                        currentLevel: proj.currentLevel ?? metrics.currentLongestContinuous, today: day)
            XCTAssertFalse(plan.isEmpty, "week \(week) has no swims")
            for p in plan {
                let main = p.sets.filter { $0.type == "Main" }
                let longest = main.map { Double($0.reps > 1 ? $0.distance : $0.distance) }.max() ?? 0
                sessions.append(SessionPoint(date: cal.date(byAdding: .hour, value: 8, to: p.date)!, durationMinutes: Double(p.totalDistance) / 100 * 2.5,
                                             distance: Double(p.totalDistance), longestContinuous: longest, longestContinuousSeconds: longest / 100 * 140))
                XCTAssertEqual(p.totalDistance % 25, 0)
            }
            let long = plan.first { $0.kind == .long }
            let longYd = long?.sets.first { $0.type == "Main" }?.distance ?? 0
            longs.append((week, phase, longYd, long?.title ?? "-"))
            table += "\(week),\(CoachPromptBuilder.iso(day)),\(phase.displayName),\(long?.title ?? "-"),\(longYd),\(plan.reduce(0) { $0 + $1.totalDistance }),\(Int(proj.currentLevel ?? 0))\n"
            day = cal.date(byAdding: .day, value: 7, to: day)!
            week += 1
        }
        if let path = ProcessInfo.processInfo.environment["SEASON_TABLE_PATH"] { try table.write(toFile: path, atomically: true, encoding: .utf8) }

        // First two weeks: short and achievable for a returning swimmer at ~350 yd.
        XCTAssertLessThanOrEqual(longs[0].yards, 375) // week one = the stated ~350 yd level
        XCTAssertLessThanOrEqual(longs[1].yards, 450)
        // No week-over-week jump in the long swim of more than ~25% (outside test weeks).
        for (a, b) in zip(longs, longs.dropFirst()) where !b.title.hasPrefix("Test") && !a.title.hasPrefix("Test") && a.yards > 0 {
            XCTAssertLessThanOrEqual(Double(b.yards), Double(a.yards) * 1.3 + 50, "week \(b.week) jumps from \(a.yards) to \(b.yards)")
        }
        // Reaches meaningful distance before the open water phase and tapers at the end.
        let build = longs.filter { $0.phase == .build }.map(\.yards).max() ?? 0
        XCTAssertGreaterThanOrEqual(build, 1760)
        let taper = longs.filter { $0.phase == .taper }.map(\.yards)
        let ow = longs.filter { $0.phase == .openWater }.map(\.yards).max() ?? 0
        XCTAssertTrue(taper.allSatisfy { $0 < ow }, "taper long swims must be shorter than open water peak")
    }
}
