#if DEBUG
import Foundation
import SwiftData
import SwiftUI

/// Sample data for simulator screenshots. Only runs in Debug builds launched with `-seedDemoData`.
enum DemoData {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-seedDemoData") }

    @MainActor
    static func seedIfRequested(_ context: ModelContext) {
        guard isRequested else { return }
        let existing = (try? context.fetchCount(FetchDescriptor<SwimSession>())) ?? 0
        guard existing == 0 else { return }

        let cal = SeasonCalendar.calendar
        let thisWeek = SeasonCalendar.weekStart(for: .now)
        let seasonStart = cal.date(byAdding: .day, value: -35, to: thisWeek)!
        ProfileStore.shared.profile.trainingStartDate = seasonStart
        SeasonPlanStore.regenerate(context, profile: ProfileStore.shared.profile)
        defer {
            // DEMO_PRESTART=1: no swims, training starts next Monday, a trip in February (walkthrough of the new states).
            if ProcessInfo.processInfo.environment["DEMO_PRESTART"] != nil {
                for s in (try? context.fetch(FetchDescriptor<SwimSession>())) ?? [] { context.delete(s) }
                for w in (try? context.fetch(FetchDescriptor<Workout>())) ?? [] { context.delete(w) }
                ProfileStore.shared.profile.trainingStartDate = AthleteProfile.nextMonday(after: .now)
                let tripStart = cal.date(byAdding: .day, value: 9, to: AthleteProfile.nextMonday(after: .now))!
                ProfileStore.shared.profile.trips = [Trip(start: tripStart, end: cal.date(byAdding: .day, value: 13, to: tripStart)!, mode: .noSwim, note: "Work trip")]
                SeasonPlanStore.regenerate(context, profile: ProfileStore.shared.profile)
                try? context.save()
                PlanActions.ensureWeekPlanned(in: context)
            }
        }

        // (week offset, weekday 1=Sun, minutes, longest yd, total yd, reasons)
        let plan: [(Int, Int, Double, Double, Double, String?)] = [
            (0, 2, 30, 200, 900, "breath"), (0, 4, 32, 250, 1000, "breath,arms"),
            (1, 2, 34, 300, 1100, "breath"), (1, 4, 30, 300, 1000, nil), (1, 7, 40, 350, 1300, "boredom"),
            (2, 3, 35, 400, 1200, "arms"), (2, 7, 42, 450, 1400, nil),
            (4, 2, 30, 400, 1000, "time"), (4, 5, 38, 500, 1350, "breath"),
            (5, 2, 33, 500, 1200, nil)
        ]
        for (week, weekday, minutes, longest, total, reasons) in plan {
            let weekStart = cal.date(byAdding: .day, value: week * 7, to: seasonStart)!
            var date = cal.date(byAdding: .day, value: weekday - 1, to: weekStart)!
            date = cal.date(bySettingHour: 7, minute: 15, second: 0, of: date)!
            guard date < .now else { continue }
            let sets = makeSets(longest: longest, total: total, minutes: minutes)
            let detail = WorkoutDetailedData(
                sets: sets, totalDistance: total, totalDuration: minutes * 60, longestContinuousDistance: longest,
                averageSWOLF: 44, averagePace: (minutes * 0.8) / (total / 100), averageHeartRate: 128, maxHeartRate: 151
            )
            let s = SwimSession(date: date, distance: total, duration: minutes, notes: "",
                                difficulty: Int.random(in: 4...7), healthKitId: UUID().uuidString, detailedData: detail)
            s.stopReason = reasons
            s.isOpenWater = false
            context.insert(s)
        }

        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: .now))!
        let workouts: [(Int, String, String, [WorkoutSet], String)] = [
            (0, "Technique: long exhale", "Technique", [
                WorkoutSet(type: "Warm-up", reps: 1, distance: 200, rest: 0, instructions: "Easy, breathe every 3"),
                WorkoutSet(type: "Drill", reps: 6, distance: 50, rest: 20, instructions: "Catch-up drill, hum the exhale"),
                WorkoutSet(type: "Main", reps: 4, distance: 100, rest: 30, instructions: "Smooth, count strokes"),
                WorkoutSet(type: "Cool Down", reps: 1, distance: 100, rest: 0, instructions: "Choice")
            ], "4x50 drill + 4x100 smooth, 20 s rest"),
            (2, "Steady intervals", "Steady intervals", [
                WorkoutSet(type: "Warm-up", reps: 1, distance: 200, rest: 0, instructions: "Easy"),
                WorkoutSet(type: "Main", reps: 3, distance: 200, rest: 30, instructions: "Same pace each one"),
                WorkoutSet(type: "Cool Down", reps: 1, distance: 100, rest: 0, instructions: "Easy")
            ], "3x150 steady, 30 s rest"),
            (4, "Long swim: 20 minutes", "Long swim", [
                WorkoutSet(type: "Warm-up", reps: 1, distance: 150, rest: 0, instructions: "Easy"),
                WorkoutSet(type: "Main", reps: 1, distance: 600, rest: 0, instructions: "About 20 minutes without stopping, relaxed"),
                WorkoutSet(type: "Cool Down", reps: 1, distance: 100, rest: 0, instructions: "Easy backstroke")
            ], "10 minutes continuous, then 4x50 easy")
        ]
        for (offset, title, focus, sets, short) in workouts {
            let w = Workout(scheduledDate: cal.date(byAdding: .day, value: offset, to: tomorrow)!, title: title,
                            totalDistance: sets.reduce(0) { $0 + $1.reps * $1.distance }, focus: focus, effortLevel: "5-6/10",
                            sets: sets, notes: "Skill goal: relaxed breathing\n\n\(Workout.shortVersionPrefix) \(short)")
            context.insert(w)
        }
        guard ((try? context.fetchCount(FetchDescriptor<ChatMessage>())) ?? 0) == 0 else { try? context.save(); return }
        // An old free-text answer from the previous app (archived, rendered as Markdown).
        let legacyQ = ChatMessage(content: "Make the weekdays a bit easier", isUser: true, timestamp: .now.addingTimeInterval(-40 * 86_400))
        legacyQ.isArchived = true
        let legacyA = ChatMessage(content: """
        ## ✅ Weekday Sessions Lightened
        ---
        Monday and Wednesday are now **1,200 yd** each:
        - Warm-up 200 yd easy
        - 6 × 100 yd at moderate effort, 30 s rest
        - Cool down 200 yd
        """, isUser: false, timestamp: .now.addingTimeInterval(-40 * 86_400 + 60))
        legacyA.isArchived = true
        context.insert(legacyQ)
        context.insert(legacyA)

        let q = ChatMessage(content: "Is this week's long swim a little light? 350 yd?", isUser: true, timestamp: .now.addingTimeInterval(-3_600))
        q.kind = .question
        q.status = .answered
        let a = ChatMessage(content: CoachReply(
            headline: "Right for week one; it grows 15% a week from here.",
            bullets: ["You swam 500 yd on Nov 26, so 350 yd should feel easy", "Your 2,000 yd best says you'll rebuild faster than a beginner",
                      "Finish it feeling you could do more, then we add distance"],
            detail: "Starting at your own estimate keeps the first weeks easy enough to stay consistent. Because your previous best is far above today's level, the long swim grows about 15% a week until it reaches half of that best, then about 10%.",
            stats: [.init(label: "Long swim this week", value: "350 yd"), .init(label: "Best ever", value: "2,000 yd"), .init(label: "Last swim", value: "500 yd")],
            chart: "longest",
            followUps: ["Make it longer", "What should next week look like?", "How do I stop getting bored?"]).encoded,
            isUser: false, timestamp: .now.addingTimeInterval(-3_540))
        a.kind = .answer
        a.questionId = q.id
        a.isRead = true
        context.insert(q)
        context.insert(a)
        try? context.save()
    }

    private static func makeSets(longest: Double, total: Double, minutes: Double) -> [SwimSet] {
        var remaining = total - longest
        var sets: [SwimSet] = []
        func set(_ d: Double, rest: Double) -> SwimSet {
            let dur = d / total * minutes * 60 * 0.8
            let laps = (0..<max(Int(d / 25), 1)).map { _ in LapData(distance: 25, duration: dur / max(d / 25, 1), strokeCount: 18, swolf: 44, pace: 2.2, strokeType: "Freestyle", heartRate: 128) }
            return SwimSet(laps: laps, restAfter: rest, totalDistance: d, totalDuration: dur, averageSWOLF: 44,
                           averagePace: (dur / 60) / (d / 100), strokeType: "Freestyle", averageHeartRate: 128, maxHeartRate: 145)
        }
        sets.append(set(longest, rest: 45))
        while remaining >= 100 {
            sets.append(set(100, rest: 30))
            remaining -= 100
        }
        return sets
    }
}

