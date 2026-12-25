import XCTest
import SwiftUI
@testable import SwimTracker

/// Renders the day-one (no swims) cards so empty states can be reviewed. CHART_SNAPSHOT_DIR saves PNGs.
@MainActor
final class EmptyStateRenderTests: XCTestCase {
    private func render<V: View>(_ name: String, _ view: V) {
        let r = ImageRenderer(content: view.frame(width: 375).padding().background(Color(.systemGroupedBackground)))
        r.scale = 2
        XCTAssertNotNil(r.uiImage, name)
        if let dir = ProcessInfo.processInfo.environment["CHART_SNAPSHOT_DIR"], let data = r.uiImage?.pngData() {
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("empty_\(name).png"))
        }
    }

    func testDayOneCards() {
        let p = AthleteProfile.default
        let phases = SeasonPlanner.generate(profile: p)
        let m = TrainingMetrics.compute(sessions: [], workouts: [], profile: p)
        let snapshot = ProgressSnapshot.make(sessions: [], workouts: [], profile: p, phases: phases)
        render("ontrack", OnTrackCard(check: RaceDayCheck.make(swims: [], snapshot: snapshot, profile: p, phases: phases)))
        render("consistency", ConsistencyCard(metrics: m, profile: p, phaseName: "Rebuild phase"))
        render("tiles", LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))]) {
            TrendTileView(title: "Longest continuous", tile: .make(weekly: []), format: { "\(Int($0))" })
            TrendTileView(title: "Easy pace /100 yd", tile: .make(weekly: []), format: { "\(Int($0))" })
        })
        render("badges", BadgesCard(badges: Badges.compute(swims: [], weeks: [])))
        render("readiness", VStack(alignment: .leading) {
            ForEach(RaceReadiness.items(swims: [], profile: p, phases: phases)) { Text("\($0.done ? "✓" : "○") \($0.title): \($0.detail)") }
        })
    }
}
