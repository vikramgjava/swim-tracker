import XCTest
@testable import SwimTracker

@MainActor
final class CoachPromptTests: XCTestCase {
    func testToolDefinitionsAreValidJSON() throws {
        let tools = [AnthropicService.workoutTool, AnthropicService.enduranceTargetTool, AnthropicService.seasonPlanTool,
                     AnthropicService.coachNoteTool, AnthropicService.choicesTool]
        XCTAssertTrue(JSONSerialization.isValidJSONObject(tools))
        let names = tools.compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(names).count, 5)
        _ = try JSONSerialization.data(withJSONObject: ["model": "m", "tools": tools, "messages": [["role": "user", "content": "hi"]]])
    }

    func testSystemPromptUsesProfilePlanNotesAndMetrics() {
        var profile = AthleteProfile.default
        profile.trainingStartDate = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 29))!
        let today = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10))!
        let phases = SeasonPlanner.generate(profile: profile)
        let metrics = TrainingMetrics.compute(sessions: [], workouts: [], profile: profile, today: today)
        let ctx = CoachContext(profile: profile, phases: phases,
                               notes: [CoachNoteSnapshot(text: "Left shoulder twinges on breathing side", category: "injury", createdAt: today)],
                               metrics: metrics, today: today,
                               strengthSessions: [StrengthSession(date: today, minutes: 50)])
        let prompt = CoachPromptBuilder.systemPrompt(ctx)
        XCTAssertTrue(prompt.contains("2026-12-10"))
        XCTAssertTrue(prompt.contains("Alcatraz Sharkfest"))
        XCTAssertTrue(prompt.contains("3,200 yd continuous"))
        XCTAssertTrue(prompt.contains("Rebuild"))
        XCTAssertTrue(prompt.contains("<- CURRENT"))
        XCTAssertTrue(prompt.contains("Left shoulder"))
        XCTAssertTrue(prompt.contains("Strength sessions"))
        XCTAssertTrue(prompt.contains("short version"))
        XCTAssertFalse(prompt.contains("Mumbai"))
        XCTAssertFalse(prompt.contains("days_from_now"))
    }
}

@MainActor
final class CoachPromptSampleTests: XCTestCase {
    /// Writes a sample prompt to PROMPT_SAMPLE_PATH (if set) and checks the returning block.
    func testReturningAthletePromptAndSample() throws {
        var profile = AthleteProfile.default
        profile.trainingStartDate = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 29))!
        let today = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 30))!
        let metrics = TrainingMetrics.compute(sessions: [], workouts: [], profile: profile, today: today)
        let ctx = CoachContext(profile: profile, phases: SeasonPlanner.generate(profile: profile), notes: [], metrics: metrics, today: today)
        let prompt = CoachPromptBuilder.systemPrompt(ctx)
        XCTAssertTrue(prompt.contains("RETURNING AFTER A BREAK"))
        XCTAssertTrue(prompt.contains("at most about 250 yd"))
        XCTAssertTrue(prompt.contains("Plan 3 swims a week"))
        if let path = ProcessInfo.processInfo.environment["PROMPT_SAMPLE_PATH"] {
            try prompt.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
