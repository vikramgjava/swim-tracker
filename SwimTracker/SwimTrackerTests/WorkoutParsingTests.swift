import XCTest
@testable import SwimTracker

@MainActor
final class WorkoutParsingTests: XCTestCase {
    func testTotalDistanceComesFromSetsAndPastDatesMoveToTomorrow() {
        let today = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9))!
        let input: [String: Any] = [
            "workouts": [
                [
                    "title": "Technique", "date": "2026-12-03", "focus": "Technique", "effort_level": "5/10",
                    "total_distance": 9999,
                    "short_version": "4x50 easy",
                    "sets": [
                        ["type": "Warm-up", "reps": 1, "distance": 200, "rest": 0, "instructions": "easy"],
                        ["type": "Main", "reps": 6, "distance": 50, "rest": 20, "instructions": "smooth"]
                    ]
                ],
                [
                    "title": "Old", "date": "2026-11-20", "focus": "Long swim", "effort_level": "6/10",
                    "sets": [["type": "Main", "reps": 1, "distance": 500, "rest": 0, "instructions": "steady"]]
                ]
            ]
        ]
        let workouts = AnthropicService.parseWorkouts(input: input, today: today)
        XCTAssertEqual(workouts.count, 2)
        let technique = workouts.first { $0.title == "Technique" }!
        XCTAssertEqual(technique.totalDistance, 500)
        XCTAssertEqual(technique.actualTotalDistance, 500)
        XCTAssertEqual(technique.shortVersion, "4x50 easy")
        XCTAssertEqual(CoachPromptBuilder.iso(technique.scheduledDate), "2026-12-03")
        let old = workouts.first { $0.title == "Old" }!
        XCTAssertEqual(CoachPromptBuilder.iso(old.scheduledDate), "2026-12-02")
    }

    func testChoicesBlockRoundTripsThroughParser() {
        let block = AnthropicService.choicesBlock([
            OfferedChoice(title: "Shorter swims", detail: "Three 30-minute swims"),
            OfferedChoice(title: "Keep plan", detail: "")
        ])
        let parsed = parseCoachOptions(from: "Pick one:\n\n" + block)
        XCTAssertEqual(parsed?.options.map(\.title), ["Shorter swims", "Keep plan"])
        XCTAssertEqual(parsed?.textBefore, "Pick one:")
    }

    func testOldAnalysisJSONStillDecodes() throws {
        let json = #"{"performanceScore":7,"insights":["a"],"recommendation":"r","swolfTrend":"stable","paceTrend":"faster","effortVsPerformance":"efficient"}"#
        let a = try JSONDecoder().decode(WorkoutAnalysis.self, from: Data(json.utf8))
        XCTAssertEqual(a.performanceScore, 7)
        XCTAssertNil(a.planCompletion)
    }

    func testAnalysisDecodingToleratesCodeFences() {
        let text = "```json\n{\"performanceScore\":8,\"planCompletion\":\"completed\",\"insights\":[],\"recommendation\":\"\",\"swolfTrend\":\"stable\",\"paceTrend\":\"consistent\",\"effortVsPerformance\":\"efficient\"}\n```"
        XCTAssertEqual(AnthropicService.decodeAnalysis(from: text)?.planCompletion, "completed")
    }
}
