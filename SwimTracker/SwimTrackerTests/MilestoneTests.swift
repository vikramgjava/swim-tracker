import XCTest
import SwiftUI
@testable import SwimTracker

final class MilestoneTests: XCTestCase {
    private let cal = Calendar.current
    private func daysAgo(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: .now)! }
    private func swim(_ ago: Int, longest: Double, minutes: Double = 30, ow: Bool = false, temp: Double? = nil, test: Bool = false,
                      distance: Double? = nil, reasons: Set<StopReason> = []) -> MilestoneSwim {
        MilestoneSwim(date: daysAgo(ago), distance: distance ?? longest * 2, minutes: minutes, longest: longest,
                      longestMinutes: longest / 100 * 2.2, isOpenWater: ow, waterTempF: temp, isTimeTrial: test, reasons: reasons)
    }

    func testBadges() {
        let swims = [swim(30, longest: 450), swim(20, longest: 520), swim(10, longest: 1100, test: true), swim(5, longest: 800, ow: true)]
        let b = Badges.compute(swims: swims, weeks: [])
        XCTAssertNotNil(b.first { $0.title == "First 500 yd" }?.earnedOn)
        XCTAssertNotNil(b.first { $0.title == "First 1,000 yd" }?.earnedOn)
        XCTAssertNil(b.first { $0.title == "First mile" }?.earnedOn)
        XCTAssertNotNil(b.first { $0.title == "First timed test" }?.earnedOn)
        XCTAssertNotNil(b.first { $0.title == "First open water" }?.earnedOn)
    }

    func testReadiness() {
        var profile = AthleteProfile.default
        profile.qualifyingMinutesPerMile = 40
        let swims = [
            swim(40, longest: 2700, minutes: 70),
            swim(30, longest: 600, minutes: 20, ow: true, temp: 58, distance: 1800),
            swim(20, longest: 600, ow: true, temp: 60),
            swim(10, longest: 1000, minutes: 20, test: true, distance: 1000)
        ]
        let items = RaceReadiness.items(swims: swims, profile: profile, phases: SeasonPlanner.generate(profile: profile))
        XCTAssertTrue(items.first { $0.title.hasPrefix("Race distance") }!.done)
        XCTAssertTrue(items.first { $0.title.hasPrefix("Mile under") }!.done) // 20 min / 1000 yd → ~37.3 min mile
        XCTAssertFalse(items.first { $0.title.contains("open water swims") }!.done)
        XCTAssertTrue(items.first { $0.title.hasPrefix("2 cold") }!.done)
        XCTAssertTrue(items.first { $0.title.hasPrefix("A practice mile") }!.done)
    }

    func testRecapOfLastWeek() {
        let lastWeekStart = cal.date(byAdding: .day, value: -7, to: SeasonCalendar.weekStart(for: .now))!
        let mid = cal.date(byAdding: .day, value: 2, to: lastWeekStart)!
        let swims = [
            MilestoneSwim(date: mid, distance: 1000, minutes: 30, longest: 500, longestMinutes: 11, isOpenWater: false, waterTempF: nil, isTimeTrial: false, reasons: [.breath]),
            MilestoneSwim(date: cal.date(byAdding: .day, value: 1, to: mid)!, distance: 1200, minutes: 35, longest: 550, longestMinutes: 12, isOpenWater: false, waterTempF: nil, isTimeTrial: false, reasons: [.breath, .arms])
        ]
        let r = WeeklyRecap.make(swims: swims, weeks: [], records: [], plannedNextWeek: 3)!
        XCTAssertTrue(r.kept)
        XCTAssertEqual(r.swims, 2)
        XCTAssertEqual(r.yards, 2200)
        XCTAssertEqual(r.longest, 550)
        XCTAssertEqual(r.topStopReason, "Breath")
        XCTAssertTrue(r.headline.hasPrefix("Week kept"))
    }

    func testTestWeekAndVariedFormats() {
        XCTAssertTrue(WeekPlanner.isTestWeek(3))
        XCTAssertFalse(WeekPlanner.isTestWeek(4))
        var p = AthleteProfile.default
        p.trainingStartDate = cal.date(byAdding: .day, value: -21, to: SeasonCalendar.weekStart(for: .now))! // week 3 now
        let today = cal.startOfDay(for: .now)
        let sessions = (1...6).map { SessionPoint(date: cal.date(byAdding: .day, value: -$0 * 3, to: today)!, durationMinutes: 30, distance: 1000, longestContinuous: 600, longestContinuousSeconds: 800) }
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: p, today: today)
        let plan = WeekPlanner.plan(profile: p, phase: .base, metrics: m, currentLevel: 600, today: today)
        XCTAssertTrue(plan.contains { $0.title.hasPrefix("Test: ") } || plan.isEmpty)
    }
}

