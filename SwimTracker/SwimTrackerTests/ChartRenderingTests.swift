import XCTest
import SwiftUI
@testable import SwimTracker

/// Renders the progress charts with sample data to catch layout crashes. Set CHART_SNAPSHOT_DIR to save PNGs.
@MainActor
final class ChartRenderingTests: XCTestCase {
    private func sampleSwims(weeks: Int = 10) -> [ChartSwim] {
        let cal = Calendar.current
        var swims: [ChartSwim] = []
        for w in 0..<weeks {
            for d in [1, 3, 5] where !(w == 6 && d > 1) {
                let date = cal.date(byAdding: .day, value: -(weeks - w) * 7 + d, to: .now)!
                let longest = 250.0 + Double(w) * 45
                swims.append(ChartSwim(
                    id: swims.count, date: date, distance: 1000 + Double(w) * 80, minutes: 30 + Double(w),
                    longest: longest, longestMinutes: longest / 25 * 0.55, longestPace: 2.4 - Double(w) * 0.02,
                    setPacesWithHR: [(2.5 - Double(w) * 0.02, 128 + d), (2.6, 140)],
                    reasons: w % 2 == 0 ? [.breath] : [.boredom, .arms],
                    isOpenWater: w == 9 && d == 5, waterTempF: w == 9 && d == 5 ? 58 : nil))
            }
        }
        return swims
    }

    private func render<V: View>(_ name: String, _ view: V) {
        let renderer = ImageRenderer(content: view.frame(width: 360).padding().background(Color.white))
        renderer.scale = 2
        let image = renderer.uiImage
        XCTAssertNotNil(image, name)
        if let dir = ProcessInfo.processInfo.environment["CHART_SNAPSHOT_DIR"], let data = image?.pngData() {
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testChartsRenderWithDataAndEmpty() {
        var profile = AthleteProfile.default
        profile.trainingStartDate = Calendar.current.date(byAdding: .day, value: -70, to: .now)!
        let swims = sampleSwims()
        let points = swims.map { SessionPoint(date: $0.date, durationMinutes: $0.minutes, distance: $0.distance, longestContinuous: $0.longest, longestContinuousSeconds: nil) }
        let metrics = TrainingMetrics.compute(sessions: points, workouts: [], profile: profile)
        let phases = SeasonPlanner.generate(profile: profile)
        let strength = swims.prefix(12).map { StrengthSession(date: $0.date.addingTimeInterval(86_400), minutes: 45) }

        render("longest", LongestSwimChart(swims: swims, phases: phases, profile: profile))
        render("calendar", ConsistencyCalendar(weeks: metrics.seasonWeeks, swims: swims, profile: profile))
        render("yards", WeeklyYardsChart(weeks: metrics.seasonWeeks))
        render("mile", MileProjectionChart(swims: swims, profile: profile))
        render("pace_hr", PaceAtHeartRateChart(swims: swims))
        render("strength", SwimStrengthChart(weeks: metrics.seasonWeeks, strength: Array(strength)))
        render("stops", StopReasonsChart(swims: swims))
        render("minutes", LongSwimMinutesChart(swims: swims, since: .distantPast))
        render("openwater", OpenWaterChart(swims: swims))

        // Empty data must not crash either.
        render("empty_longest", LongestSwimChart(swims: [], phases: phases, profile: profile))
        render("empty_calendar", ConsistencyCalendar(weeks: [], swims: [], profile: profile))
        render("empty_mile", MileProjectionChart(swims: [], profile: profile))
        render("empty_pace", PaceAtHeartRateChart(swims: []))
    }

    func testMilestoneYardsParsing() {
        XCTAssertEqual(milestoneYards("1,760 yd (1 mile) continuous"), 1760)
        XCTAssertEqual(milestoneYards("4 kept weeks in a row and about 500 yd of relaxed"), 500)
        XCTAssertNil(milestoneYards("Rested and ready"))
    }

    func testMileProjection() {
        // 2:00 per 100 yd → 35.2 min mile + 6% fade
        XCTAssertEqual(MileProjectionChart.projectedMileMinutes(pacePer100: 2.0), 37.312, accuracy: 0.001)
    }
}
