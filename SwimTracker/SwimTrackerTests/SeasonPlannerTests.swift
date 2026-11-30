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

@MainActor
final class PlanEditingTests: XCTestCase {
    private let cal = SeasonCalendar.calendar
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }

    func testExtendingAPhasePushesTheNextOneAndStaysContiguous() {
        var profile = AthleteProfile.default
        profile.trainingStartDate = date(2026, 11, 29)
        profile.eventDate = date(2027, 9, 25)
        var phases = SeasonPlanner.generate(profile: profile)
        let baseIndex = phases.firstIndex { $0.kind == .base }!
        phases[baseIndex].endDate = cal.date(byAdding: .day, value: 21, to: phases[baseIndex].endDate)!
        let fixed = SeasonPlanner.makeContiguous(phases, changed: [phases[baseIndex].order])
        for (a, b) in zip(fixed, fixed.dropFirst()) {
            XCTAssertEqual(SeasonCalendar.days(from: a.endDate, to: b.startDate), 1, "\(a.name) -> \(b.name)")
            XCTAssertLessThanOrEqual(b.startDate, b.endDate)
        }
        XCTAssertEqual(fixed[baseIndex].endDate, phases[baseIndex].endDate)
    }

    func testMovingAPhaseStartTrimsThePreviousOne() {
        var profile = AthleteProfile.default
        profile.trainingStartDate = date(2026, 11, 29)
        var phases = SeasonPlanner.generate(profile: profile)
        phases[1].startDate = cal.date(byAdding: .day, value: 14, to: phases[1].startDate)!
        let fixed = SeasonPlanner.makeContiguous(phases, changed: [phases[1].order])
        XCTAssertEqual(SeasonCalendar.days(from: fixed[0].endDate, to: fixed[1].startDate), 1)
        XCTAssertEqual(fixed[1].startDate, phases[1].startDate)
    }

    func testPlannedWorkoutMatchingNeverUsesAFutureDay() {
        let tue = date(2026, 12, 1), wed = date(2026, 12, 2), mon = date(2026, 11, 30)
        XCTAssertNil(AutoImportService.matchPlanned(for: tue, among: [(wed, "wed")]))
        XCTAssertEqual(AutoImportService.matchPlanned(for: tue, among: [(wed, "wed"), (tue, "tue")]), "tue")
        XCTAssertEqual(AutoImportService.matchPlanned(for: tue, among: [(mon, "mon")]), "mon")
    }
}

@MainActor
final class CoachPlanToolTests: XCTestCase {
    private func plan() -> [PhaseSpec] {
        var profile = AthleteProfile.default
        profile.trainingStartDate = SeasonCalendar.calendar.date(from: DateComponents(year: 2026, month: 11, day: 29))!
        profile.eventDate = SeasonCalendar.calendar.date(from: DateComponents(year: 2027, month: 9, day: 25))!
        return SeasonPlanner.generate(profile: profile)
    }

    func testValidEditMovesNeighbours() {
        let result = AnthropicService.applyPlanChanges([["phase": "Base", "end_date": "2027-05-29"]], to: plan())
        guard case .success(let (specs, names)) = result else { return XCTFail("expected success") }
        XCTAssertEqual(names, ["Base"])
        let build = specs.first { $0.kind == .build }!
        XCTAssertEqual(CoachPromptBuilder.iso(build.startDate), "2027-05-30")
    }

    func testEditThatBreaksOrderIsRejected() {
        let result = AnthropicService.applyPlanChanges([["phase": "Build", "start_date": "2026-11-01", "end_date": "2026-11-10"]], to: plan())
        guard case .failure = result else { return XCTFail("expected rejection") }
    }

    func testBackwardsDatesRejectedAndJunkIgnored() {
        guard case .failure = AnthropicService.applyPlanChanges([["phase": "Base", "start_date": "2027-03-01", "end_date": "2027-02-01"]], to: plan()) else {
            return XCTFail("expected rejection")
        }
        guard case .success(let (_, names)) = AnthropicService.applyPlanChanges([["phase": 42], ["nonsense": true]], to: plan()) else {
            return XCTFail("junk should be ignored")
        }
        XCTAssertTrue(names.isEmpty)
    }

    func testUnreadableProfileIsKeptNotOverwritten() {
        let suite = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let junk = Data("not json".utf8)
        defaults.set(junk, forKey: ProfileStore.storageKey)
        let store = ProfileStore(defaults: defaults)
        XCTAssertEqual(store.profile.eventName, AthleteProfile.default.eventName)
        XCTAssertEqual(defaults.data(forKey: ProfileStore.storageKey + ".unreadable"), junk)
        XCTAssertEqual(defaults.data(forKey: ProfileStore.storageKey), junk)
    }

    func testWrongFieldTypeFallsBackPerField() throws {
        let json = #"{"eventName":"X","poolLength":"twenty-five","goalDistance":2500}"#
        let p = try JSONDecoder().decode(AthleteProfile.self, from: Data(json.utf8))
        XCTAssertEqual(p.eventName, "X")
        XCTAssertEqual(p.goalDistance, 2500)
        XCTAssertEqual(p.poolLength, 25)
    }
}
