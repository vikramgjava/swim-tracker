import XCTest
import SwiftData
@testable import SwimTracker

final class TrainingMetricsTests: XCTestCase {
    private let cal = SeasonCalendar.calendar
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }
    private var profile: AthleteProfile {
        var p = AthleteProfile.default
        p.trainingStartDate = date(2026, 11, 29)   // Sunday
        p.minimumWeekSwims = 2
        p.minimumSwimMinutes = 20
        p.currentLongestOverride = 350
        return p
    }
    private func swim(_ d: Date, minutes: Double = 30, longest: Double = 300) -> SessionPoint {
        SessionPoint(date: d, durationMinutes: minutes, distance: longest * 2, longestContinuous: longest, longestContinuousSeconds: longest / 25 * 30)
    }

    func testAdviceRules() {
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 0), .onTrack)
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 1), .repeatLastWeek)
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 2), .stepBack(percent: 20))
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 3), .stepBack(percent: 20))
        XCTAssertEqual(TrainingMetrics.advice(forConsecutiveMissedWeeks: 5), .stepBack(percent: 30))
    }

    func testKeptWeekNeedsTwoSwimsOfTwentyMinutes() {
        XCTAssertTrue(TrainingMetrics.weekIsKept(swims: [swim(.now), swim(.now)], profile: profile))
        XCTAssertFalse(TrainingMetrics.weekIsKept(swims: [swim(.now), swim(.now, minutes: 15)], profile: profile))
        XCTAssertFalse(TrainingMetrics.weekIsKept(swims: [swim(.now)], profile: profile))
    }

    func testPlannedSwimCountsEvenWhenShort() {
        func short(_ yards: Double, planned: Double?) -> SessionPoint {
            var s = SessionPoint(date: .now, durationMinutes: 13, distance: yards, longestContinuous: 450, longestContinuousSeconds: 600)
            s.plannedYards = planned
            return s
        }
        XCTAssertTrue(TrainingMetrics.counts(short(600, planned: 750), profile: profile), "80% of the plan counts")
        XCTAssertTrue(TrainingMetrics.counts(short(599.6, planned: 750), profile: profile), "rounding never costs a swim")
        XCTAssertFalse(TrainingMetrics.counts(short(575, planned: 750), profile: profile))
        XCTAssertFalse(TrainingMetrics.counts(short(600, planned: nil), profile: profile), "short and unplanned")
        XCTAssertFalse(TrainingMetrics.counts(short(600, planned: 0), profile: profile))
        XCTAssertTrue(TrainingMetrics.weekIsKept(swims: [short(750, planned: 750), short(700, planned: 700)], profile: profile))
    }

    func testPlannedYardsUsesLinkThenSameDayAndNeverTwice() {
        let d = date(2026, 12, 26)
        func workout(_ day: Date, _ yards: Int) -> Workout {
            Workout(scheduledDate: day, title: "Swim", totalDistance: yards, focus: "Long swim", effortLevel: "5/10")
        }
        let friday = workout(date(2026, 12, 25), 700), saturday = workout(d, 750)
        let late = SwimSession(date: d, distance: 600, duration: 13, workoutId: friday.id.uuidString)
        let first = SwimSession(date: d, distance: 600, duration: 13)
        let second = SwimSession(date: d, distance: 600, duration: 13)
        XCTAssertEqual(SwimCount.plannedYards(for: [late, first, second], workouts: [friday, saturday]), [700, 750, nil])
    }

    // MARK: Planned swims done on another day of the week

    private func planned(_ day: Date, _ yards: Int, done: Bool = true) -> Workout {
        let w = Workout(scheduledDate: day, title: "First longer swim", totalDistance: yards, focus: "Long swim", effortLevel: "5/10")
        w.isCompleted = done
        return w
    }

    @MainActor
    func testSaturdaySwimDoneOnThursdayCounts() {
        // Thu Dec 24, 2026: 600 yd in 13 min, the swim planned for Sat Dec 26 (150 + 350 + 100), with no link.
        let thursday = SwimSession(date: date(2026, 12, 24), distance: 600, duration: 13)
        let saturday = planned(date(2026, 12, 26, 9), 600)
        saturday.sets = [150, 350, 100].map { WorkoutSet(type: "Main", reps: 1, distance: $0, rest: 0, instructions: "") }
        let m = TrainingMetrics.compute(swimSessions: [thursday], workouts: [saturday], profile: profile, today: date(2026, 12, 24, 17))
        XCTAssertEqual(m.currentWeek?.completedWorkouts, 1)
        XCTAssertEqual(m.currentWeek?.qualifyingSwims, 1)
    }

    func testWeekFallbackNeedsACompletedWorkoutFromTheSameWeek() {
        let thursday = SwimSession(date: date(2026, 12, 24), distance: 600, duration: 13)
        XCTAssertEqual(SwimCount.plannedYards(for: [thursday], workouts: [planned(date(2026, 12, 26), 600, done: false)]), [nil])
        // Weeks run Sunday to Saturday: Dec 19 and Dec 27 are the weeks either side.
        XCTAssertEqual(SwimCount.plannedYards(for: [thursday], workouts: [planned(date(2026, 12, 19), 600), planned(date(2026, 12, 27), 600)]), [nil])
    }

    func testWeekFallbackUsesEachWorkoutOnceWhateverTheOrder() {
        let monday = SwimSession(date: date(2026, 12, 21), distance: 500, duration: 12)
        let thursday = SwimSession(date: date(2026, 12, 24), distance: 600, duration: 13)
        let friday = SwimSession(date: date(2026, 12, 25), distance: 700, duration: 14)
        let onFriday = planned(date(2026, 12, 25), 700), saturday = planned(date(2026, 12, 26), 600)

        // Friday's own workout is never taken by Thursday, even when Thursday comes first in the list.
        for order in [[monday, thursday, friday], [friday, thursday, monday], [thursday, friday, monday]] {
            for workouts in [[onFriday, saturday], [saturday, onFriday]] {
                let yards = SwimCount.plannedYards(for: order, workouts: workouts)
                func result(_ s: SwimSession) -> Double? { yards[order.firstIndex { $0 === s }!] }
                XCTAssertEqual(result(friday), 700)
                XCTAssertEqual(result(thursday), 600, "closest day first")
                XCTAssertNil(result(monday), "one workout never serves two swims")
            }
        }

        // A workout another swim is linked to is taken.
        let linked = SwimSession(date: date(2026, 12, 23), distance: 600, duration: 13, workoutId: saturday.id.uuidString)
        XCTAssertEqual(SwimCount.plannedYards(for: [thursday, linked], workouts: [saturday]), [nil, 600])
    }

    @MainActor
    func testDeletingADuplicatePassesItsLinkToTheCopyThatStays() {
        let saturday = planned(date(2026, 12, 26), 600)
        let watch = SwimSession(date: date(2026, 12, 24, 12), distance: 600, duration: 13, healthKitId: "watch")
        let otherDay = SwimSession(date: date(2026, 12, 22), distance: 600, duration: 13)
        let markedDone = SwimSession(date: date(2026, 12, 24, 15), distance: 600, duration: 15, workoutId: saturday.id.uuidString)
        AutoImportService.passLink(from: markedDone, to: [otherDay, markedDone, watch])
        XCTAssertEqual(watch.workoutId, saturday.id.uuidString)
        XCTAssertNil(otherDay.workoutId)

        // A different swim that day is not a duplicate.
        let longer = SwimSession(date: date(2026, 12, 24, 8), distance: 2000, duration: 50)
        AutoImportService.passLink(from: markedDone, to: [longer, markedDone])
        XCTAssertNil(longer.workoutId)
    }

    @MainActor
    func testLinkPickedDuringImportIsKeptOnAHandLoggedSwim() throws {
        let container = try ModelContainer(for: SwimSession.self, Workout.self, SeasonPhase.self, CoachNote.self, ChatMessage.self, EnduranceTarget.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = container.mainContext
        let saturday = planned(date(2026, 12, 26), 600, done: false), sunday = planned(date(2026, 12, 27), 700, done: false)
        let manual = SwimSession(date: date(2026, 12, 24), distance: 600, duration: 13)
        ctx.insert(saturday); ctx.insert(sunday); ctx.insert(manual)
        AutoImportService.link(manual, toWorkoutId: nil, in: ctx)
        XCTAssertNil(manual.workoutId)
        AutoImportService.link(manual, toWorkoutId: saturday.id.uuidString, in: ctx)
        XCTAssertEqual(manual.workoutId, saturday.id.uuidString)
        XCTAssertTrue(saturday.isCompleted)
        // An existing link wins.
        AutoImportService.link(manual, toWorkoutId: sunday.id.uuidString, in: ctx)
        XCTAssertEqual(manual.workoutId, saturday.id.uuidString)
        XCTAssertFalse(sunday.isCompleted)
    }

    func testStreakAndMissedWeeks() {
        // Weeks 0 and 1 kept, week 2 missed, today is in week 3.
        let sessions = [
            swim(date(2026, 11, 30)), swim(date(2026, 12, 2)),
            swim(date(2026, 12, 7), longest: 400), swim(date(2026, 12, 9), longest: 450)
        ]
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: profile, today: date(2026, 12, 21))
        XCTAssertEqual(m.completeWeeks, 3)
        XCTAssertEqual(m.keptWeeksTotal, 2)
        XCTAssertEqual(m.keptStreak, 0)
        XCTAssertEqual(m.consecutiveMissedWeeks, 1)
        XCTAssertEqual(m.advice, .repeatLastWeek)
        XCTAssertEqual(m.suggestedLongSwim, 450)
        XCTAssertEqual(m.currentLongestContinuous, 450)
        XCTAssertTrue(m.currentLongestIsFromLog)
    }

    func testStepBackAfterTwoMissedWeeksRoundsToPoolLength() {
        let sessions = [swim(date(2026, 11, 30), longest: 500), swim(date(2026, 12, 2), longest: 500)]
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: profile, today: date(2026, 12, 21))
        XCTAssertEqual(m.consecutiveMissedWeeks, 2)
        XCTAssertEqual(m.advice, .stepBack(percent: 20))
        XCTAssertEqual(m.suggestedLongSwim, 400)
    }

    func testRestartWeeksAreNotMissedWeeks() {
        // Nothing kept yet this season: no step-back nagging, override used.
        let m = TrainingMetrics.compute(sessions: [], workouts: [], profile: profile, today: date(2026, 12, 21))
        XCTAssertEqual(m.advice, .onTrack)
        XCTAssertEqual(m.currentLongestContinuous, 350)
        XCTAssertFalse(m.currentLongestIsFromLog)
        XCTAssertNil(m.daysSinceLastSwim)
    }

    func testSessionsBeforeSeasonStartAreIgnoredForCurrentLongest() {
        let old = swim(date(2026, 8, 1), longest: 3000)
        let m = TrainingMetrics.compute(sessions: [old], workouts: [], profile: profile, today: date(2026, 12, 1))
        XCTAssertEqual(m.currentLongestContinuous, 350)
        XCTAssertEqual(m.daysSinceLastSwim, 122)
    }

    func testCurrentWeekCountsTowardStreakOnceKept() {
        let sessions = [
            swim(date(2026, 11, 30)), swim(date(2026, 12, 2)),
            swim(date(2026, 12, 7)), swim(date(2026, 12, 8))
        ]
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: profile, today: date(2026, 12, 10))
        XCTAssertEqual(m.keptStreak, 2)
    }

    func testPlannedVersusDone() {
        let workouts = [
            WorkoutPoint(date: date(2026, 11, 30), isCompleted: true),
            WorkoutPoint(date: date(2026, 12, 2), isCompleted: false),
            WorkoutPoint(date: date(2026, 12, 5), isCompleted: true)
        ]
        let m = TrainingMetrics.compute(sessions: [], workouts: workouts, profile: profile, today: date(2026, 12, 8))
        XCTAssertEqual(m.recentWeeks.last?.plannedWorkouts, 3)
        XCTAssertEqual(m.recentWeeks.last?.completedWorkouts, 2)
    }
}