/// The Dashboard's "On Track?" verdict.
@MainActor
final class RaceDayCheckTests: XCTestCase {
    private let cal = SeasonCalendar.calendar
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }

    private var profile: AthleteProfile {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 12, 6, 0)
        p.eventDate = date(2027, 9, 25, 0)
        p.goalDate = date(2027, 8, 28, 0)
        p.minimumWeekSwims = 2
        return p
    }

    private func swim(_ d: Date, longest: Double, minutes: Double = 30, openWater: Bool = false, tempF: Double? = nil, trial: Bool = false,
                      distance: Double? = nil) -> MilestoneSwim {
        MilestoneSwim(date: d, distance: distance ?? max(longest, 800), minutes: minutes, longest: longest, longestMinutes: nil, isOpenWater: openWater,
                      waterTempF: tempF, isTimeTrial: trial, reasons: [])
    }

    /// Two swims in each week listed in `kept`, growing by `gain` a week.
    private func season(kept: [Int], start: Double, gain: Double) -> [MilestoneSwim] {
        kept.flatMap { n -> [MilestoneSwim] in
            let week = SeasonCalendar.startOfWeek(number: n, seasonStart: profile.seasonStart)
            return [1, 3].map { swim(cal.date(byAdding: .hour, value: $0 * 24 + 9, to: week)!, longest: start + gain * Double(n)) }
        }
    }

    /// `longSwim`: a longer swim is planned this week and none of the swims did it.
    private func check(_ swims: [MilestoneSwim], today: Date, profile p: AthleteProfile? = nil, longSwim: Bool = false) -> RaceDayCheck {
        let p = p ?? profile
        let phases = SeasonPlanner.generate(profile: p)
        let points = swims.map { SessionPoint(date: $0.date, durationMinutes: $0.minutes, distance: $0.distance, longestContinuous: $0.longest,
                                              isOpenWater: $0.isOpenWater, isLongSwim: longSwim ? false : nil) }
        let workouts = longSwim ? [WorkoutPoint(date: today, isCompleted: false, distance: 900, isLongSwim: true)] : []
        let snapshot = ProgressSnapshot.make(sessions: points, workouts: workouts, profile: p, phases: phases, today: today)
        return RaceDayCheck.make(swims: swims, snapshot: snapshot, profile: p, phases: phases, today: today)
    }

    private func row(_ c: RaceDayCheck, _ k: RaceDayCheck.Row.Kind) -> RaceDayCheck.Row { c.rows.first { $0.kind == k }! }

    func testAheadOfPlanWithoutKeptWeeksIsTooEarlyNotOnTrack() {
        // One short swim on Thursday of week 3: 450 yd beats the plan, but no week is kept.
        let c = check([swim(date(2026, 12, 24), longest: 450, minutes: 13, distance: 600)], today: date(2026, 12, 24, 16))
        XCTAssertEqual(c.verdict, .tooEarly)
        XCTAssertEqual(c.detail, "Earliest is Jan 16, if this week counts.")
        XCTAssertEqual(row(c, .distance).state, .good)
        XCTAssertEqual(row(c, .consistency).value, "0 of 4 weeks")
        XCTAssertEqual(row(c, .consistency).detail, "2 more swims keep this week.")
        XCTAssertEqual(row(c, .openWater).detail, "Not due yet. Starts in May.")
    }

    func testAWeekThatCanNoLongerBeKeptMovesTheEarliestDate() {
        // Saturday with two swims still needed.
        let c = check([], today: date(2026, 12, 26))
        XCTAssertEqual(c.detail, "Earliest is Jan 23.")
        // Already kept this week: three more weeks to go.
        let kept = check(season(kept: [2], start: 400, gain: 0), today: date(2026, 12, 25))
        XCTAssertEqual(kept.detail, "Earliest is Jan 16.")
        XCTAssertEqual(row(kept, .consistency).value, "1 of 4 weeks")
    }

    func testEnoughSwimsWithoutTheLongerOneStillNeedsIt() {
        let c = check(season(kept: [2], start: 400, gain: 0), today: date(2026, 12, 24), longSwim: true)
        XCTAssertEqual(row(c, .consistency).value, "0 of 4 weeks")
        XCTAssertEqual(row(c, .consistency).detail, "The longer swim keeps this week.")
        XCTAssertEqual(c.detail, "Earliest is Jan 16, if this week counts.")
    }

    func testTwoSwimsLeftIncludingTheLongerOne() {
        let c = check([], today: date(2026, 12, 24), longSwim: true)
        XCTAssertEqual(row(c, .consistency).detail, "2 more swims keep this week, one of them the longer swim.")
        // One swim done, not the longer one: the last swim has to be it.
        let one = check([swim(date(2026, 12, 21), longest: 200)], today: date(2026, 12, 24), longSwim: true)
        XCTAssertEqual(row(one, .consistency).detail, "The longer swim keeps this week.")
    }

    func testOnSaturdayTheLongerSwimAloneCanStillKeepTheWeek() {
        let c = check(season(kept: [2], start: 400, gain: 0), today: date(2026, 12, 26), longSwim: true)
        XCTAssertEqual(row(c, .consistency).detail, "The longer swim keeps this week.")
        XCTAssertEqual(c.detail, "Earliest is Jan 16, if this week counts.")
        // Two swims don't fit in one day.
        XCTAssertEqual(check([], today: date(2026, 12, 26), longSwim: true).detail, "Earliest is Jan 23.")
    }

    func testBeforeTrainingStarts() {
        let c = check([], today: date(2026, 12, 1))
        XCTAssertEqual(c.verdict, .tooEarly)
        XCTAssertEqual(c.detail, "Training starts Dec 6.")
    }

    func testSteadySeasonIsOnTrack() {
        let c = check(season(kept: Array(0..<17), start: 350, gain: 80), today: date(2027, 4, 10))
        XCTAssertEqual(c.verdict, .onTrack)
        XCTAssertGreaterThanOrEqual(c.projectedYards!, profile.eventDistanceYards)
        XCTAssertEqual(row(c, .consistency).value, "4 of 4 weeks")
        XCTAssertEqual(row(c, .pace).state, .pending, "an untested pace in April is not a failure")
    }

    func testMissedWeeksPutItAtRiskEvenWithTheDistance() {
        // Long swims already at race distance, then the last three weeks missed.
        let c = check(season(kept: Array(0..<14), start: 1600, gain: 100), today: date(2027, 4, 10))
        XCTAssertEqual(c.verdict, .atRisk)
        XCTAssertEqual(c.headline, "Missed weeks are the risk now.")
        XCTAssertEqual(row(c, .consistency).state, .attention)
    }

    func testSlowGrowthIsAtRiskAndSaysHowFarItGets() {
        let c = check(season(kept: Array(0..<17), start: 400, gain: 10), today: date(2027, 4, 10))
        XCTAssertEqual(c.verdict, .atRisk)
        XCTAssertEqual(c.headline, "Your distance is growing too slowly.")
        XCTAssertLessThan(c.projectedYards!, profile.eventDistanceYards)
    }

    func testTooEarlyDoesNotLastForever() {
        let c = check(season(kept: [0, 4], start: 400, gain: 50), today: date(2027, 3, 1))
        XCTAssertEqual(c.verdict, .atRisk, "two kept weeks in twelve is an answer")
    }

    func testTravelWeeksAreNotHeldAgainstConsistency() {
        var p = profile
        let start = SeasonCalendar.startOfWeek(number: 15, seasonStart: p.seasonStart)
        p.trips = [Trip(start: start, end: cal.date(byAdding: .day, value: 13, to: start)!)]
        let c = check(season(kept: Array(0..<15), start: 350, gain: 90), today: date(2027, 4, 4), profile: p)
        XCTAssertEqual(row(c, .consistency).value, "4 of 4 weeks")
    }

    func testSlowPaceAndOverdueOpenWater() {
        var swims = season(kept: Array(0..<17), start: 350, gain: 80)
        swims.append(swim(date(2027, 4, 1), longest: 900, minutes: 30, trial: true, distance: 1000)) // about 56 min a mile
        XCTAssertEqual(check(swims, today: date(2027, 4, 10)).headline, "You are slower than the cut-off.")

        var late = season(kept: Array(0..<34), start: 700, gain: 80)
        late.append(swim(date(2027, 7, 1), longest: 1000, minutes: 18, trial: true, distance: 1000))
        let c = check(late, today: date(2027, 7, 30))
        XCTAssertEqual(c.headline, "Open water practice is overdue.")
        XCTAssertEqual(row(c, .pace).state, .good)
    }

    func testLastSeasonsSwimsDoNotCount() {
        let old = swim(date(2026, 5, 1), longest: 2000, minutes: 35, openWater: true, tempF: 58, trial: true, distance: 2000)
        let c = check([old], today: date(2026, 12, 24))
        XCTAssertEqual(row(c, .pace).value, "Not tested")
        XCTAssertEqual(row(c, .openWater).value, "0 of 4 swims")
    }

    func testEventPassed() {
        XCTAssertEqual(check([], today: date(2027, 10, 1)).verdict, .eventPassed)
    }

    // MARK: The Coach tab and chat give the card's answer

    private func coach(_ swims: [MilestoneSwim], today: Date) -> (check: RaceDayCheck, verdict: CoachVerdict, prompt: String) {
        let p = profile
        let phases = SeasonPlanner.generate(profile: p)
        let sessions = swims.map { s -> SwimSession in
            SwimSession(date: s.date, distance: s.distance, duration: s.minutes,
                        detailedData: WorkoutDetailedData(sets: [], totalDistance: s.distance, totalDuration: s.minutes * 60,
                                                          longestContinuousDistance: s.longest))
        }
        let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(sessions, workouts: []), workouts: [], profile: p, phases: phases, today: today)
        let check = RaceDayCheck.make(swims: sessions.map(MilestoneSwim.init), snapshot: snapshot, profile: p, phases: phases, today: today)
        let context = CoachContext(profile: p, phases: phases, notes: [], metrics: snapshot.metrics, today: today,
                                   projection: snapshot.projection, raceDay: check)
        return (check, CoachVerdict.make(snapshot: snapshot, sessions: sessions, profile: p, phases: phases, today: today),
                CoachPromptBuilder.systemPrompt(context))
    }

    func testCoachAgreesWhenTooEarly() {
        let c = coach([swim(date(2026, 12, 24), longest: 450, minutes: 13, distance: 600)], today: date(2026, 12, 24, 16))
        XCTAssertEqual(c.check.verdict, .tooEarly)
        XCTAssertEqual(c.verdict.headline, "Too early to tell. No verdict before 4 kept weeks.")
        XCTAssertEqual(c.verdict.detail, c.check.detail)
        XCTAssertEqual(c.verdict.tint, .secondary)
        XCTAssertTrue(c.prompt.contains("in the app: Too early to tell. \(c.check.headline) \(c.check.detail)"))
    }

    func testCoachAgreesWhenOnTrack() {
        let c = coach(season(kept: Array(0..<17), start: 350, gain: 80), today: date(2027, 4, 10))
        XCTAssertEqual(c.check.verdict, .onTrack)
        XCTAssertEqual(c.verdict.headline, c.check.headline)
        XCTAssertTrue(c.verdict.detail.hasPrefix(c.check.detail + " Up "), c.verdict.detail)
        XCTAssertEqual(c.verdict.tint, .accentColor)
        XCTAssertTrue(c.prompt.contains("in the app: On track. \(c.check.headline)"))
    }

    func testCoachAgreesWhenAtRisk() {
        let slow = coach(season(kept: Array(0..<17), start: 400, gain: 10), today: date(2027, 4, 10))
        XCTAssertEqual(slow.check.verdict, .atRisk)
        XCTAssertEqual(slow.verdict.headline, "Your distance is growing too slowly.")
        XCTAssertTrue(slow.verdict.detail.hasPrefix(slow.check.detail), slow.verdict.detail)
        XCTAssertEqual(slow.verdict.tint, .behind)
        XCTAssertTrue(slow.prompt.contains("in the app: At risk. \(slow.check.headline)"))

        // The distance is there but weeks were missed: no yards sentence after a line about consistency.
        let missed = coach(season(kept: Array(0..<14), start: 1600, gain: 100), today: date(2027, 4, 10))
        XCTAssertEqual(missed.verdict.headline, "Missed weeks are the risk now.")
        XCTAssertEqual(missed.verdict.detail, missed.check.detail)
    }

    func testCoachKeepsItsSpecialCasesFirst() {
        XCTAssertTrue(coach([], today: date(2026, 12, 1)).verdict.headline.hasPrefix("Training starts "))
        XCTAssertEqual(coach([], today: date(2026, 12, 24)).verdict.headline, "Fresh start.")
    }

    func testNoSwimsLateInTheSeasonIsNotAFreshStart() {
        let c = coach([], today: date(2027, 3, 1))
        XCTAssertEqual(c.check.verdict, .atRisk)
        XCTAssertEqual(c.verdict.headline, c.check.headline)
        XCTAssertEqual(c.verdict.detail, c.check.detail)
    }

    func testFreshStartUsesTheAthletesOwnMinimumAndTheLongerSwim() {
        let today = date(2026, 12, 24)
        func detail(minimum: Int, longSwim: Bool) -> String {
            var p = profile
            p.minimumWeekSwims = minimum
            let phases = SeasonPlanner.generate(profile: p)
            let workouts = longSwim ? [WorkoutPoint(date: today, isCompleted: false, distance: 900, isLongSwim: true)] : []
            let snapshot = ProgressSnapshot.make(sessions: [], workouts: workouts, profile: p, phases: phases, today: today)
            let v = CoachVerdict.make(snapshot: snapshot, sessions: [], profile: p, phases: phases, today: today)
            XCTAssertEqual(v.headline, "Fresh start.")
            // The same words as the card's Consistency row.
            let card = RaceDayCheck.make(swims: [], snapshot: snapshot, profile: p, phases: phases, today: today)
            XCTAssertTrue(v.detail.hasSuffix(row(card, .consistency).detail), v.detail)
            return v.detail
        }
        XCTAssertEqual(detail(minimum: 2, longSwim: true), "Week 3 of your season. 2 more swims keep this week, one of them the longer swim.")
        XCTAssertEqual(detail(minimum: 3, longSwim: true), "Week 3 of your season. 3 more swims keep this week, one of them the longer swim.")
        XCTAssertEqual(detail(minimum: 3, longSwim: false), "Week 3 of your season. 3 more swims keep this week.")
        XCTAssertEqual(detail(minimum: 1, longSwim: true), "Week 3 of your season. The longer swim keeps this week.")
    }

    // MARK: Charts and the coach's inputs follow the card

    private func chart(_ c: RaceDayCheck, profile p: AthleteProfile) -> LongestSwimChart {
        LongestSwimChart(swims: [], phases: SeasonPlanner.generate(profile: p), profile: p, projection: c.drawableProjection)
    }

    func testProjectedLineEndsAtTheVerdictsYardsWithTravel() throws {
        let today = date(2027, 4, 10)
        var ends: [Double] = []
        for travelWeeks in [0, 2, 4] {
            var p = profile
            p.expectedTravelWeeksPerQuarter = travelWeeks
            let c = check(season(kept: Array(0..<17), start: 400, gain: 40), today: today, profile: p)
            let line = chart(c, profile: p).projectedLine(today: today)
            let end = try XCTUnwrap(line.last)
            XCTAssertEqual(end.date, p.eventDate)
            XCTAssertEqual(end.yards, try XCTUnwrap(c.projectedYards), accuracy: 0.001)
            XCTAssertLessThan(end.yards, p.projectionCap, "below the cap, or travel could not show")
            ends.append(end.yards)
        }
        XCTAssertGreaterThan(ends[0], ends[1])
        XCTAssertGreaterThan(ends[1], ends[2])
    }

    func testProjectedLineAgreesWhenCappedFlatOrLongerThanTheGoal() throws {
        let today = date(2027, 4, 10)
        var shortGoal = profile
        shortGoal.goalDistance = 2000 // the crossing is longer than the pool goal
        for (gain, p) in [(120.0, profile), (0, profile), (120, shortGoal)] {
            let c = check(season(kept: Array(0..<17), start: 400, gain: gain), today: today, profile: p)
            XCTAssertEqual(try XCTUnwrap(chart(c, profile: p).projectedLine(today: today).last).yards, try XCTUnwrap(c.projectedYards), accuracy: 0.001)
        }
    }

    func testLineReachesTheGoalOnTheVerdictsGoalDate() throws {
        let today = date(2027, 4, 10)
        let c = check(season(kept: Array(0..<17), start: 350, gain: 80), today: today)
        let p = try XCTUnwrap(c.drawableProjection)
        let goalDay = try XCTUnwrap(p.projectedGoalDate)
        let dayBefore = cal.date(byAdding: .day, value: -1, to: goalDay)!
        XCTAssertEqual(try XCTUnwrap(p.yards(on: goalDay, from: today, cap: 3200)), 3200, accuracy: 12, "goal dates are whole days")
        XCTAssertLessThan(try XCTUnwrap(p.yards(on: dayBefore, from: today, cap: 3200)), 3200)
    }

    func testNoProjectionOrGoalDateWhileTooEarly() {
        // Growing fast enough for a goal date, but only three kept weeks.
        let c = coach(season(kept: [0, 1, 2], start: 350, gain: 80), today: date(2026, 12, 25))
        XCTAssertEqual(c.check.verdict, .tooEarly)
        XCTAssertNil(c.check.drawableProjection)
        let longest = chart(c.check, profile: profile)
        let line = longest.projectedLine(today: date(2026, 12, 25))
        XCTAssertTrue(line.isEmpty)
        XCTAssertFalse(longest.legend(projected: !line.isEmpty).contains { $0.label == "Projected" })
        XCTAssertTrue(longest.legend(projected: true).contains { $0.label == "Projected" })
        XCTAssertTrue(EnduranceProgressionSection(sessions: [], raceDay: c.check).chartData.allSatisfy { $0.projected == nil })
        XCTAssertEqual(c.check.sentence, "Too early to tell. No verdict before 4 kept weeks. Earliest is Jan 2.")
        for text in [c.check.sentence, c.prompt] { XCTAssertFalse(text.contains("At this rate"), text) }
        XCTAssertTrue(c.prompt.contains("- Projection: too early to give one."))
    }

    func testProjectionReturnsOnceThereIsAVerdict() {
        let c = coach(season(kept: Array(0..<17), start: 350, gain: 80), today: date(2027, 4, 10))
        XCTAssertNotNil(c.check.drawableProjection)
        XCTAssertTrue(EnduranceProgressionSection(sessions: [], raceDay: c.check).chartData.contains { $0.projected != nil })
        XCTAssertTrue(c.prompt.contains("- Projection: At this rate"))
        XCTAssertNil(check([], today: date(2027, 10, 1)).drawableProjection, "nothing to project after the event")
    }

    /// CHART_SNAPSHOT_DIR saves PNGs of both charts while it is too early and once there is a verdict.
    func testProjectionChartsRender() {
        for (name, weeksAgo, gain) in [("early", 2, 60.0), ("verdict", 12, 45)] {
            var p = AthleteProfile.default
            p.trainingStartDate = cal.date(byAdding: .day, value: -7 * weeksAgo, to: SeasonCalendar.weekStart(for: .now))!
            p.eventDate = cal.date(byAdding: .day, value: 200, to: cal.startOfDay(for: .now))!
            p.goalDate = cal.date(byAdding: .day, value: 172, to: cal.startOfDay(for: .now))!
            let phases = SeasonPlanner.generate(profile: p)
            let sessions = (0..<weeksAgo).flatMap { n in
                [1, 3].map { d -> SwimSession in
                    let day = cal.date(byAdding: .hour, value: d * 24 + 9, to: SeasonCalendar.startOfWeek(number: n, seasonStart: p.seasonStart))!
                    return SwimSession(date: day, distance: 1000, duration: 35,
                                       detailedData: WorkoutDetailedData(sets: [], totalDistance: 1000, totalDuration: 2100,
                                                                         longestContinuousDistance: 350 + gain * Double(n)))
                }
            }
            let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(sessions, workouts: []), workouts: [], profile: p, phases: phases)
            let c = RaceDayCheck.make(swims: sessions.map(MilestoneSwim.init), snapshot: snapshot, profile: p, phases: phases)
            XCTAssertEqual(c.drawableProjection == nil, name == "early")
            let saved = ProfileStore.shared.profile
            ProfileStore.shared.profile = p
            defer { ProfileStore.shared.profile = saved }
            let view = VStack(alignment: .leading, spacing: 20) {
                Text(c.sentence).font(.headline)
                LongestSwimChart(swims: ChartSwim.build(from: sessions), phases: phases, profile: p, projection: c.drawableProjection)
                EnduranceProgressionSection(sessions: sessions, raceDay: c, phases: phases)
            }
            let r = ImageRenderer(content: view.frame(width: 370).padding().background(Color.white))
            r.scale = 2
            XCTAssertNotNil(r.uiImage, name)
            if let dir = ProcessInfo.processInfo.environment["CHART_SNAPSHOT_DIR"], let data = r.uiImage?.pngData() {
                try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("projection_\(name).png"))
            }
        }
    }

    /// CHART_SNAPSHOT_DIR saves PNGs of the card in each state.
    func testCardRenders() {
        let today = check([swim(date(2026, 12, 24), longest: 450, minutes: 13, distance: 600)], today: date(2026, 12, 24, 16))
        let good = check(season(kept: Array(0..<17), start: 350, gain: 80), today: date(2027, 4, 10))
        let slipping = check(season(kept: Array(0..<10) + [13], start: 400, gain: 30), today: date(2027, 4, 10))
        for (name, c) in [("today", today), ("good", good), ("slipping", slipping)] {
            let r = ImageRenderer(content: OnTrackCard(check: c).frame(width: 370).padding().background(Color.black).environment(\.colorScheme, .dark))
            r.scale = 2
            XCTAssertNotNil(r.uiImage, name)
            if let dir = ProcessInfo.processInfo.environment["CHART_SNAPSHOT_DIR"], let data = r.uiImage?.pngData() {
                try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ontrack_\(name).png"))
            }
        }
    }
}
