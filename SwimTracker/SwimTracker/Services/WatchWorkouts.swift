import Foundation
import SwiftUI
import WorkoutKit
import HealthKit
import OSLog

/// A planned workout described as Apple Watch steps (pure value type, unit-tested).
struct WatchWorkoutSpec: Equatable {
    struct Step: Equatable {
        enum Goal: Equatable { case yards(Int), seconds(Int), open }
        var goal: Goal
        var name: String?
    }
    struct Block: Equatable {
        var iterations: Int
        var work: Step
        var rest: Step?
        /// One rest after the whole set, when its reps don't already end with a rest.
        var restAfter: Step? = nil
        /// True for the later reps of a set that is sent as one block per rep, so it still counts as one set.
        var continuesSet = false
    }
    /// Rest between sets when the plan gives none, so a pause isn't counted in the next swim.
    static let restBetweenSets = 30

    var name: String
    var warmup: Step?
    var restAfterWarmup: Step? = nil
    var blocks: [Block]
    var cooldown: Step?

    /// Sets as the swimmer sees them: warm-up, main sets and cool-down, without the rests between them.
    var setCount: Int {
        blocks.filter { !$0.continuesSet }.count + (warmup == nil ? 0 : 1) + (cooldown == nil ? 0 : 1)
    }

    var totalYards: Int {
        func y(_ s: Step?) -> Int { if case .yards(let v)? = s?.goal { return v }; return 0 }
        return y(warmup) + y(cooldown) + blocks.reduce(0) { $0 + $1.iterations * y($1.work) }
    }

    /// Maps the app's sets: a first "Warm-up" set becomes the warm-up, a last "Cool Down" set the cool-down, and
    /// every other set a repeated block (swim step with a distance goal, then a timed rest when the set has rest).
    /// Single swims keep their rest too (pyramids and ladders are all single swims), unless nothing follows them.
    /// A warm-up or cool-down with rests between reps is sent as a block, since those steps can't hold rests.
    /// The built-in descending rest set is sent rep by rep, since a repeated block has the same rest every time.
    /// Every set is followed by one rest before the next: its own last rest, or else `restBetweenSets` seconds.
    static func from(title: String, sets: [WorkoutSet]) -> WatchWorkoutSpec {
        var remaining = sets.filter { $0.reps > 0 && $0.distance > 0 }
        func name(_ s: WorkoutSet) -> String {
            label(base: s.type == "Main" ? "Swim" : s.type.capitalized, cue: s.instructions)
        }
        func hasInnerRest(_ s: WorkoutSet) -> Bool { s.reps > 1 && s.rest > 0 }
        var warmup: Step?
        if let first = remaining.first, first.type.lowercased().hasPrefix("warm"), !hasInnerRest(first) {
            warmup = Step(goal: .yards(first.reps * first.distance), name: name(first))
            remaining.removeFirst()
        }
        var cooldown: Step?
        if let last = remaining.last, last.type.lowercased().hasPrefix("cool"), !hasInnerRest(last) {
            cooldown = Step(goal: .yards(last.reps * last.distance), name: name(last))
            remaining.removeLast()
        }
        let gap = Step(goal: .seconds(restBetweenSets), name: "Rest")
        let blocks = remaining.enumerated().flatMap { i, s -> [Block] in
            let somethingFollows = i < remaining.count - 1 || cooldown != nil
            if hasDescendingRest(s) {
                return (0..<s.reps).map { rep in
                    let rest = max(s.rest - rep * descendingRestStep, shortestDescendingRest)
                    return Block(iterations: 1,
                                 work: Step(goal: .yards(s.distance), name: name(s)),
                                 rest: rep < s.reps - 1 || somethingFollows ? Step(goal: .seconds(rest), name: "Rest") : nil,
                                 continuesSet: rep > 0)
                }
            }
            return [Block(iterations: s.reps,
                          work: Step(goal: .yards(s.distance), name: name(s)),
                          rest: s.rest > 0 && (s.reps > 1 || somethingFollows) ? Step(goal: .seconds(s.rest), name: "Rest") : nil,
                          restAfter: s.rest <= 0 && somethingFollows ? gap : nil)]
        }
        let somethingAfterWarmup = !blocks.isEmpty || cooldown != nil
        return WatchWorkoutSpec(name: shortName(title), warmup: warmup,
                                restAfterWarmup: warmup != nil && somethingAfterWarmup ? gap : nil,
                                blocks: blocks, cooldown: cooldown)
    }

    // MARK: Descending rest

