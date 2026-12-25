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
    }
    var name: String
    var warmup: Step?
    var blocks: [Block]
    var cooldown: Step?

    var totalYards: Int {
        func y(_ s: Step?) -> Int { if case .yards(let v)? = s?.goal { return v }; return 0 }
        return y(warmup) + y(cooldown) + blocks.reduce(0) { $0 + $1.iterations * y($1.work) }
    }

    /// Maps the app's sets: a first "Warm-up" set becomes the warm-up, a last "Cool Down" set the cool-down, and
    /// every other set a repeated block (swim step with a distance goal, then a timed rest when the set has rest).
    /// Single swims keep their rest too (pyramids and ladders are all single swims), unless nothing follows them.
    /// A warm-up or cool-down with rests between reps is sent as a block, since those steps can't hold rests.
    static func from(title: String, sets: [WorkoutSet]) -> WatchWorkoutSpec {
        var remaining = sets.filter { $0.reps > 0 && $0.distance > 0 }
        func name(_ s: WorkoutSet) -> String {
            let cue = s.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = s.type == "Main" ? "Swim" : s.type.capitalized
            return String((cue.isEmpty ? base : "\(base): \(cue)").prefix(40))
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
        let blocks = remaining.enumerated().map { i, s in
            let somethingFollows = i < remaining.count - 1 || cooldown != nil
            return Block(iterations: s.reps,
                         work: Step(goal: .yards(s.distance), name: name(s)),
                         rest: s.rest > 0 && (s.reps > 1 || somethingFollows) ? Step(goal: .seconds(s.rest), name: "Rest") : nil)
        }
        return WatchWorkoutSpec(name: String(title.prefix(40)), warmup: warmup, blocks: blocks, cooldown: cooldown)
    }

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
        let wkBlocks = blocks.map { b -> IntervalBlock in
            var steps = [IntervalStep(.work, step: wkStep(b.work))]
            if let rest = b.rest { steps.append(IntervalStep(.recovery, step: wkStep(rest))) }
            return IntervalBlock(steps: steps, iterations: max(b.iterations, 1))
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
    // workout id -> yyyy-MM-dd. V2: swims sent before rests were fixed count as not sent, so they go out again.
    private static let sentKey = "watchSentWorkoutsV2"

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
        await removeCopies(named: spec.name, on: workout.scheduledDate)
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
            Text("\(spec.blocks.count + (spec.warmup == nil ? 0 : 1) + (spec.cooldown == nil ? 0 : 1)) steps, \(spec.totalYards.formatted()) yd. On the Watch: Workout app → the scheduled SwimTracker workout at the top → start, and set the pool to \(ProfileStore.shared.profile.poolLength) \(ProfileStore.shared.profile.poolUnit.shortLabel) if asked. The Watch shows each set and rest; the finished swim comes back through Apple Health.")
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
    private func removeCopies(named name: String, on date: Date) async {
        let cal = Calendar.current
        for item in await WorkoutScheduler.shared.scheduledWorkouts {
            guard case .custom(let custom) = item.plan.workout, custom.displayName == name,
                  let day = cal.date(from: item.date), cal.isDate(day, inSameDayAs: date) else { continue }
            await WorkoutScheduler.shared.remove(item.plan, at: item.date)
        }
    }

    /// After a swim moved to another day: takes the old day's copy off the Watch and sends it for the new day.
    /// Swims that were never sent stay unsent.
    func follow(_ moves: [(workout: Workout, from: Date)], hour: Int) async {
        let onWatch = moves.filter { sent[$0.workout.id.uuidString] == CoachPromptBuilder.iso($0.from) }
        guard !onWatch.isEmpty, isSupported else { return }
        for m in onWatch { await removeCopies(named: WatchWorkoutSpec.from(title: m.workout.title, sets: m.workout.sets).name, on: m.from) }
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
