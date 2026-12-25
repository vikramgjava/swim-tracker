import XCTest
import SwiftData
@testable import SwimTracker

@MainActor
final class ClaudeBridgeTests: XCTestCase {
    func testExportHasNoKeyAndImportRoundTrips() throws {
        let container = try ModelContainer(for: SwimSession.self, Workout.self, SeasonPhase.self, CoachNote.self, ChatMessage.self, EnduranceTarget.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = container.mainContext
        SeasonPlanStore.regenerate(ctx, profile: ProfileStore.shared.profile)
        ctx.insert(SwimSession(date: .now, distance: 1000, duration: 30, notes: "test", difficulty: 5))
        try ctx.save()

        let data = try ClaudeBridge.exportJSON(context: ctx)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("sk-ant"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["format"] as? String, "swimtracker-export")
        XCTAssertEqual((root["sessions"] as? [Any])?.count, 1)
        XCTAssertNotNil((root["stats"] as? [String: Any])?["onTrackVerdict"] as? String)

        let tomorrow = CoachPromptBuilder.iso(Calendar.current.date(byAdding: .day, value: 1, to: .now)!)
        let plan: [String: Any] = ["format": "swimtracker-plan", "version": 1, "workouts": [
            ["title": "Imported", "date": tomorrow, "focus": "Technique", "effort_level": "4/10",
             "sets": [["type": "Main", "reps": 4, "distance": 50, "rest": 20, "instructions": "easy"]]]]]
        let preview = try ClaudeBridge.preview(planData: try JSONSerialization.data(withJSONObject: plan),
                                               phases: SeasonPlanStore.fetch(ctx).map(\.snapshot))
        XCTAssertEqual(preview.workouts.count, 1)
        try ClaudeBridge.apply(preview, context: ctx)
        let workouts = try ctx.fetch(FetchDescriptor<Workout>())
        XCTAssertEqual(workouts.map(\.title), ["Imported"])
        XCTAssertEqual(workouts.first?.totalDistance, 200)
    }

    func testRejectsWrongFormatAndBadPhaseEdits() throws {
        XCTAssertThrowsError(try ClaudeBridge.preview(planData: Data(#"{"format":"other"}"#.utf8), phases: []))
        XCTAssertThrowsError(try ClaudeBridge.preview(planData: Data(#"{"format":"swimtracker-plan","version":2}"#.utf8), phases: []))
        var p = AthleteProfile.default
        p.trainingStartDate = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 29))!
        let phases = SeasonPlanner.generate(profile: p)
        let bad = #"{"format":"swimtracker-plan","version":1,"workouts":[],"seasonPlan":[{"phase":"Build","start_date":"2026-11-01","end_date":"2026-11-05"}]}"#
        XCTAssertThrowsError(try ClaudeBridge.preview(planData: Data(bad.utf8), phases: phases))
    }

    func testHostileValuesAreClampedNotCrashing() throws {
        let tomorrow = CoachPromptBuilder.iso(Calendar.current.date(byAdding: .day, value: 1, to: .now)!)
        let json = """
        {"format":"swimtracker-plan","version":1,"workouts":[
          {"title":"x","date":"\(tomorrow)","focus":"Technique","effort_level":"5","sets":[
            {"type":"Main","reps":1e300,"distance":4000000000,"rest":-5,"instructions":"a"},
            {"type":"Main","reps":4000000000,"distance":4000000000,"rest":10,"instructions":"b"},
            {"type":"Main","reps":3,"distance":100,"rest":20,"instructions":"ok"}]},
          {"title":"junk","date":12,"focus":null,"sets":"no"}]}
        """
        let preview = try ClaudeBridge.preview(planData: Data(json.utf8), phases: [])
        XCTAssertEqual(preview.workouts.count, 1)
        XCTAssertEqual(preview.workouts[0].sets.count, 1, "absurd sets are dropped")
        XCTAssertEqual(preview.workouts[0].totalDistance, 300)
    }

    func testReplaceOnlyTouchesTheDaysThePlanCovers() throws {
        let container = try ModelContainer(for: SwimSession.self, Workout.self, SeasonPhase.self, CoachNote.self, ChatMessage.self, EnduranceTarget.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = container.mainContext
        let cal = Calendar.current
        let d1 = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: .now))!
        let d5 = cal.date(byAdding: .day, value: 5, to: d1)!
        ctx.insert(Workout(scheduledDate: d1, title: "old d1", totalDistance: 100, focus: "Technique", effortLevel: "5"))
        ctx.insert(Workout(scheduledDate: d5, title: "keep d5", totalDistance: 100, focus: "Technique", effortLevel: "5"))
        try ctx.save()
        let plan: [String: Any] = ["format": "swimtracker-plan", "version": 1, "workouts": [
            ["title": "new d1", "date": CoachPromptBuilder.iso(d1), "focus": "Technique", "effort_level": "4",
             "sets": [["type": "Main", "reps": 2, "distance": 50, "rest": 10, "instructions": ""]]]]]
        let preview = try ClaudeBridge.preview(planData: try JSONSerialization.data(withJSONObject: plan), phases: [])
        try ClaudeBridge.apply(preview, context: ctx)
        let titles = Set(try ctx.fetch(FetchDescriptor<Workout>()).map(\.title))
        XCTAssertEqual(titles, ["new d1", "keep d5"])
    }
}
