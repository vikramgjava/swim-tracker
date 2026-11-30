import XCTest
import SwiftData
import SwiftUI
@testable import SwimTracker

/// A year of data (200 swims with lap data) through the code paths the Dashboard and Statistics use.
@MainActor
final class PerformanceTests: XCTestCase {
    private func makeSessions(_ count: Int, in context: ModelContext) -> [SwimSession] {
        let cal = Calendar.current
        var out: [SwimSession] = []
        for i in 0..<count {
            let date = cal.date(byAdding: .hour, value: -i * 44, to: .now)!
            let laps = (0..<40).map { _ in LapData(distance: 25, duration: 32, strokeCount: 18, swolf: 50, pace: 2.1, strokeType: "Freestyle", heartRate: 130) }
            let sets = (0..<6).map { _ in SwimSet(laps: Array(laps.prefix(8)), restAfter: 30, totalDistance: 200, totalDuration: 256, averageSWOLF: 50, averagePace: 2.1, strokeType: "Freestyle", averageHeartRate: 130, maxHeartRate: 150) }
            let detail = WorkoutDetailedData(sets: sets, totalDistance: 1200, totalDuration: 1800, longestContinuousDistance: 200, averageSWOLF: 50, averagePace: 2.1, averageHeartRate: 130, maxHeartRate: 150)
            let s = SwimSession(date: date, distance: 1200, duration: 35, notes: "", difficulty: 5, healthKitId: UUID().uuidString, detailedData: detail)
            s.stopReason = "breath"
            context.insert(s)
            out.append(s)
        }
        return out.sorted { $0.date < $1.date }
    }

    func testYearOfDataIsFastEnough() throws {
        let container = try ModelContainer(for: SwimSession.self, Workout.self, EnduranceTarget.self, SeasonPhase.self, CoachNote.self, ChatMessage.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let sessions = makeSessions(200, in: container.mainContext)
        var profile = AthleteProfile.default
        profile.trainingStartDate = Calendar.current.date(byAdding: .month, value: -6, to: .now)!

        let start = Date()
        for _ in 0..<5 {
            let metrics = TrainingMetrics.compute(swimSessions: sessions, workouts: [], profile: profile)
            let swims = ChartSwim.build(from: sessions)
            _ = ImageRenderer(content: LongestSwimChart(swims: swims, phases: SeasonPlanner.generate(profile: profile), profile: profile).frame(width: 360)).uiImage
            _ = ImageRenderer(content: WeeklyYardsChart(weeks: metrics.seasonWeeks).frame(width: 360)).uiImage
            _ = ImageRenderer(content: PaceAtHeartRateChart(swims: swims).frame(width: 360)).uiImage
            _ = sessions.map(\.longestContinuousDistance).max()
        }
        let perPass = Date().timeIntervalSince(start) / 5
        print("PERF per pass (200 swims): \(String(format: "%.3f", perPass)) s")
        XCTAssertLessThan(perPass, 1.0, "Dashboard/Statistics data pass should stay well under a second")
    }
}