    /// WeekPlanner's descending rest cue, in lower case (a pace target may follow it).
    static let descendingRestCue = "rest 30 s, then 25, 20, 15"
    private static let descendingRestStep = 5
    private static let shortestDescendingRest = 10

    private static func hasDescendingRest(_ s: WorkoutSet) -> Bool {
        s.reps > 1 && s.rest > shortestDescendingRest && s.instructions.lowercased().contains(descendingRestCue)
    }

    // MARK: Names on the Watch

    static let nameLimit = 40
    /// One-word cues that make sense alone when the rest is cut ("Easy", but not "Long" from "Long, slow exhale").
    private static let loneWords: Set<String> = ["easy", "smooth", "steady", "relaxed", "choice"]
    private static let trailing = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?…-–—("))

    /// Short wording for built-in cues (WeekPlanner) that don't shorten well: a distinctive part of the cue, in lower
    /// case, and the phrase to show. Tests fail when a cue changes and no longer matches.
    static let builtInPhrases: [(match: String, phrase: String)] = [
        ("slow exhale through the nose and mouth", "long, slow exhale"),
        ("long reach and a calm catch", "long reach, calm catch"),
        ("count strokes per length", "count strokes, try one fewer"),
        ("up the pyramid steady, down it a touch quicker", "Steady up, quicker down"),
        ("same easy pace as the swims get longer", "Same easy pace"),
        (descendingRestCue, "Same distance, shorter rests"),
        ("one long swim with tiny breaks", "One long swim, tiny breaks"),
        ("swim as far as you can without stopping", "As far as you can, easy pace")
    ]

    /// Splits off the pace target WeekPlanner adds to the end of a cue: "Aim for about 2:16/100 (from your last test)."
    private static func splitPace(_ cue: String) -> (cue: String, pace: String?) {
        guard let match = cue.firstMatch(of: /\s*Aim for about (\d+:\d{2}\/100) \(from your last test\)\.$/) else { return (cue, nil) }
        return (String(cue[..<match.range.lowerBound]), String(match.1))
    }

    /// "Set name: cue", at most `nameLimit` characters. A longer cue uses its built-in short phrase, or else keeps only
    /// the whole clauses that fit; a cue whose first clause is too long is left out. A pace target is added when it
    /// still fits. The app's own screens show the full instructions.
    static func label(base: String, cue: String) -> String {
        let base = shortName(base)
        var cue = cue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let focus = cue.range(of: "focus:", options: [.caseInsensitive, .anchored]) {
            cue = cue[focus.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let (plain, pace) = splitPace(cue)
        let short = shortLabel(base: base, cue: plain)
        guard let pace else { return short }
        let withPace = short == base ? "\(base): \(pace)" : "\(short), \(pace)"
        return withPace.count <= nameLimit ? withPace : short
    }

    private static func shortLabel(base: String, cue: String) -> String {
        guard !cue.isEmpty else { return base }
        let full = "\(base): \(cue)"
        if full.count <= nameLimit { return full }
        let lower = cue.lowercased()
        if let known = builtInPhrases.first(where: { lower.contains($0.match) }) {
            let label = "\(base): \(known.phrase)"
            if label.count <= nameLimit { return label }
        }
        let fitting = clausePrefixes(cue).last { "\(base): \($0)".count <= nameLimit }
        guard let fitting, fitting.contains(" ") || loneWords.contains(fitting.lowercased()) else { return base }
        return "\(base): \(fitting)"
    }

    /// The cue cut at each clause end, shortest first. Punctuation counts only before a space, so 2:11, 1.5 and 1,000
    /// stay whole, and text in parentheses is never cut in the middle.
    private static func clausePrefixes(_ cue: String) -> [String] {
        let chars = Array(cue)
        var depth = 0
        var out: [String] = []
        for (i, c) in chars.enumerated() {
            let spaceAfter = i + 1 == chars.count || chars[i + 1].isWhitespace
            let spaceBefore = i > 0 && chars[i - 1].isWhitespace
            let ends: Bool
            switch c {
            case "(": ends = true
            case ".", "!", "?", "…", ";", ",", ":": ends = spaceAfter
            case "—": ends = true
            case "-", "–": ends = spaceBefore && spaceAfter
            default: ends = false
            }
            if ends && depth == 0 {
                let clause = String(chars[..<i]).trimmingCharacters(in: trailing)
                if !clause.isEmpty { out.append(clause) }
            }
            if c == "(" { depth += 1 } else if c == ")" { depth = max(depth - 1, 0) }
        }
        return out
    }

    /// The workout name, cut between words when it is too long.
    static func shortName(_ title: String) -> String {
        guard title.count > nameLimit else { return title }
        let head = title.prefix(nameLimit + 1)
        guard let space = head.lastIndex(where: \.isWhitespace) else { return String(title.prefix(nameLimit)) }
        let cut = head[..<space].trimmingCharacters(in: trailing)
        return cut.isEmpty ? String(title.prefix(nameLimit)) : cut
    }

    /// Every name a workout with this title may have on the Watch: today's, and the hard cut used before.
    static func sentNames(_ title: String) -> Set<String> { [shortName(title), String(title.prefix(nameLimit))] }

    // MARK: WorkoutKit

    private func wkStep(_ s: Step) -> WorkoutStep {
        let goal: WorkoutGoal
        switch s.goal {
        case .yards(let v): goal = .distance(Double(v), .yards)
        case .seconds(let v): goal = .time(Double(v), .seconds)
        case .open: goal = .open
        }
        if #available(iOS 18.0, *) {
            return WorkoutStep(goal: goal, alert: nil, displayName: s.name)
        }
        return WorkoutStep(goal: goal)
    }

    /// A pool swim custom workout for the Watch's Workout app.
    var customWorkout: CustomWorkout {
        func restBlock(_ s: Step?) -> [IntervalBlock] {
            s.map { [IntervalBlock(steps: [IntervalStep(.recovery, step: wkStep($0))], iterations: 1)] } ?? []
        }
        let wkBlocks = restBlock(restAfterWarmup) + blocks.flatMap { b -> [IntervalBlock] in
            var steps = [IntervalStep(.work, step: wkStep(b.work))]
            if let rest = b.rest { steps.append(IntervalStep(.recovery, step: wkStep(rest))) }
            return [IntervalBlock(steps: steps, iterations: max(b.iterations, 1))] + restBlock(b.restAfter)
        }
        return CustomWorkout(activity: .swimming, location: .indoor, displayName: name,
                             warmup: warmup.map(wkStep), blocks: wkBlocks, cooldown: cooldown.map(wkStep))
    }

    var plan: WorkoutPlan { WorkoutPlan(.custom(customWorkout)) }
}

/// Schedules planned swims on the paired Apple Watch (they appear in the Watch Workout app on that day).
@MainActor
@Observable
final class WatchScheduler {
    static let shared = WatchScheduler()
    private let log = Logger(subsystem: "com.vikramgjava.swimtracker", category: "Watch")
    // workout id -> yyyy-MM-dd. V3: swims sent before rests between sets and whole-phrase names count as not sent, so they go out again.
    private static let sentKey = "watchSentWorkoutsV3"

    var lastError: String?
    private(set) var sent: [String: String] = UserDefaults.standard.dictionary(forKey: sentKey) as? [String: String] ?? [:]

    var isSupported: Bool { WorkoutScheduler.isSupported && CustomWorkout.supportsActivity(.swimming) }

    func isSent(_ workout: Workout) -> Bool { sent[workout.id.uuidString] == CoachPromptBuilder.iso(workout.scheduledDate) }

    /// Forgets "sent" marks for days before `date`.
    func sentClear(before date: Date) {
        let cutoff = CoachPromptBuilder.iso(date)
        sent = sent.filter { $0.value >= cutoff }
        UserDefaults.standard.set(sent, forKey: Self.sentKey)
    }

    /// Asks once; returns true when the app may schedule workouts.
    func authorize() async -> Bool {
        let scheduler = WorkoutScheduler.shared
        var state = await scheduler.authorizationState
        if state == .notDetermined { state = await scheduler.requestAuthorization() }
        if state != .authorized {
            lastError = "Allow SwimTracker to add workouts to your Watch: iPhone Settings → Privacy & Security → Workouts (or reinstall to see the prompt again)."
            return false
        }
        return true
    }

    /// Schedules one workout for its date at the given hour (the Watch shows it for that day).
    @discardableResult
    func schedule(_ workout: Workout, hour: Int) async -> Bool {
        guard isSupported else {
            lastError = "Apple Watch workouts need a paired Apple Watch with the Workout app."
            return false
        }
        guard await authorize() else { return false }
        let spec = WatchWorkoutSpec.from(title: workout.title, sets: workout.sets)
        guard !spec.blocks.isEmpty || spec.warmup != nil else {
            lastError = "This workout has no sets to send."
            return false
        }
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: workout.scheduledDate)
        comps.hour = hour
        comps.minute = 0
        await removeCopies(titled: workout.title, on: workout.scheduledDate)
        await WorkoutScheduler.shared.schedule(spec.plan, at: comps)
        sent[workout.id.uuidString] = CoachPromptBuilder.iso(workout.scheduledDate)
        UserDefaults.standard.set(sent, forKey: Self.sentKey)
        lastError = nil
        log.info("Scheduled \(workout.title, privacy: .public) on the Watch")
        return true
    }

    /// Schedules the coming week's not-yet-sent pool swims (used when auto-send is on). The steps are made for a pool.
    func scheduleUpcoming(_ workouts: [Workout], hour: Int, now: Date = .now) async {
        let start = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start) ?? now
        let due = workouts.filter { !$0.isCompleted && $0.scheduledDate >= start && $0.scheduledDate < end && !isSent($0) && !$0.isOpenWater }
        guard !due.isEmpty, isSupported else { return }
        let existing = await WorkoutScheduler.shared.scheduledWorkouts.count
        for w in due.prefix(max(WorkoutScheduler.maxAllowedScheduledWorkoutCount - existing, 0)) {
            await schedule(w, hour: hour)
        }
    }
}

