import XCTest
@testable import SwimTracker

@MainActor
final class CoachHomeTests: XCTestCase {
    private let cal = Calendar.current
    private func day(_ offset: Int) -> Date { cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: .now))! }

    private func drafts() -> [WorkoutDraft] {
        [
            WorkoutDraft(id: UUID(), date: day(0), title: "Technique", focus: "Technique", effort: "5/10",
                         sets: [WorkoutSet(type: "Warm-up", reps: 1, distance: 200, rest: 0, instructions: ""),
                                WorkoutSet(type: "Main", reps: 6, distance: 100, rest: 30, instructions: ""),
                                WorkoutSet(type: "Cool Down", reps: 1, distance: 100, rest: 0, instructions: "")]),
            WorkoutDraft(id: UUID(), date: day(2), title: "Steady", focus: "Steady intervals", effort: "6/10",
                         sets: [WorkoutSet(type: "Main", reps: 4, distance: 150, rest: 25, instructions: "")]),
            WorkoutDraft(id: UUID(), date: day(5), title: "Long swim", focus: "Long swim", effort: "5/10",
                         sets: [WorkoutSet(type: "Main", reps: 1, distance: 600, rest: 0, instructions: "")])
        ]
    }

    func testShortOnTimeHalvesOnlyTheNextSwim() {
        let before = drafts()
        let after = CoachAdjuster.apply(.shortOnTime, to: before)
        XCTAssertLessThan(after[0].total, before[0].total)
        XCTAssertEqual(after[1], before[1])
        XCTAssertEqual(after[0].sets.first { $0.type == "Main" }!.reps, 3)
    }

    func testTiredMakesNextSwimEasy() {
        let after = CoachAdjuster.apply(.tiredOrSore, to: drafts())
        XCTAssertEqual(after[0].effort, "3-4/10")
        XCTAssertEqual(after[0].sets.first { $0.type == "Main" }!.rest, 45)
    }

    func testTravellingSkipsNextThreeDays() {
        let after = CoachAdjuster.apply(.travelling, to: drafts())
        XCTAssertEqual(after.map(\.skipped), [true, true, false])
    }

    func testTooEasyAndTooHardScaleTheWeek() {
        let easy = CoachAdjuster.apply(.tooEasy, to: drafts())
        let hard = CoachAdjuster.apply(.tooHard, to: drafts())
        XCTAssertGreaterThan(easy[2].total, drafts()[2].total)
        XCTAssertLessThan(hard[2].total, drafts()[2].total)
        XCTAssertTrue(easy.allSatisfy { $0.total % 25 == 0 })
    }

    func testMissedLongSwimMovesToNextFreeDay() {
        var d = drafts()
        d[2].date = day(-1) // long swim was yesterday and missed
        let after = CoachAdjuster.apply(.missedSwim, to: d)
        let long = after.first { $0.focus == "Long swim" }!
        XCTAssertEqual(long.date, day(0))
        XCTAssertTrue(after.first { $0.title == "Technique" }!.skipped)
    }

    func testReplyRoundTripAndPlainText() {
        let r = CoachReply(headline: "Swim 3x this week", bullets: ["Mon technique", "Sat 300 yd"], detail: "Because…")
        let decoded = CoachReply.decode(r.encoded)
        XCTAssertEqual(decoded, r)
        XCTAssertTrue(decoded!.plainText.contains("- Sat 300 yd"))
        XCTAssertNil(CoachReply.decode("plain text"))
    }
}
