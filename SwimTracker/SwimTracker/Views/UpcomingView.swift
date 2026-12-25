import SwiftUI
import SwiftData

struct UpcomingView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Workout.scheduledDate) private var allWorkouts: [Workout]
    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]
    @Query(sort: \SeasonPhase.order) private var phases: [SeasonPhase]

    @State private var showSettings = false
    @State private var saveError: String?
    @State private var confirmRebuild = false

    private var profile: AthleteProfile { ProfileStore.shared.profile }

    private var weekStart: Date { SeasonCalendar.weekStart(for: .now) }
    private var weekEnd: Date { Calendar.current.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart }

    private var thisWeek: [Workout] {
        allWorkouts.filter { $0.scheduledDate >= weekStart && $0.scheduledDate < weekEnd }
    }

    @AppStorage("skippedMissedWorkouts") private var skippedRaw = ""

    /// Undone workouts from earlier weeks (last 4 weeks), unless skipped. A kept week has nothing missed: what was left was optional.
    private func missedSwims(keptWeeks: Set<Date>) -> [Workout] {
        let skipped = Set(skippedRaw.split(separator: ",").map(String.init))
        let from = Calendar.current.date(byAdding: .day, value: -28, to: weekStart) ?? weekStart
        return allWorkouts.filter { !$0.isCompleted && $0.scheduledDate < weekStart && $0.scheduledDate >= from && !skipped.contains($0.id.uuidString)
            && !keptWeeks.contains(SeasonCalendar.weekStart(for: $0.scheduledDate)) }
    }

    private func skip(_ w: Workout) {
        skippedRaw = (skippedRaw.split(separator: ",").map(String.init) + [w.id.uuidString]).suffix(200).joined(separator: ",")
        Haptics.selection()
    }

    /// Moves a missed swim to the next swim day from today that has nothing planned (or today).
    private func reschedule(_ w: Workout) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let days = WeekPlanner.swimDays(profile: profile)
        let taken = Set(allWorkouts.filter { !$0.isCompleted && $0.id != w.id }.map { cal.startOfDay(for: $0.scheduledDate) })
        let target = (0..<14).compactMap { cal.date(byAdding: .day, value: $0, to: today) }
            .first { days.contains(cal.component(.weekday, from: $0)) && !taken.contains($0) } ?? today
        w.scheduledDate = cal.date(bySettingHour: 9, minute: 0, second: 0, of: target) ?? target
        try? modelContext.save()
        Haptics.success()
    }

    private var later: [Workout] {
        allWorkouts.filter { $0.scheduledDate >= weekEnd && !$0.isCompleted }
    }

    var body: some View {
        NavigationStack {
            List {
                let today = Calendar.current.startOfDay(for: .now)
                let metrics = TrainingMetrics.compute(swimSessions: Array(sessions), workouts: allWorkouts, profile: profile)
                let optional = WeekPlanner.optionalSwims(in: allWorkouts, currentWeek: metrics.currentWeek, profile: profile)
                let missed = missedSwims(keptWeeks: Set(metrics.seasonWeeks.filter(\.kept).map(\.weekStart)))
                if !profile.hasStarted() {
                    Section {
                        PreStartCard(profile: profile, firstWeek: [])
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                if let trip = profile.trips.first(where: { $0.end >= today && $0.start <= (Calendar.current.date(byAdding: .day, value: 14, to: today) ?? today) && $0.mode != .normal }) {
                    Section {
                        TripCard(trip: trip)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                Section {
                    WeekStrip(workouts: thisWeek, sessions: Array(sessions.prefix(30)), profile: profile)
                        .padding(.vertical, 6)
                    if profile.hasStarted() {
                        WeekGoals(week: metrics.currentWeek, profile: profile)
                    }
                    if thisWeek.isEmpty && !profile.hasStarted() {
                        Text("Nothing this week: training starts \(profile.trainingStartDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())). Week one is under Coming Up.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if thisWeek.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No swims planned this week yet.")
                                .font(.headline)
                            Button("Make This Week's Plan") { makePlan() }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(thisWeek) { workout in
                            NavigationLink {
                                WorkoutDetailView(workout: workout)
                            } label: {
                                WorkoutRow(workout: workout, isOptional: optional.contains(workout.id))
                            }
                            .swipeActions(edge: .leading) {
                                if !workout.isCompleted && !Calendar.current.isDateInToday(workout.scheduledDate) {
                                    Button("Today") { PlanActions.move(workout, to: .now, in: modelContext) }.tint(.blue)
                                }
                            }
                            .contextMenu {
                                if !workout.isCompleted { MoveDayButtons(workout: workout) }
                            }
                        }
                    }
                } header: {
                    Text("This Week")
                } footer: {
                    Text("Swim these on any days, in any order. The days shown are suggestions: swipe right on a swim to do it today, or touch and hold to pick another day."
                         + (thisWeek.contains(where: \.isBuiltIn) ? " Built-in plan for your \(currentPhaseName) phase; ask the coach to tailor it." : ""))
                }

                if !missed.isEmpty {
                    Section {
                        ForEach(missed) { workout in
                            NavigationLink {
                                WorkoutDetailView(workout: workout)
                            } label: {
                                WorkoutRow(workout: workout)
                            }
                            .swipeActions(edge: .trailing) {
                                Button("Skip") { skip(workout) }.tint(.gray)
                                Button("Reschedule") { reschedule(workout) }.tint(.blue)
                            }
                            .contextMenu {
                                Button("Reschedule", systemImage: "calendar.badge.plus") { reschedule(workout) }
                                Button("Skip", systemImage: "forward") { skip(workout) }
                            }
                        }
                    } header: {
                        Text("Missed")
                    } footer: {
                        Text("Swipe to reschedule to your next free swim day or skip. Open one to mark it done on the day you swam it.")
                    }
                }

                if !later.isEmpty {
                    Section("Coming Up") {
                        ForEach(later) { workout in
                            NavigationLink {
                                WorkoutDetailView(workout: workout)
                            } label: {
                                WorkoutRow(workout: workout, isOptional: optional.contains(workout.id))
                            }
                        }
                    }
                }

                TripsSection(showBudget: false)

                if let phase = SeasonPlanner.currentPhase(in: phases.map(\.snapshot))?.kind,
                   phase == .build || phase == .openWater || phase == .taper {
                    Section {
                        BayConditionsCard()
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }

                Section {
                    Button {
                        confirmRebuild = true
                    } label: {
                        Label("Rebuild Built-in Plan", systemImage: "arrow.clockwise")
                    }
                } footer: {
                    Text("Plans what's left of this week, or next week once this one is done, from your phase and recent swims. Coach-made workouts are kept.")
                }

                Section {
                    NavigationLink {
                        SeasonPlanView()
                    } label: {
                        SeasonPlanSummary(phases: phases)
                    }
                } header: {
                    Text("Season Plan")
                } footer: {
                    Text(WeekPlanner.rampText(profile))
                }

                Section {
                    let items = RaceReadiness.items(swims: sessions.map(MilestoneSwim.init), profile: profile, phases: phases.map(\.snapshot))
                    ForEach(items) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(item.done ? .green : .secondary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(item.done ? "done" : "not yet")
                    }
                } header: {
                    Text("Race Readiness")
                } footer: {
                    Text("Built from your logged swims. Open water always with a group or supervision.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Plan")
            .toolbar {
                #if DEBUG
                if allWorkouts.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            WorkoutSeeder.seedTestWorkouts(modelContext: modelContext)
                        } label: {
                            Label("Seed Test Data", systemImage: "testtube.2")
                        }
                    }
                }
                #endif
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .confirmationDialog("Rebuild the built-in plan?", isPresented: $confirmRebuild, titleVisibility: .visible) {
                Button("Rebuild") { makePlan() }
            }
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private var currentPhaseName: String {
        SeasonPlanner.currentPhase(in: phases.map(\.snapshot))?.name ?? "current"
    }

    private func makePlan() {
        do {
            try PlanActions.generateWeek(in: modelContext, sessions: Array(sessions), workouts: allWorkouts, phases: phases)
            Haptics.success()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// Shared entry point for building the built-in week (Plan tab, Dashboard, app launch).
enum PlanActions {
    @MainActor
    static func generateWeek(in context: ModelContext, sessions: [SwimSession], workouts: [Workout], phases: [SeasonPhase]) throws {
        let profile = ProfileStore.shared.profile
        let specs = phases.map(\.snapshot)
        let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(sessions, workouts: workouts), workouts: workouts.map(WorkoutPoint.init),
                                             profile: profile, phases: specs)
        try WeekPlanner.generate(in: context, profile: profile, phases: specs, metrics: snapshot.metrics,
                                 currentLevel: snapshot.projection.currentLevel ?? snapshot.metrics.currentLongestContinuous,
                                 previousBest: { let ex = PaceFilter.excludedKeys(sessions); return sessions.filter { !ex.contains($0.recordKey) }.map(\.longestContinuousDistance).max() }(),
                                 thresholdSecondsPer100: ThresholdPace.series(sessions.filter { $0.isTimeTrial == true }
                                     .map { ThresholdPace.Test(date: $0.date, distance: $0.distance, minutes: $0.duration) }).last?.secondsPer100)
    }

    /// Moves a swim to another day this week, and its copy on the Watch with it.
    @MainActor
    static func move(_ workout: Workout, to day: Date, in context: ModelContext) {
        let all = (try? context.fetch(FetchDescriptor<Workout>())) ?? []
        let moves = WeekPlanner.move(workout, to: day, among: all)
        guard !moves.isEmpty else { return }
        try? context.save()
        Haptics.success()
        Task { await WatchScheduler.shared.follow(moves, hour: max(ProfileStore.shared.profile.workoutReminderHour - 1, 5)) }
    }

    /// Plans the rest of this week, or next week, when no swim is open. Runs once more after the change to flexible weeks.
    @MainActor
    static func ensureWeekPlanned(in context: ModelContext) {
        let defaults = UserDefaults.standard
        guard WeekPlanner.needsPlan(in: context) || !defaults.bool(forKey: WeekPlanner.flexibleWeeksKey) else { return }
        defaults.set(true, forKey: WeekPlanner.flexibleWeeksKey)
        let sessions = (try? context.fetch(FetchDescriptor<SwimSession>())) ?? []
        let workouts = (try? context.fetch(FetchDescriptor<Workout>())) ?? []
        let phases = SeasonPlanStore.fetch(context)
        try? generateWeek(in: context, sessions: sessions, workouts: workouts, phases: phases)
    }
}

// MARK: - Workout Detail Sheet

struct WorkoutDetailSheet: View {
    let workout: Workout
    @Binding var completionDate: Date
    @Binding var completionDuration: Double
    let onCancel: () -> Void
    let onComplete: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(workout.title)
                            .font(.title3.bold())
                        Text(workout.scheduledDate, style: .date)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 20) {
                        Label("\(workout.actualTotalDistance)yd", systemImage: "arrow.left.and.right")
                        Label(workout.effortLevel, systemImage: "flame.fill")
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(.blue)
                }

                if !workout.sets.isEmpty {
                    Section("Sets") {
                        ForEach(workout.sets) { set in
                            SetRow(set: set)
                        }
                    }
                }

                if let short = workout.shortVersion {
                    Section("Short on Time? (~25 min)") {
                        Text(short)
                            .font(.subheadline)
                    }
                }

                if let notes = workout.notesWithoutShortVersion {
                    Section("Coach Notes") {
                        Text(notes)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Mark Complete") {
                    DatePicker("Date", selection: $completionDate, displayedComponents: .date)

                    NumberRow(title: "Time", value: Binding(get: { Int(completionDuration) }, set: { completionDuration = Double($0) }),
                              unit: "min", step: 5, range: 1...600)

                    Button {
                        onComplete()
                    } label: {
                        Label("Mark Complete", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                            .font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Workout Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: onCancel)
                }
            }
        }
    }
}

// MARK: - Workout Card

struct WorkoutCard: View {
    let workout: Workout
    let onComplete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(workout.title)
                        .font(.headline)
                    Text(workout.scheduledDate, style: .date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if workout.shortVersion != nil {
                    Text("25-min option")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
            }

            // Stats row
            HStack(spacing: 16) {
                Label("\(workout.actualTotalDistance)yd", systemImage: "arrow.left.and.right")
                Label(workout.focus, systemImage: "target")
                Label(workout.effortLevel, systemImage: "flame.fill")
            }
            .font(.caption.bold())
            .foregroundStyle(Color.accentColor)

        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the sets and lets you mark it complete")
    }
}

// MARK: - Set Row

struct SetRow: View {
    let set: WorkoutSet

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(set.type)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(colorForType(set.type), in: Capsule())

            Text("\(set.reps)\u{00D7}\(set.distance)yd")
                .font(.caption.monospaced())

            if set.rest > 0 {
                Text("(rest: \(set.rest)s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("- \(set.instructions)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private func colorForType(_ type: String) -> Color {
        switch type {
        case "Warm-up": return .orange
        case "KICK": return .green
        case "PULL": return .purple
        case "Main": return .blue
        case "Anaerobic": return .red
        case "Open Water": return .teal
        default: return .gray
        }
    }
}

#Preview {
    UpcomingView()
        .modelContainer(for: [SwimSession.self, Workout.self, SeasonPhase.self], inMemory: true)
}