/// "Apple Watch" section of the workout view.
struct WatchSendSection: View {
    let workout: Workout
    @State private var scheduler = WatchScheduler.shared
    @State private var showPreview = false
    @State private var busy = false

    var body: some View {
        let spec = WatchWorkoutSpec.from(title: workout.title, sets: workout.sets)
        VStack(alignment: .leading, spacing: 10) {
            Label("Apple Watch", systemImage: "applewatch")
                .font(.headline)
            if scheduler.isSent(workout) {
                Label("On your Watch for \(workout.scheduledDate.formatted(.dateTime.weekday(.wide)))", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.subheadline.weight(.semibold))
            }
            Text("\(spec.setCount) steps, \(spec.totalYards.formatted()) yd. On the Watch: Workout app → the scheduled SwimTracker workout at the top → start, and set the pool to \(ProfileStore.shared.profile.poolLength) \(ProfileStore.shared.profile.poolUnit.shortLabel) if asked. The Watch shows each set and rest; the finished swim comes back through Apple Health.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button {
                    busy = true
                    Task {
                        if await scheduler.schedule(workout, hour: max(ProfileStore.shared.profile.workoutReminderHour - 1, 5)) { Haptics.success() }
                        busy = false
                    }
                } label: {
                    Label(scheduler.isSent(workout) ? "Send Again" : "Send to Watch", systemImage: "paperplane")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || workout.isCompleted)
                Button {
                    showPreview = true
                } label: {
                    Label("Preview", systemImage: "eye")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Shows Apple's workout preview, where you can add it to your Watch's custom workouts")
            }
            if let error = scheduler.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .cardStyle()
        .workoutPreview(spec.plan, isPresented: $showPreview)
    }
}

extension WatchScheduler {
    /// Removes earlier copies of a workout this app scheduled for that day, so sending again replaces it.
    private func removeCopies(titled title: String, on date: Date) async {
        let names = WatchWorkoutSpec.sentNames(title)
        let cal = Calendar.current
        for item in await WorkoutScheduler.shared.scheduledWorkouts {
            guard case .custom(let custom) = item.plan.workout, let name = custom.displayName, names.contains(name),
                  let day = cal.date(from: item.date), cal.isDate(day, inSameDayAs: date) else { continue }
            await WorkoutScheduler.shared.remove(item.plan, at: item.date)
        }
    }

    /// After a swim moved to another day: takes the old day's copy off the Watch and sends it for the new day.
    /// Swims that were never sent stay unsent.
    func follow(_ moves: [(workout: Workout, from: Date)], hour: Int) async {
        let onWatch = moves.filter { sent[$0.workout.id.uuidString] == CoachPromptBuilder.iso($0.from) }
        guard !onWatch.isEmpty, isSupported else { return }
        for m in onWatch { await removeCopies(titled: m.workout.title, on: m.from) }
        for m in onWatch { await schedule(m.workout, hour: hour) }
    }

    /// Removes workouts this app scheduled on the Watch for days before `date` (e.g. before the training start).
    func removeScheduled(before date: Date) async {
        guard isSupported else { return }
        let cal = Calendar.current
        for item in await WorkoutScheduler.shared.scheduledWorkouts {
            guard let day = cal.date(from: item.date), day < date else { continue }
            await WorkoutScheduler.shared.remove(item.plan, at: item.date)
        }
        sentClear(before: date)
    }
}
