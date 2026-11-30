import XCTest
@testable import SwimTracker

final class SeasonPlannerTests: XCTestCase {
    private let cal = SeasonCalendar.calendar

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d))!
    }

    private func profile(start: Date, event: Date) -> AthleteProfile {
        var p = AthleteProfile.default
        p.trainingStartDate = start
        p.eventDate = event
        return p
    }

    func testDefaultSeasonHasFiveContiguousPhasesEndingOnEvent() {
        let p = profile(start: date(2026, 11, 29), event: date(2027, 9, 12))
        let phases = SeasonPlanner.generate(profile: p)

        XCTAssertEqual(phases.map(\.kind), [.rebuild, .base, .build, .openWater, .taper])
        XCTAssertEqual(cal.startOfDay(for: phases.first!.startDate), date(2026, 11, 29))
        XCTAssertEqual(cal.startOfDay(for: phases.last!.endDate), date(2027, 9, 12))
        for (a, b) in zip(phases, phases.dropFirst()) {
            XCTAssertEqual(SeasonCalendar.days(from: a.endDate, to: b.startDate), 1, "\(a.name) -> \(b.name) must be contiguous")
        }
    }

    func testPreferredPhaseLengthsForALongSeason() {
        let p = profile(start: date(2026, 11, 29), event: date(2027, 9, 12))
        let phases = SeasonPlanner.generate(profile: p)
        XCTAssertEqual(phases[0].lengthInDays, 42)   // Rebuild 6 weeks
        XCTAssertEqual(phases[2].lengthInDays, 70)   // Build 10 weeks
        XCTAssertEqual(phases[3].lengthInDays, 56)   // Open water 8 weeks
        XCTAssertEqual(phases[4].lengthInDays, 14)   // Taper 14 days
        XCTAssertGreaterThan(phases[1].lengthInDays, 70) // Base gets the rest
    }

    func testTrainingStartIsAlignedToSunday() {
        // Wednesday Dec 2, 2026 -> week starts Sunday Nov 29
        let p = profile(start: date(2026, 12, 2), event: date(2027, 9, 12))
        let phases = SeasonPlanner.generate(profile: p)
        XCTAssertEqual(cal.startOfDay(for: phases[0].startDate), date(2026, 11, 29))
    }

    func testShortSeasonShrinksPhasesButKeepsAll() {
        let p = profile(start: date(2027, 5, 2), event: date(2027, 9, 12)) // ~19 weeks
        let phases = SeasonPlanner.generate(profile: p)
        XCTAssertEqual(phases.count, 5)
        XCTAssertTrue(phases.allSatisfy { $0.lengthInDays >= 7 })
        XCTAssertEqual(cal.startOfDay(for: phases.last!.endDate), date(2027, 9, 12))
    }

    func testVeryShortSeasonStillEndsOnEvent() {
        let p = profile(start: date(2027, 9, 5), event: date(2027, 9, 12))
        let phases = SeasonPlanner.generate(profile: p)
        XCTAssertFalse(phases.isEmpty)
        XCTAssertEqual(cal.startOfDay(for: phases.last!.endDate), date(2027, 9, 12))
    }

    func testCurrentPhaseLookup() {
        let p = profile(start: date(2026, 11, 29), event: date(2027, 9, 12))
        let phases = SeasonPlanner.generate(profile: p)
        XCTAssertEqual(SeasonPlanner.currentPhase(in: phases, on: date(2026, 12, 10))?.kind, .rebuild)
        XCTAssertEqual(SeasonPlanner.currentPhase(in: phases, on: date(2027, 9, 5))?.kind, .taper)
        XCTAssertEqual(SeasonPlanner.currentPhase(in: phases, on: date(2026, 1, 1))?.kind, .rebuild)
        XCTAssertEqual(SeasonPlanner.currentPhase(in: phases, on: date(2028, 1, 1))?.kind, .taper)
    }

    func testOpenWaterMilestoneUsesProfileGoal() {
        var p = profile(start: date(2026, 11, 29), event: date(2027, 9, 12))
        p.goalDistance = 3500
        let ow = SeasonPlanner.generate(profile: p).first { $0.kind == .openWater }!
        XCTAssertTrue(ow.milestone.contains("3,500"), ow.milestone)
    }

    func testWeekNumbering() {
        let start = date(2026, 11, 29)
        XCTAssertEqual(SeasonCalendar.weekNumber(of: date(2026, 11, 29), seasonStart: start), 0)
        XCTAssertEqual(SeasonCalendar.weekNumber(of: date(2026, 12, 5), seasonStart: start), 0)
        XCTAssertEqual(SeasonCalendar.weekNumber(of: date(2026, 12, 6), seasonStart: start), 1)
        XCTAssertEqual(SeasonCalendar.weekNumber(of: date(2027, 1, 3), seasonStart: date(2026, 12, 1)), 5)
        XCTAssertEqual(SeasonCalendar.startOfWeek(number: 2, seasonStart: start), date(2026, 12, 13))
    }
}