/// Screens that can be opened at launch for simulator walkthroughs: DEBUG_SCREEN=workout|adjust|checkin|log|knows|chat|onboarding
enum DebugScreen: String, Identifiable {
    case workout, adjust, checkin, log, knows, chat, onboarding, importplan, bay, settings, plan
    var id: String { rawValue }
}

/// Previews (and applies on tap) Documents/plan.json for walkthroughs of the Claude import.
struct DebugImportView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var preview: ClaudeBridge.PlanPreview?
    @State private var error = ""

    var body: some View {
        Group {
            if let preview {
                PlanImportPreview(preview: preview) { try? ClaudeBridge.apply(preview, context: modelContext) }
            } else {
                Text(error)
            }
        }
        .onAppear {
            guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            do {
                let data = try Data(contentsOf: docs.appendingPathComponent("plan.json"))
                preview = try ClaudeBridge.preview(planData: data, phases: SeasonPlanStore.fetch(modelContext).map(\.snapshot))
                if ProcessInfo.processInfo.environment["DEBUG_IMPORT_APPLY"] != nil, let preview {
                    try ClaudeBridge.apply(preview, context: modelContext)
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct DebugScreenView: View {
    let screen: DebugScreen
    @Query(sort: \Workout.scheduledDate) private var workouts: [Workout]
    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]

    var body: some View {
        switch screen {
        case .workout:
            if let w = workouts.first(where: { !$0.isCompleted && $0.scheduledDate >= Calendar.current.startOfDay(for: .now) }) {
                NavigationStack { WorkoutDetailView(workout: w) }
            }
        case .adjust: AdjustmentSheet(adjustment: .tooHard)
        case .checkin: if let s = sessions.first { PostSwimCheckInView(session: s) }
        case .log: LogSwimView()
        case .knows: CoachKnowsView()
        case .chat: CoachTimelineView()
        case .onboarding: OnboardingView()
        case .importplan: DebugImportView()
        case .bay: ScrollView { BayConditionsCard().padding() }.background(Color(.systemGroupedBackground))
        case .settings: SettingsView()
        case .plan: NavigationStack { SeasonPlanView() }
        }
    }
}
#endif
