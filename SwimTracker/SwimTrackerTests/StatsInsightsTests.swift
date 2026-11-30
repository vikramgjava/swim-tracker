import XCTest
@testable import SwimTracker

@MainActor
final class StatsInsightsTests: XCTestCase {
    private let cal = Calendar.current
    private func swim(_ daysAgo: Int, longest: Double = 400, distance: Double = 1000, minutes: Double = 30, effort: Int = 5,
                      pace: Double? = 2.5, reasons: Set<StopReason> = [], ow: Bool = false, temp: Double? = nil) -> ChartSwim {
        ChartSwim(id: daysAgo, date: cal.date(byAdding: .day, value: -daysAgo, to: .now)!, distance: distance, minutes: minutes,
                  longest: longest, longestMinutes: longest / 100 * 2.3, longestPace: pace, setPacesWithHR: [], reasons: reasons,
                  isOpenWater: ow, waterTempF: temp, effort: effort, avgPace: pace)
    }

    func testMoversPickBiggestRelativeChanges() {
        let swims = [swim(3, longest: 800, pace: 2.2), swim(10, longest: 700, pace: 2.25), swim(17, longest: 650),
                     swim(35, longest: 400, pace: 2.6), swim(42, longest: 380, pace: 2.6)]
        let movers = StatsInsights.movers(swims: swims)
        XCTAssertEqual(movers.count, 3)
        let longest = movers.first { $0.title == "Longest continuous" }
        XCTAssertEqual(longest?.current, 800)
        XCTAssertEqual(longest?.previous, 400)
        XCTAssertTrue(longest!.isImprovement)
        if let pace = movers.first(where: { $0.title == "Easy pace" }) { XCTAssertTrue(pace.isImprovement); XCTAssertTrue(pace.deltaText.hasPrefix("−")) }
    }

    func testMoversNeedBothWindows() {
        XCTAssertTrue(StatsInsights.movers(swims: []).isEmpty)
        XCTAssertTrue(StatsInsights.movers(swims: [swim(2)]).isEmpty)
        XCTAssertTrue(StatsInsights.movers(swims: [swim(2), swim(200)]).isEmpty, "long gap: nothing in the prior window")
    }

    func testFitnessTakeaway() {
        let start = cal.date(byAdding: .day, value: -70, to: .now)!
        XCTAssertTrue(StatsInsights.fitnessTakeaway(series: StatsInsights.easyPaceSeries(swims: [], from: start)).contains("6/10"))
        XCTAssertTrue(StatsInsights.fitnessTakeaway(series: StatsInsights.easyPaceSeries(swims: [swim(2, pace: 2.5)], from: start)).contains("second week"))
        let t = StatsInsights.fitnessTakeaway(series: StatsInsights.easyPaceSeries(swims: [swim(2, pace: 2.4), swim(20, pace: 2.5)], from: start))
        XCTAssertTrue(t.contains("6 s faster"), t)
        // Hard swims don't count.
        let hard = StatsInsights.easyPaceSeries(swims: [swim(2, effort: 9, pace: 2.0)], from: start)
        XCTAssertNil(TechniqueAnalytics.change(hard))
    }

    func testHoldingBackAndOpenWaterAndTotals() {
        let s = [swim(1, reasons: [.breath]), swim(3, reasons: [.breath, .arms]), swim(5), swim(6, ow: true, temp: 58), swim(8, ow: true, temp: 62)]
        XCTAssertEqual(StatsInsights.holdingBackTakeaway(swims: s), "Breath stopped you in 2 of 2 swims with an answer.")
        XCTAssertTrue(StatsInsights.holdingBackTakeaway(swims: [swim(1)]).contains("what made you stop"))
        XCTAssertEqual(StatsInsights.openWaterTakeaway(swims: s), "2 open water swims, 60 min in total, water 58–62°F.")
        XCTAssertEqual(StatsInsights.totals(s), .init(swims: 5, yards: 5000, hours: 2.5))
    }

    func testConsistencyAndEfficiencyTakeaways() {
        var p = AthleteProfile.default
        p.trainingStartDate = cal.date(byAdding: .day, value: -35, to: .now)!
        let m = TrainingMetrics.compute(sessions: [], workouts: [], profile: p)
        XCTAssertTrue(StatsInsights.consistencyTakeaway(metrics: m).hasPrefix("Kept 0 of the last 4 weeks"))
        XCTAssertTrue(StatsInsights.efficiencyTakeaway(strokes: []).contains("stroke counts"))
        let w = [TechniqueAnalytics.WeekValue(week: .now.addingTimeInterval(-14 * 86_400), value: 20),
                 TechniqueAnalytics.WeekValue(week: .now.addingTimeInterval(-7 * 86_400), value: nil),
                 TechniqueAnalytics.WeekValue(week: .now, value: 18.5)]
        XCTAssertEqual(StatsInsights.efficiencyTakeaway(strokes: w), "18.5 freestyle strokes per length, 1.5 fewer than the previous 4 weeks.")
    }

    func testRangeStarts() {
        let p = AthleteProfile.default
        XCTAssertEqual(StatsRange.season.start(profile: p, earliest: nil), p.seasonStart)
        let early = cal.date(from: DateComponents(year: 2025, month: 8, day: 1))!
        XCTAssertEqual(StatsRange.allTime.start(profile: p, earliest: early), early)
        XCTAssertLessThan(StatsRange.fourWeeks.start(profile: p, earliest: nil), .now)
    }
}
