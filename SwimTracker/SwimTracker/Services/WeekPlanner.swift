import Foundation
import SwiftData

/// Built-in, rule-based plan for the coming days, so there is always a plan without the AI coach.
enum WeekPlanner {
    struct PlannedSwim: Equatable {
        enum Kind: String { case technique, steady, long }
        var date: Date
        var kind: Kind
        var title: String
        var focus: String
        var effort: String
        var skill: String
        var sets: [(type: String, reps: Int, distance: Int, rest: Int, cue: String)]
        var shortVersion: String
        var notes: String

        var totalDistance: Int { sets.reduce(0) { $0 + $1.reps * $1.distance } }

        static func == (a: PlannedSwim, b: PlannedSwim) -> Bool {
            a.date == b.date && a.kind == b.kind && a.title == b.title && a.totalDistance == b.totalDistance
        }
    }

    static let skills = [
        "Long, slow exhale through the nose and mouth underwater",
        "Bilateral breathing (every 3 strokes) where it feels easy",
        "Head still, eyes down, one goggle out to breathe",
        "Long reach and a calm catch in front of the shoulder",
        "Relaxed kick from the hips, small and steady",
        "Count strokes per length and try to take one fewer"
    ]

    /// Swim days for the week: preferred days first, then non-strength days, then any day.
    static func swimDays(profile: AthleteProfile) -> [Int] {
        let want = max(1, min(profile.swimDaysPerWeek, 7))
        var days = Array(profile.preferredSwimDays.sorted().prefix(want))
        for d in (1...7) where days.count < want && !days.contains(d) && !profile.strengthDays.contains(d) { days.append(d) }
        for d in (1...7) where days.count < want && !days.contains(d) { days.append(d) }
        return days.sorted()
    }

    /// The day for the long swim: the latest swim day that is not the day after a heavy leg day.
    static func longSwimDay(days: [Int], profile: AthleteProfile) -> Int? {
        let afterHeavy = Set(profile.heavyLegDays.map { $0 % 7 + 1 })
        return days.reversed().first { !afterHeavy.contains($0) } ?? days.last
    }

    /// Adds pace targets from the latest test to the main sets (steady: threshold + 5 s/100, long: + 12 s/100).
    static func withPaceTargets(_ swims: [PlannedSwim], threshold: Double?) -> [PlannedSwim] {
        guard let threshold else { return swims }
        let t = ThresholdPace.targets(threshold: threshold)
        return swims.map { swim in
            var s = swim
            guard swim.kind != .technique, !swim.title.hasPrefix(testPrefix) else { return s }
            let pace = swim.kind == .long ? t.long : t.steady
            s.sets = swim.sets.map { set in
                guard set.type == "Main" else { return set }
                var x = set
                x.cue += " Aim for about \(formatPace(pace / 60))/100 (from your last test)."
                return x
            }
            return s
        }
    }

    static func round(_ yards: Double, to pool: Int) -> Int {
        let p = Double(max(pool, 1))
        return max(Int((yards / p).rounded()) * Int(p), Int(p))
    }

