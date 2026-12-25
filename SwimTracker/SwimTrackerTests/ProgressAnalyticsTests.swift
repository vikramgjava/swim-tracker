import XCTest
import SwiftData
@testable import SwimTracker

final class ProgressAnalyticsTests: XCTestCase {
    private let cal = SeasonCalendar.calendar
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }

    private var profile: AthleteProfile {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 29)
        p.eventDate = date(2027, 9, 25)
        p.goalDate = date(2027, 8, 28)
        p.goalDistance = 3200
        p.currentLongestOverride = 350
        return p
    }
    private var plan: PlanCurve { PlanCurve(profile: profile, phases: SeasonPlanner.generate(profile: profile)) }

    /// Weekly bests for `weeks` weeks starting at the season start, growing by `gain` from `start`.
    private func bests(start: Double, gain: Double, weeks: Int) -> [(week: Date, yards: Double)] {
        (0..<weeks).map { (week: SeasonCalendar.startOfWeek(number: $0, seasonStart: profile.seasonStart), yards: start + gain * Double($0)) }
    }

    func testFasterProgressProjectsEarlierAndIsAhead() {
        let today = date(2027, 1, 31)
        let slow = EnduranceProjection.compute(weeklyBests: bests(start: 350, gain: 30, weeks: 9), plan: plan, profile: profile, today: today)
        let fast = EnduranceProjection.compute(weeklyBests: bests(start: 350, gain: 90, weeks: 9), plan: plan, profile: profile, today: today)
        XCTAssertNotNil(slow.projectedGoalDate)
        XCTAssertNotNil(fast.projectedGoalDate)
        XCTAssertLessThan(fast.projectedGoalDate!, slow.projectedGoalDate!)
        XCTAssertGreaterThan(fast.weeksVersusGoalDate!, slow.weeksVersusGoalDate!)
        XCTAssertEqual(fast.status, .ahead)
        XCTAssertGreaterThan(fast.adaptiveLine(from: today, to: profile.goalDate, goal: 3200).last!.yards,
                             slow.adaptiveLine(from: today, to: profile.goalDate, goal: 3200).last!.yards - 1)
    }

    func testSlowerProgressIsBehindAndLater() {
        let today = date(2027, 3, 28)
        let p = EnduranceProjection.compute(weeklyBests: bests(start: 350, gain: 10, weeks: 17), plan: plan, profile: profile, today: today)
        XCTAssertEqual(p.status, .behind)
        XCTAssertLessThan(p.weeksVersusGoalDate ?? 0, 0)
        XCTAssertTrue(p.summary(goal: 3200).contains("after your goal date"))
    }

    func testNoDataSingleSwimAndDecline() {
        let today = date(2026, 12, 10)
        let none = EnduranceProjection.compute(weeklyBests: [], plan: plan, profile: profile, today: today)
        XCTAssertEqual(none.status, .noData)
        XCTAssertNil(none.projectedGoalDate)

        let single = EnduranceProjection.compute(weeklyBests: [(profile.seasonStart, 300)], plan: plan, profile: profile, today: today)
        XCTAssertEqual(single.currentLevel, 300)
        XCTAssertNil(single.weeklyGain)
        XCTAssertNil(single.projectedGoalDate)

        let declining = EnduranceProjection.compute(weeklyBests: bests(start: 600, gain: -50, weeks: 5), plan: plan, profile: profile, today: date(2027, 1, 3))
        XCTAssertNil(declining.weeklyGain, "a falling trend must not project forever")
        XCTAssertNil(declining.projectedGoalDate)
        XCTAssertFalse(declining.adaptiveLine(from: today, to: profile.goalDate, goal: 3200).isEmpty)
    }

    func testLongGapUsesLastWeeksWithSwimsAndNeverProjectsIntoThePast() {
        let early = bests(start: 350, gain: 50, weeks: 4)
        let today = date(2027, 4, 1)
        let p = EnduranceProjection.compute(weeklyBests: early, plan: plan, profile: profile, today: today)
        if let d = p.projectedGoalDate { XCTAssertGreaterThanOrEqual(d, cal.startOfDay(for: today)) }
        XCTAssertEqual(p.status, .behind)
    }

    func testOneOutlierDoesNotDominateTheLevel() {
        var b = bests(start: 400, gain: 0, weeks: 5)
        b[2].yards = 1500
        let p = EnduranceProjection.compute(weeklyBests: b, plan: plan, profile: profile, today: date(2027, 1, 3))
        XCTAssertLessThan(p.currentLevel!, 800)
    }

    func testPlanCurveGoesThroughMilestones() {
        XCTAssertEqual(plan.value(at: profile.seasonStart), 350, accuracy: 0.1)
        XCTAssertEqual(plan.value(at: date(2028, 1, 1)), 3200, accuracy: 0.1)
        let base = SeasonPlanner.generate(profile: profile).first { $0.kind == .base }!
        XCTAssertEqual(plan.value(at: base.endDate), 1760, accuracy: 1)
    }

    func testTrendTileDelta() {
        let t = TrendTile.make(weekly: [300, 320, nil, 340, 400])
        XCTAssertEqual(t.current, 400)
        XCTAssertEqual(t.previousAverage!, 320, accuracy: 0.01)
        XCTAssertEqual(t.delta!, 80, accuracy: 0.01)
        XCTAssertNil(TrendTile.make(weekly: []).current)
    }

    func testPersonalRecords() {
        let swims = [
            PersonalRecords.Swim(date: date(2026, 12, 1), distance: 1000, minutes: 30, longest: 400, setPaces: [(400, 560)]),
            PersonalRecords.Swim(date: date(2026, 12, 8), distance: 1500, minutes: 40, longest: 1000, setPaces: [(1000, 1300), (100, 110)])
        ]
        let records = PersonalRecords.compute(swims: swims, weeks: [])
        XCTAssertEqual(records.first { $0.title == "Longest continuous" }?.value, "1,000 yd")
        XCTAssertEqual(records.first { $0.title == "Fastest 100 pace" }?.value, "1:50 /100yd")
        XCTAssertEqual(records.first { $0.title == "Fastest 1,000 pace" }?.value, "2:10 /100yd")
    }
}

