import XCTest
@testable import SwimTracker

final class StatsExtrasTests: XCTestCase {
    typealias Lap = BestEfforts.Lap
    private let cal = Calendar.current
    private func swim(_ daysAgo: Int, now: Date, laps: [[Lap]]) -> RecordsComparison.Swim {
        let yards = laps.flatMap { $0 }.reduce(0) { $0 + $1.distance }
        return RecordsComparison.Swim(date: now.addingTimeInterval(Double(-daysAgo) * 86_400), distance: yards, minutes: 30,
                                      longest: laps.map { $0.reduce(0) { $0 + $1.distance } }.max() ?? 0, sets: laps)
    }

    func testPaceCurveRecentVsAllTime() {
        let now = Date()
        let old = swim(90, now: now, laps: [Array(repeating: Lap(distance: 25, seconds: 28), count: 40)])  // 1,000 non-stop @ 1:52
        let recent = swim(5, now: now, laps: [Array(repeating: Lap(distance: 25, seconds: 30), count: 20)]) // 500 @ 2:00
        let pts = PaceCurve.compute([old, recent], now: now)
        let all = pts.filter { $0.window == "All time" }
        XCTAssertEqual(all.map(\.distance), [100, 500, 1000], "no mile without a 1,760 yd non-stop swim")
        XCTAssertEqual(all.first { $0.distance == 1000 }!.secondsPer100, 112, accuracy: 0.01)
        let rec = pts.filter { $0.window == "Last 4 weeks" }
        XCTAssertEqual(rec.map(\.distance), [100, 500])
        XCTAssertTrue(PaceCurve.takeaway(pts).contains("1,000 yd"))
    }

    func testThresholdFromTests() {
        let d1 = cal.date(from: DateComponents(year: 2027, month: 1, day: 10))!
        let d2 = cal.date(from: DateComponents(year: 2027, month: 2, day: 7))!
        let s = ThresholdPace.series([ThresholdPace.Test(date: d2, distance: 1000, minutes: 21),   // 2:06
                                      ThresholdPace.Test(date: d1, distance: 500, minutes: 11)])   // 2:12 + 3 s
        XCTAssertEqual(s.map(\.secondsPer100), [135, 126])
        XCTAssertEqual(ThresholdPace.targets(threshold: 126).steady, 131)
        XCTAssertTrue(ThresholdPace.takeaway(s).contains("9 s faster"))
        XCTAssertNil(ThresholdPace.estimate(.init(date: d1, distance: 100, minutes: 1)), "too short to be a test")
        XCTAssertNil(ThresholdPace.estimate(.init(date: d1, distance: 1000, minutes: 5)), "impossibly fast")
    }

    func testPlanUsesThresholdForTargets() {
        let planned = [WeekPlanner.PlannedSwim(date: .now, kind: .steady, title: "Steady", focus: "", effort: "", skill: "",
                                               sets: [("Warm-up", 1, 200, 0, "Easy"), ("Main", 6, 100, 20, "Even")],
                                               shortVersion: "", notes: "")]
        let out = WeekPlanner.withPaceTargets(planned, threshold: 126)
        XCTAssertTrue(out[0].sets[1].cue.contains("2:11/100"))
        XCTAssertEqual(out[0].sets[0].cue, "Easy")
        XCTAssertEqual(WeekPlanner.withPaceTargets(planned, threshold: nil)[0].sets[1].cue, "Even")
    }

    func testRacePaceReadiness() {
        let now = Date()
        // Cut-off 40 min/mile = 136.4 s/100. 8 lengths at 33 s (132 s/100) then 8 at 36 s (144 s/100): only the first 200 yd count...
        let laps = Array(repeating: Lap(distance: 25, seconds: 33), count: 8) + Array(repeating: Lap(distance: 25, seconds: 36), count: 8)
        let r = RacePaceReadiness.compute([swim(3, now: now, laps: [laps])], tests: [], minutesPerMile: 40, raceYards: 2640)
        // ...plus as many slower lengths as the running average allows: (264 + 36k)/(200 + 25k)*100 <= 136.4 → k = 4.
        XCTAssertEqual(r.yards, 300)
        XCTAssertEqual(r.cutoffSecondsPer100, 136.36, accuracy: 0.01)
        let withTest = RacePaceReadiness.compute([], tests: [.init(date: now, distance: 1000, minutes: 22)], minutesPerMile: 40, raceYards: 2640)
        XCTAssertEqual(withTest.yards, 1000)
        XCTAssertEqual(withTest.fraction, 1000.0 / 2640, accuracy: 0.001)
    }

    func testSimilarSwims() {
        let now = Date()
        let me = SwimComparison.Candidate(id: -1, date: now, distance: 1500, setCount: 5, longest: 500)
        let others = [
            SwimComparison.Candidate(id: 0, date: now.addingTimeInterval(-86_400 * 7), distance: 1450, setCount: 5, longest: 450),
            SwimComparison.Candidate(id: 1, date: now.addingTimeInterval(-86_400 * 3), distance: 3000, setCount: 5, longest: 500),
            SwimComparison.Candidate(id: 2, date: now.addingTimeInterval(-86_400 * 14), distance: 1500, setCount: 12, longest: 200),
            SwimComparison.Candidate(id: 3, date: now.addingTimeInterval(86_400), distance: 1500, setCount: 5, longest: 500),
        ]
        XCTAssertEqual(SwimComparison.similar(to: me, among: others).map(\.id), [0, 2], "same shape first; too long and future swims excluded")
        let rows = SwimComparison.rows([.init(yards: 500, seconds: 600, heartRate: 140)], [.init(yards: 450, seconds: 560, heartRate: nil), .init(yards: 100, seconds: 120, heartRate: nil)])
        XCTAssertEqual(rows.count, 2)
        XCTAssertNil(rows[1].a)
        XCTAssertEqual(rows[0].a!.pacePer100!, 120, accuracy: 0.01)
    }

    func testTimingGridAndReliability() {
        func at(_ weekday: Int, _ hour: Int, weeksAgo: Int) -> Date {
            // 2027-01-03 is a Sunday (weekday 1).
            let base = cal.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: hour))!
            return cal.date(byAdding: .day, value: weekday - 1 - 7 * weeksAgo, to: base)!
        }
        let swims = (0..<5).map { at(7, 8, weeksAgo: $0) } + [at(2, 18, weeksAgo: 1), at(4, 20, weeksAgo: 2)]
        let g = SwimTiming.grid(swims)
        XCTAssertEqual(g[7]?[0], 5)
        XCTAssertEqual(g[2]?[2], 1)
        XCTAssertEqual(g[4]?[3], 1)
        let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 20))!
        let workouts = (0..<5).map { (date: at(7, 8, weeksAgo: $0), done: true) } + (0..<4).map { (date: at(4, 18, weeksAgo: $0), done: $0 == 0) }
        let rel = SwimTiming.reliability(workouts, before: now)
        XCTAssertEqual(rel.first { $0.weekday == 7 }?.done, 5)
        let text = SwimTiming.takeaway(grid: g, reliability: rel)
        XCTAssertTrue(text.contains("Saturday mornings (5 of 7 swims)"), text)
        XCTAssertTrue(text.contains("rarely miss Saturdays"), text)
        XCTAssertTrue(text.contains("Wednesdays slip most (1 of 4)"), text)
    }
}