    /// Plans swims for the 7 days starting `today` (only on swim days, never in the past).
    /// `previousBest`: best continuous swim ever. While the level is below half of it, the long swim grows about 15% a
    /// week instead of 10% (muscle memory: a returning swimmer rebuilds faster than a beginner). It never raises the start.
    static func plan(profile: AthleteProfile, phase: PhaseKind, metrics: TrainingMetrics, currentLevel: Double?,
                     today: Date = .now, skipDays: Set<Date> = [], previousBest: Double? = nil) -> [PlannedSwim] {
        let cal = Calendar.current
        // Nothing before the training start day; before it, the first week is planned from the start day.
        let start = max(cal.startOfDay(for: today), cal.startOfDay(for: profile.trainingStartDate))
        let days = swimDays(profile: profile)
        let longDay = longSwimDay(days: days, profile: profile)
        let pool = profile.poolLength

        // Past the goal there's no need to keep growing: cap planning at 110% of the goal distance.
        let cap = max(profile.goalDistance * 1.1, 400)
        // A measured level counts only when there was a swim in the last 8 weeks; otherwise the athlete's own estimate wins
        // (an old best from months ago is not today's level).
        let measuredIsRecent = metrics.currentLongestIsFromLog && (metrics.daysSinceLastSwim ?? 999) <= 56
        let stated = profile.currentLongestOverride
        let level = min(max((measuredIsRecent ? currentLevel ?? stated : stated ?? currentLevel) ?? 300, 100), cap)
        let returning = !metrics.currentLongestIsFromLog || (metrics.daysSinceLastSwim ?? 999) >= 28
        let shortSessions = returning || phase == .rebuild

        func longTarget(lighter: Bool, beforeTrip: Bool = false) -> Int {
            var t: Double
            if returning {
                // Week one starts at the stated or measured level (a baseline), not below it.
                t = level
            } else {
                switch metrics.advice {
                case .repeatLastWeek: t = metrics.suggestedLongSwim ?? level
                case .stepBack: t = metrics.suggestedLongSwim ?? level * 0.75
                case .onTrack:
                    let fastRebuild = (previousBest ?? 0) >= level * 2
                    t = lighter ? level * 0.8 : level * (fastRebuild ? 1.15 : 1.1)
                    // A slightly fuller week before a trip (the trip itself is the easy week).
                    if beforeTrip && !lighter { t *= 1.05 }
                }
            }
            if phase == .taper { t = min(t, profile.goalDistance * 0.5) }
            return round(min(t, cap), to: pool)
        }

        var out: [PlannedSwim] = []
        var testedWeeks: Set<Int> = []
        for offset in 0..<7 {
            guard let date = cal.date(byAdding: .day, value: offset, to: start) else { continue }
            let weekday = cal.component(.weekday, from: date)
            guard days.contains(weekday), !skipDays.contains(cal.startOfDay(for: date)) else { continue }
            // Trips: nothing on no-swim days; short maintenance swims where only a hotel pool is available.
            let trip = profile.trip(on: date)
            if trip?.mode == .noSwim { continue }
            // Week-dependent choices use the week this swim falls in (the 7 days can cross a week boundary).
            let week = SeasonCalendar.weekNumber(of: date, seasonStart: profile.seasonStart)
            let weekStart = SeasonCalendar.startOfWeek(number: week, seasonStart: profile.seasonStart)
            // The usual lighter fourth week moves to the trip when a trip falls in the same 4-week block.
            let blockStart = SeasonCalendar.startOfWeek(number: week - ((week + 1) % 4 == 0 ? 3 : (week % 4)), seasonStart: profile.seasonStart)
            let blockHasTrip = (0..<4).contains { i in
                TrainingMetrics.isTravelWeek(cal.date(byAdding: .day, value: 7 * i, to: blockStart) ?? blockStart, profile: profile)
            }
            let lighter = week > 0 && (week + 1) % 4 == 0 && !blockHasTrip
            let beforeTrip = TrainingMetrics.isTravelWeek(cal.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart, profile: profile)
            if trip?.mode == .hotelPool {
                var swim = make(kind: .technique, date: date, long: 0, level: min(level, 600), pool: pool, skill: skills[0], week: week,
                                returning: true, lighter: true, short: true, phase: phase, allowTest: false)
                swim.title = "Hotel pool: easy 20 min"
                swim.notes = "Travelling. Keep the feel for the water: easy, relaxed, stop whenever you like. Skip it if the day is too full."
                out.append(swim)
                continue
            }
            let skill = skills[((week % skills.count) + skills.count) % skills.count]
            let kind: PlannedSwim.Kind
            if weekday == longDay {
                kind = .long
            } else if !out.contains(where: { $0.kind == .technique && SeasonCalendar.weekNumber(of: $0.date, seasonStart: profile.seasonStart) == week }) {
                kind = .technique
            } else {
                kind = .steady
            }
            // Only one timed test per week.
            // No test swims right after missed weeks: get back into rhythm first.
            // A block with a trip skips its test (the trip was the easy week); tests resume next block.
            let allowTest = (kind != .steady || !testedWeeks.contains(week)) && metrics.advice == .onTrack && !blockHasTrip
            let swim = make(kind: kind, date: date, long: longTarget(lighter: lighter, beforeTrip: beforeTrip), level: level, pool: pool, skill: skill, week: week,
                            returning: returning, lighter: lighter, short: shortSessions, phase: phase, allowTest: allowTest)
            if swim.title.hasPrefix(testPrefix + "timed") { testedWeeks.insert(week) }
            out.append(swim)
        }
        return out
    }

    /// Every fourth week (the lighter one) the long swim and the steady swim become test swims.
    static func isTestWeek(_ week: Int) -> Bool { week > 0 && (week + 1) % 4 == 0 }

    static let testPrefix = "Test: "