final class WeekPlannerTests: XCTestCase {
    private let cal = Calendar.current
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 9))! }

    private func metrics(_ p: AthleteProfile, sessions: [SessionPoint] = [], today: Date) -> TrainingMetrics {
        TrainingMetrics.compute(sessions: sessions, workouts: [], profile: p, today: today)
    }

    func testReturningWeekUsesSwimDaysAndShortLongSwim() {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 29)
        let today = date(2026, 11, 29) // Sunday
        let plan = WeekPlanner.plan(profile: p, phase: .rebuild, metrics: metrics(p, today: today), currentLevel: nil, today: today)
        XCTAssertEqual(plan.count, 3)
        let weekdays = plan.map { cal.component(.weekday, from: $0.date) }
        XCTAssertEqual(weekdays, [2, 4, 7]) // Mon, Wed, Sat
        let long = plan.first { $0.kind == .long }!
        XCTAssertEqual(cal.component(.weekday, from: long.date), 7)
        XCTAssertEqual(long.sets.first { $0.type == "Main" }!.distance, 350) // week one = the stated level
        XCTAssertTrue(plan.allSatisfy { $0.totalDistance % 25 == 0 && $0.totalDistance > 0 && !$0.shortVersion.isEmpty })
        XCTAssertTrue(plan.contains { $0.kind == .technique })
    }

    func testNoLongSwimTheDayAfterHeavyLegs() {
        var p = AthleteProfile.default
        p.preferredSwimDays = [2, 4, 7]
        p.heavyLegDays = [6] // Friday legs -> Saturday is off-limits for the long swim
        XCTAssertEqual(WeekPlanner.longSwimDay(days: WeekPlanner.swimDays(profile: p), profile: p), 4)
    }

    func testNeverPlansInThePastAndFillsMissingDays() {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 29)
        p.preferredSwimDays = [2]
        p.swimDaysPerWeek = 3
        let today = date(2026, 12, 2) // Wednesday
        let plan = WeekPlanner.plan(profile: p, phase: .base, metrics: metrics(p, today: today), currentLevel: 600, today: today)
        XCTAssertTrue(plan.allSatisfy { $0.date >= cal.startOfDay(for: today) })
        XCTAssertEqual(WeekPlanner.swimDays(profile: p).count, 3)
    }

    func testProgressingWeekGrowsLongSwim() {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 1)
        let today = date(2026, 12, 6)
        let swims = (0..<10).map { i in
            SessionPoint(date: cal.date(byAdding: .day, value: -i * 3 - 1, to: today)!, durationMinutes: 30, distance: 1000, longestContinuous: 600, longestContinuousSeconds: 800)
        }
        let m = metrics(p, sessions: swims, today: today)
        let plan = WeekPlanner.plan(profile: p, phase: .base, metrics: m, currentLevel: 600, today: today)
        let long = plan.first { $0.kind == .long }!.sets.first { $0.type == "Main" }!.distance
        XCTAssertGreaterThan(long, 600)
    }
}