    private static func make(kind: PlannedSwim.Kind, date: Date, long: Int, level: Double, pool: Int, skill: String, week: Int,
                             returning: Bool, lighter: Bool, short: Bool, phase: PhaseKind, allowTest: Bool = true) -> PlannedSwim {
        let testWeek = allowTest && !returning && isTestWeek(week) && phase != .taper
        let p = pool
        func r(_ y: Double) -> Int { round(y, to: p) }
        let warm = r(short ? 150 : 200)
        let cool = r(100)
        switch kind {
        case .technique:
            let drillReps = short ? 6 : 8
            let mainReps = returning ? 6 : (lighter ? 4 : 6)
            let mainDist = returning ? r(50) : r(100)
            return PlannedSwim(
                date: date, kind: .technique, title: "Technique", focus: "Technique",
                effort: "4-5/10", skill: skill,
                sets: [("Warm-up", 1, warm, 0, "Easy, any stroke, settle the breathing"),
                       ("Drill", drillReps, r(50), 20, "Focus: \(skill.lowercased())"),
                       ("Main", mainReps, mainDist, 30, "Smooth and relaxed; keep the skill going"),
                       ("Cool Down", 1, cool, 0, "Easy, choice of stroke")],
                shortVersion: "\(r(100)) easy, 4x\(r(50)) drill with 20 s rest, 4x\(r(50)) smooth with 20 s rest, \(r(50)) easy (about 25 min).",
                notes: "Skill goal: \(skill). Stop anytime it stops feeling good; quality over yards.")
        case .steady where testWeek:
            let d = level >= 1000 ? 1000 : 500
            return PlannedSwim(
                date: date, kind: .steady, title: "\(testPrefix)timed \(d) yd", focus: "Timed test",
                effort: "7/10", skill: "Even pace from start to finish",
                sets: [("Warm-up", 1, r(300), 0, "Easy, with 4x25 building speed at the end"),
                       ("Main", 1, d, 0, "Steady and even, as fast as you can hold. Note the time."),
                       ("Cool Down", 1, r(200), 0, "Easy")],
                shortVersion: "\(r(200)) easy, then the \(d) yd test, \(r(50)) easy.",
                notes: "Monthly test swim. Log it with the exact time; it updates your pace and mile projection.")
        case .steady:
            if !returning && week % 5 != 0 {
                return variedSteady(date: date, level: level, warm: warm, cool: cool, format: week % 5, lighter: lighter, r: r)
            }
            let rep = returning ? r(50) : (level >= 800 ? r(200) : (level >= 400 ? r(150) : r(100)))
            let total = returning ? Double(r(400)) : min(max(level * (lighter ? 0.9 : 1.2), 400), 2400)
            let reps = max(Int((total / Double(rep)).rounded()), 3)
            return PlannedSwim(
                date: date, kind: .steady, title: "Steady intervals", focus: "Steady intervals",
                effort: "5-6/10", skill: "Same pace on every repeat",
                sets: [("Warm-up", 1, warm, 0, "Easy"),
                       ("Main", reps, rep, returning ? 30 : 25, "Even pace, breathe out fully every stroke"),
                       ("Cool Down", 1, cool, 0, "Easy")],
                shortVersion: "\(r(100)) easy, then as many \(rep)s as fit in 15 minutes with 25 s rest, \(r(50)) easy.",
                notes: "Pick a pace you could hold for all of them. Even beats fast.")
        case .long where testWeek:
            let target = r(max(level, min(level * 1.2, 3600)))
            return PlannedSwim(
                date: date, kind: .long, title: "\(testPrefix)longest continuous", focus: "Long swim",
                effort: "5-6/10", skill: "Relaxed, steady breathing",
                sets: [("Warm-up", 1, r(200), 0, "Easy"),
                       ("Main", 1, target, 0, "Swim as far as you can without stopping at an easy pace. Stop when form breaks; log the distance."),
                       ("Cool Down", 1, r(100), 0, "Easy")],
                shortVersion: "\(r(100)) easy, then go as far as you can in 20 minutes without stopping.",
                notes: "Monthly longest-swim test. Your plan and projection recalibrate from the result.")
        case .long:
            let minutes = Int((Double(long) / 100 * 2.3).rounded())
            let main = returning ? r(Double(long)) : long
            return PlannedSwim(
                date: date, kind: .long, title: returning ? "First longer swim" : "Long swim: \(minutes) min",
                focus: "Long swim", effort: "5/10", skill: "Relaxed rhythm, long exhale",
                sets: [("Warm-up", 1, r(150), 0, "Easy"),
                       ("Main", 1, main, 0, "About \(minutes) minutes without stopping. Slow is fine; stopping to breathe at the wall is fine if needed." + (week % 2 == 0 && !returning ? " Try a negative split: second half a touch faster." : "")),
                       ("Cool Down", 1, cool, 0, "Easy backstroke or choice")],
                shortVersion: "\(r(100)) easy, then one continuous swim of 15 minutes, \(r(50)) easy.",
                notes: phase == .openWater ? "Long swim day. If you have a supervised group open water swim this week, it can replace this." : "Long swim day: the main endurance builder. Note what made you stop, if anything.")
        }
    }