/// Swim days are free: any days of the week, with one longer swim among them.
final class FlexibleWeekTests: XCTestCase {
    private let cal = Calendar.current
    // Weeks run Sunday to Saturday: Dec 20 to Dec 26, 2026.
    private func dec(_ d: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h))! }

    private var profile: AthleteProfile {
        var p = AthleteProfile.default // swims Mon, Wed, Sat; strength Sun, Tue, Thu; heavy legs Sun
        p.trainingStartDate = dec(7)
        return p
    }

    private func workout(_ day: Date, _ focus: String, _ pieces: [Int], done: Date? = nil, source: WorkoutSource = .builtin) -> Workout {
        let w = Workout(scheduledDate: day, title: focus, totalDistance: pieces.reduce(0, +), focus: focus, effortLevel: "5/10",
                        sets: pieces.map { WorkoutSet(type: "Main", reps: 1, distance: $0, rest: 0, instructions: "") })
        w.source = source.rawValue
        w.isCompleted = done != nil
        w.completedDate = done
        return w
    }
    private func long(_ day: Date, done: Date? = nil) -> Workout { workout(day, "Long swim", [150, 350, 100], done: done) }

    private func swim(_ day: Date, _ yards: Double, longest: Double, minutes: Double = 13, workout: Workout? = nil) -> SwimSession {
        SwimSession(date: day, distance: yards, duration: minutes, workoutId: workout?.id.uuidString,
                    detailedData: WorkoutDetailedData(sets: [], totalDistance: yards, totalDuration: minutes * 60, longestContinuousDistance: longest))
    }

    private func weekdays(_ days: [Date]) -> [Int] { days.map { cal.component(.weekday, from: $0) } }

    // MARK: Suggested days

    func testDaysLeftToSuggest() {
        func days(_ today: Date, settled: Int = 0, long: Bool = false, taken: Set<Date> = []) -> [Int] {
            weekdays(WeekPlanner.openDays(profile: profile, today: today, swimsSettled: settled, hasLong: long, taken: taken))
        }
        XCTAssertEqual(days(dec(20)), [2, 4, 7])
        XCTAssertEqual(days(dec(24), settled: 1, long: true, taken: [dec(24)]), [7], "one more swim makes two")
        XCTAssertEqual(days(dec(24)), [6, 7], "nothing swum yet: a free day before a strength day")
        XCTAssertEqual(days(dec(26)), [7], "never into next week")
        XCTAssertEqual(days(dec(21), settled: 1), [4, 7], "an extra Sunday swim replaces Monday's")
        XCTAssertEqual(days(dec(22), settled: 3, long: true), [])
        XCTAssertEqual(days(dec(22), settled: 3, long: false).count, 1, "the longer swim is always planned")
    }

    // MARK: Building the plan

    @MainActor
    private func generate(_ context: ModelContext, today: Date) throws -> [Workout] {
        let sessions = try context.fetch(FetchDescriptor<SwimSession>()), workouts = try context.fetch(FetchDescriptor<Workout>())
        let m = TrainingMetrics.compute(swimSessions: sessions, workouts: workouts, profile: profile, today: today)
        try WeekPlanner.generate(in: context, profile: profile, phases: SeasonPlanner.generate(profile: profile), metrics: m,
                                 currentLevel: 450, today: today)
        return try context.fetch(FetchDescriptor<Workout>(sortBy: [SortDescriptor(\.scheduledDate)]))
    }

    @MainActor
    private func container() throws -> ModelContainer {
        try ModelContainer(for: SwimSession.self, ChatMessage.self, Workout.self, EnduranceTarget.self, SeasonPhase.self, CoachNote.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @MainActor
    func testRestOfTheWeekCountsWhatWasSwum() throws {
        // Saturday's longer swim was done on Thursday; Monday's and Wednesday's swims weren't.
        let c = try container(), context = c.mainContext
        let saturday = long(dec(26), done: dec(24, 12))
        [saturday, workout(dec(21), "Technique", [600]), workout(dec(23), "Steady intervals", [600]), workout(dec(28), "Technique", [600])].forEach(context.insert)
        context.insert(swim(dec(24, 12), 600, longest: 450, workout: saturday))
        try context.save()

        let open = try generate(context, today: dec(24, 17)).filter { !$0.isCompleted }
        XCTAssertEqual(open.map(\.focus), ["Technique"], "one swim left, not a second longer one")
        XCTAssertEqual(weekdays(open.map(\.scheduledDate)), [7])
        XCTAssertFalse(WeekPlanner.needsPlan(in: context, today: dec(24, 17)))
    }

    @MainActor
    func testNextWeekIsPlannedWholeOnceThisOneIsDone() throws {
        let c = try container(), context = c.mainContext
        let done = [long(dec(26), done: dec(22, 9)), workout(dec(21), "Technique", [600], done: dec(21, 9)), workout(dec(23), "Steady intervals", [600], done: dec(24, 9))]
        for w in done {
            context.insert(w)
            context.insert(swim(w.completedDate!, 600, longest: w.isLongSwim ? 450 : 100, workout: w))
        }
        try context.save()
        XCTAssertTrue(WeekPlanner.needsPlan(in: context, today: dec(24, 17)))
        let open = try generate(context, today: dec(24, 17)).filter { !$0.isCompleted }
        XCTAssertEqual(open.map { cal.component(.day, from: $0.scheduledDate) }, [28, 30, 2])
        XCTAssertEqual(open.filter(\.isLongSwim).count, 1)
    }

    @MainActor
    func testCoachSwimsAreCountedAndKept() throws {
        let c = try container(), context = c.mainContext
        context.insert(workout(dec(22), "Long swim", [600], source: .coach))
        try context.save()
        let all = try generate(context, today: dec(20))
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all.filter(\.isLongSwim).map(\.source), ["coach"])
    }

    @MainActor
    func testASwimThatCoversTheLongerSwimMeansNoSecondOne() throws {
        // Nothing was planned this week, and Monday's swim had a long piece without stopping.
        let c = try container(), context = c.mainContext
        context.insert(swim(dec(21, 7), 1200, longest: 1000, minutes: 33))
        try context.save()
        let open = try generate(context, today: dec(22))
        XCTAssertEqual(weekdays(open.map(\.scheduledDate)), [4, 7])
        XCTAssertEqual(open.filter(\.isLongSwim).count, 0)
    }

    // MARK: Moving a swim

    func testMovingASwimTradesPlaces() {
        let technique = workout(dec(23), "Technique", [600]), longer = long(dec(26))
        let moves = WeekPlanner.move(longer, to: dec(23), among: [technique, longer], today: dec(22))
        XCTAssertEqual(moves.count, 2)
        XCTAssertEqual([longer.scheduledDate, technique.scheduledDate], [dec(23), dec(26)])
        // From a day that has passed there is nothing to trade back to.
        WeekPlanner.move(longer, to: dec(26), among: [technique, longer], today: dec(25))
        XCTAssertEqual([longer.scheduledDate, technique.scheduledDate], [dec(26), dec(26)])
    }

    func testAPassedDayLeavesTheSwimOpen() {
        let monday = workout(dec(21), "Technique", [600]), saturday = long(dec(26))
        XCTAssertTrue(WeekPlanner.isStillOpenThisWeek(monday, today: dec(24)))
        XCTAssertFalse(WeekPlanner.isStillOpenThisWeek(monday, today: dec(27)))
        XCTAssertTrue(WeekPlanner.next(in: [monday, saturday], today: dec(24)) === saturday)
        XCTAssertTrue(WeekPlanner.next(in: [monday, workout(dec(28), "Technique", [600])], today: dec(24)) === monday, "this week before next")

        let strip = WeekStrip.days(workouts: [monday, long(dec(26), done: dec(24, 12))], sessions: [], profile: profile, today: dec(25))
        XCTAssertEqual(strip.map(\.state), [.rest, .rest, .rest, .rest, .done, .rest, .rest], "done shows on the day it was swum")
    }

    // MARK: Matching a swim to the plan

    @MainActor
    func testASwimMatchesAnyOpenWorkoutOfItsWeek() {
        let technique = workout(dec(23), "Technique", [150, 50, 50, 50, 50, 50, 50, 300, 100]), longer = long(dec(26)), nextWeek = long(dec(28))
        let open = [technique, longer, nextWeek]
        func match(_ day: Int, _ yards: Double, _ longest: Double?) -> Workout? {
            AutoImportService.matchPlannedWorkout(for: dec(day, 12), yards: yards, longest: longest, among: open)
        }
        XCTAssertTrue(match(24, 600, 450) === longer, "Saturday's longer swim done on Thursday")
        XCTAssertTrue(match(23, 850, 150) === technique, "its own day first")
        XCTAssertNil(match(25, 300, 300), "too short for anything open")
        XCTAssertTrue(match(24, 400, 100) === technique, "cut short a day late, as before")
        XCTAssertNil(AutoImportService.matchPlannedWorkout(for: dec(24, 12), yards: 600, longest: 100, among: [longer]), "600 yd in short pieces isn't the longer swim")
    }

    // MARK: Keeping the week

    @MainActor
    func testAKeptWeekNeedsTheLongerSwim() {
        func week(_ sessions: [SwimSession], _ workouts: [Workout]) -> WeekRecord? {
            TrainingMetrics.compute(swimSessions: sessions, workouts: workouts, profile: profile, today: dec(26, 20)).currentWeek
        }
        let short = [swim(dec(20, 9), 900, longest: 100, minutes: 25), swim(dec(22, 9), 900, longest: 100, minutes: 25)]
        XCTAssertEqual(week(short, [long(dec(26))])?.kept, false)
        XCTAssertEqual(week(short, [long(dec(26))])?.longSwimDone, false)
        XCTAssertEqual(week(short, [])?.kept, true, "no longer swim was planned, so none is asked for")

        // The longer swim on a strength day, unlinked and never ticked off, plus one other swim.
        let kept = week([short[0], swim(dec(24, 9), 600, longest: 450)], [long(dec(24))])
        XCTAssertEqual(kept?.longSwimDone, true)
        XCTAssertEqual(kept?.kept, true)
    }

    func testMarkingAnotherSwimDoneIsNotTheLongerSwim() {
        let technique = workout(dec(21), "Technique", [900], done: dec(21, 9)), longer = long(dec(26))
        let marked = SwimSession(date: dec(21, 9), distance: 900, duration: 25, workoutId: technique.id.uuidString)
        XCTAssertEqual(LongSwim.marks(for: [marked], workouts: [technique, longer]), [false])
    }

    // MARK: The ramp to the event

    /// Event on Saturday, Sep 25, 2027: the final 12 weeks start on Sunday, Jul 4.
    private func day(_ m: Int, _ d: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: 2027, month: m, day: d, hour: h))! }

    private func openWeek(_ start: Date, _ p: AthleteProfile) -> [WeekPlanner.PlannedSwim] {
        let recent = (1...8).map { SessionPoint(date: cal.date(byAdding: .day, value: -3 * $0, to: start)!, durationMinutes: 50, distance: 2200, longestContinuous: 2000, longestContinuousSeconds: 2700) }
        let m = TrainingMetrics.compute(sessions: recent, workouts: [], profile: p, today: start)
        let phase = SeasonPlanner.currentPhase(in: SeasonPlanner.generate(profile: p), on: start)!.kind
        let days = WeekPlanner.openDays(profile: p, today: start, swimsSettled: 0, hasLong: false, taken: [])
        return WeekPlanner.plan(profile: p, phase: phase, metrics: m, currentLevel: 2000, today: start, openWeek: .init(days: days))
    }

    func testTheFinalTwelveWeeks() {
        XCTAssertEqual(WeekPlanner.finalStretchStart(profile), day(7, 4))
        XCTAssertFalse(WeekPlanner.isFinalStretch(day(7, 3, 20), profile: profile))
        XCTAssertTrue(WeekPlanner.isFinalStretch(day(9, 25, 9), profile: profile))
        XCTAssertFalse(WeekPlanner.isFinalStretch(day(9, 26), profile: profile))
        var two = profile
        two.swimDaysPerWeek = 2
        XCTAssertEqual(WeekPlanner.swimsPerWeek(on: day(7, 3), profile: two), 2)
        XCTAssertEqual(WeekPlanner.swimsPerWeek(on: day(7, 4), profile: two), 3)
    }

    func testFinalStretchWeeksHaveThreeSwimsWithOneInOpenWaterAndOneLong() {
        var two = profile
        two.swimDaysPerWeek = 2
        for p in [profile, two] {
            XCTAssertFalse(openWeek(day(6, 27), p).contains { $0.kind == .openWater }, "not before the final stretch")
            for w in 0..<11 {
                let start = cal.date(byAdding: .day, value: 7 * w, to: day(7, 4))!
                let plan = openWeek(start, p)
                XCTAssertEqual(plan.count, 3, "week \(w)")
                XCTAssertEqual(plan.filter { $0.kind == .openWater }.count, 1, "week \(w)")
                XCTAssertEqual(plan.filter { $0.kind == .long }.count, 1, "week \(w)")
                XCTAssertTrue(plan.allSatisfy { $0.totalDistance % 25 == 0 })
            }
        }
        // The monthly timed test survives: it takes the technique swim's place.
        let weeks = (0..<9).map { openWeek(cal.date(byAdding: .day, value: 7 * $0, to: day(7, 4))!, profile) }
        XCTAssertTrue(weeks.contains { $0.contains { $0.title.hasPrefix(WeekPlanner.testPrefix + "timed") } })
    }

    func testOneFreeDayLeftGoesToOpenWater() {
        let m = TrainingMetrics.compute(sessions: [SessionPoint(date: day(7, 5), durationMinutes: 50, distance: 2200, longestContinuous: 2000, longestContinuousSeconds: 2700)],
                                        workouts: [], profile: profile, today: day(7, 8))
        let plan = WeekPlanner.plan(profile: profile, phase: .build, metrics: m, currentLevel: 2000, today: day(7, 8),
                                    openWeek: .init(days: [day(7, 9), day(7, 10)]))
        XCTAssertEqual(plan.map(\.kind), [.openWater, .long])
    }

    @MainActor
    func testTheEventWeekLeavesTheRaceAlone() throws {
        let c = try container(), context = c.mainContext
        context.insert(swim(day(9, 16, 9), 1500, longest: 1500, minutes: 35))
        try context.save()
        let open = try generate(context, today: day(9, 19))
        XCTAssertFalse(open.isEmpty)
        XCTAssertTrue(open.allSatisfy { $0.scheduledDate < day(9, 24) }, "nothing the day before or on the day")
        XCTAssertFalse(open.contains(where: \.isLongSwim), "the event is the longer swim")
        XCTAssertTrue(try generate(context, today: day(9, 24)).filter { $0.scheduledDate >= day(9, 24) }.isEmpty, "and nothing for the week after")
    }

    func testTheThirdSwimIsOptionalUntilTheFinalStretch() {
        let technique = workout(dec(28), "Technique", [600]), steady = workout(dec(30), "Steady intervals", [600]), longer = long(dec(31))
        let all = [technique, steady, longer]
        func optional(_ week: WeekRecord?, today: Date) -> Set<UUID> { WeekPlanner.optionalSwims(in: all, currentWeek: week, profile: profile, today: today) }
        func record(_ swims: Int, kept: Bool) -> WeekRecord {
            WeekRecord(weekNumber: 3, weekStart: dec(27), swims: swims, qualifyingSwims: swims, totalDistance: 0, longestContinuous: 0,
                       plannedWorkouts: 3, completedWorkouts: 0, kept: kept, longSwimDone: kept)
        }
        XCTAssertEqual(optional(nil, today: dec(24)), [steady.id], "next week")
        XCTAssertEqual(optional(record(1, kept: false), today: dec(29)), [technique.id, steady.id], "the longer swim is the one that's needed")
        XCTAssertEqual(optional(record(2, kept: true), today: dec(29)).count, 3, "a kept week needs nothing more")

        let summer = [workout(day(7, 5), "Technique", [600]), workout(day(7, 7), "Open water", [1000]), long(day(7, 10))]
        XCTAssertTrue(WeekPlanner.optionalSwims(in: summer, currentWeek: nil, profile: profile, today: day(7, 4)).isEmpty)
    }

    @MainActor
    func testAnOpenWaterSwimTicksOffTheOpenWaterWorkout() {
        let technique = workout(day(7, 5), "Technique", [1000]), open = workout(day(7, 7), "Open water", [100, 1000])
        func match(_ openWater: Bool) -> Workout? {
            AutoImportService.matchPlannedWorkout(for: day(7, 5, 9), yards: 1100, longest: 1100, openWater: openWater, among: [technique, open])
        }
        XCTAssertTrue(match(true) === open)
        XCTAssertTrue(match(false) === technique)
    }
}