    /// Steady swims in varied formats so the week doesn't feel like grinding laps.
    private static func variedSteady(date: Date, level: Double, warm: Int, cool: Int, format: Int, lighter: Bool,
                                     r: (Double) -> Int) -> PlannedSwim {
        let scale = level >= 700 ? 2.0 : 1.0
        var sets: [(type: String, reps: Int, distance: Int, rest: Int, cue: String)] = [("Warm-up", 1, warm, 0, "Easy")]
        let title: String
        let note: String
        switch format {
        case 1:
            title = "Pyramid"
            for d in [50.0, 100, 150, 100, 50] { sets.append(("Main", 1, r(d * scale), 20, "Up the pyramid steady, down it a touch quicker")) }
            note = "Pyramid: each step is one swim with 20 s rest."
        case 2:
            title = "Ladder"
            for d in [50.0, 100, 150, 200] { sets.append(("Main", 1, r(d * scale), 20, "Same easy pace as the swims get longer")) }
            note = "Ladder: the swims get longer; keep the pace the same."
        case 3:
            title = "Descending rest"
            let rep = r(scale * 100)
            let reps = max(Int((min(level * (lighter ? 0.9 : 1.2), 2400) / Double(rep)).rounded()), 4)
            sets.append(("Main", reps, rep, 30, "Rest 30 s, then 25, 20, 15… as the set goes on"))
            note = "Same distance each time, less rest each time. Stop shortening the rest if form slips."
        default:
            title = "Broken swim"
            let total = r(min(level * 0.9, 2400))
            // Real reps with a real rest, so the Watch gets rest steps.
            let piece = r(100)
            let cue = "Think of it as one long swim with tiny breaks"
            if total >= piece { sets.append(("Main", total / piece, piece, 10, cue)) }
            if total % piece > 0 { sets.append(("Main", 1, total % piece, 0, cue)) }
            note = "Broken swim: feels like a long swim, with tiny breaks. Next time, drop a break."
        }
        sets.append(("Cool Down", 1, cool, 0, "Easy"))
        return PlannedSwim(date: date, kind: .steady, title: title, focus: "Steady intervals", effort: "5-6/10",
                           skill: "Even pacing", sets: sets,
                           shortVersion: "\(r(100)) easy, half the main set, \(r(50)) easy.",
                           notes: note)
    }

    // MARK: - Store

    /// Replaces future, not-yet-done built-in workouts with a fresh plan. Coach workouts are left alone.
    @MainActor
    @discardableResult
    static func generate(in context: ModelContext, profile: AthleteProfile, phases: [PhaseSpec], metrics: TrainingMetrics,
                         currentLevel: Double?, today: Date = .now, previousBest: Double? = nil,
                         thresholdSecondsPer100: Double? = nil) throws -> [Workout] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: today)
        let builtin = WorkoutSource.builtin.rawValue
        let existing = try context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.scheduledDate >= start }))
        // Days that already have a coach workout, a completed workout or a logged swim are left alone.
        var busy = Set(existing.filter { $0.source != builtin || $0.isCompleted }.map { cal.startOfDay(for: $0.scheduledDate) })
        let swims = (try? context.fetch(FetchDescriptor<SwimSession>(predicate: #Predicate { $0.date >= start }))) ?? []
        busy.formUnion(swims.map { cal.startOfDay(for: $0.date) })
        if let until = pausedUntil, until > start {
            var d = start
            while d < until { busy.insert(d); d = cal.date(byAdding: .day, value: 1, to: d) ?? until }
        }
        for w in existing where w.source == builtin && !w.isCompleted { context.delete(w) }
        // Built-in swims planned before the training start (an earlier start date) go too.
        let trainingStart = cal.startOfDay(for: profile.trainingStartDate)
        let early = (try? context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.scheduledDate < trainingStart && !$0.isCompleted }))) ?? []
        for w in early where w.source == builtin { context.delete(w) }

        let phase = SeasonPlanner.currentPhase(in: phases, on: today)?.kind ?? .rebuild
        let planned = withPaceTargets(plan(profile: profile, phase: phase, metrics: metrics, currentLevel: currentLevel, today: today,
                                           skipDays: busy, previousBest: previousBest), threshold: thresholdSecondsPer100)
        var inserted: [Workout] = []
        for p in planned {
            let sets = p.sets.map { WorkoutSet(type: $0.type, reps: $0.reps, distance: $0.distance, rest: $0.rest, instructions: $0.cue) }
            let w = Workout(scheduledDate: p.date, title: p.title, totalDistance: p.totalDistance, focus: p.focus,
                            effortLevel: p.effort, sets: sets,
                            notes: "\(p.notes)\n\n\(Workout.shortVersionPrefix) \(p.shortVersion)")
            w.source = builtin
            context.insert(w)
            inserted.append(w)
        }
        try context.save()
        return inserted
    }

    /// Set by "Travelling": no built-in swims are planned before this date.
    static var pausedUntil: Date? {
        get { UserDefaults.standard.object(forKey: "builtinPlanPausedUntil") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "builtinPlanPausedUntil") }
    }

    /// True when nothing at all is planned from today on (then the app fills the week automatically).
    @MainActor
    static func needsPlan(in context: ModelContext, today: Date = .now) -> Bool {
        let start = Calendar.current.startOfDay(for: today)
        if let until = pausedUntil, until > start {
            // Travelling: wait until the pause ends unless something after it is already planned.
            return false
        }
        let count = (try? context.fetchCount(FetchDescriptor<Workout>(predicate: #Predicate { !$0.isCompleted && $0.scheduledDate >= start }))) ?? 0
        return count == 0
    }
}

enum WorkoutSource: String {
    case builtin, coach
}

/// Was the week's longer swim done? It can be swum on any day.
enum LongSwim {
    /// For each session: nil when no longer swim was planned that week, else whether this swim did it.
    static func marks(for sessions: [SwimSession], workouts: [Workout]) -> [Bool?] {
        let planned = Dictionary(grouping: workouts.filter(\.isLongSwim)) { SeasonCalendar.weekStart(for: $0.scheduledDate) }
        return sessions.map { s in
            planned[SeasonCalendar.weekStart(for: s.date)].map { $0.contains { covers(s, $0) } }
        }
    }

    /// A swim does the longer swim when it covers most of its yards, or of its longest piece without stopping.
    static func covers(_ s: SwimSession, _ w: Workout) -> Bool {
        let share = SwimCount.planShare
        let isOwn = s.workoutId == w.id.uuidString
        if isOwn && s.distance + 1 >= Double(w.actualTotalDistance) * share { return true }
        // Logged without lengths: "longest without stopping" is unknown, so only the total can tell, and only if it isn't another swim.
        guard s.detailedData != nil else { return s.workoutId == nil && s.distance + 1 >= Double(w.actualTotalDistance) * share }
        return s.longestContinuousDistance + 1 >= Double(w.longestPiece) * share
    }

    /// For one week's marks: done, or none was planned.
    static func isSettled(_ marks: [Bool?]) -> Bool { marks.contains(true) || !marks.contains(false) }
}


/// One-time move of the training start to Monday, Dec 7, 2026 (the athlete starts swimming then, not the week they
/// finished setup). Only when nothing has been swum since the old start; built-in swims before it are removed.
@MainActor
enum StartDateMigration {
    static let key = "trainingStart.2026-12-07.v1"

    static func runIfNeeded(_ context: ModelContext, now: Date = .now, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        let cal = Calendar.current
        guard let dec7 = cal.date(from: DateComponents(year: 2026, month: 12, day: 7)), now < dec7.addingTimeInterval(7 * 86_400) else { return }
        let store = ProfileStore.shared
        let oldStart = cal.startOfDay(for: store.profile.trainingStartDate)
        guard oldStart < dec7 else { return }
        let swamSince = ((try? context.fetchCount(FetchDescriptor<SwimSession>(predicate: #Predicate { $0.date >= oldStart }))) ?? 0) > 0
        guard !swamSince else { return }
        store.profile.trainingStartDate = dec7
        SeasonPlanStore.regenerate(context, profile: store.profile)
        let builtin = WorkoutSource.builtin.rawValue
        let early = (try? context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.scheduledDate < dec7 && !$0.isCompleted }))) ?? []
        for w in early where w.source == builtin { context.delete(w) }
        try? context.save()
        Task { await WatchScheduler.shared.removeScheduled(before: dec7) }
    }
}
