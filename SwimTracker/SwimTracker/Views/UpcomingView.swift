import SwiftUI
import SwiftData

struct UpcomingView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(
        filter: #Predicate<Workout> { !$0.isCompleted },
        sort: \Workout.scheduledDate
    ) private var openWorkouts: [Workout]
    /// Not-yet-done workouts from today on. Missed past workouts stay stored for planned-vs-done stats.
    private var upcomingWorkouts: [Workout] {
        let today = Calendar.current.startOfDay(for: .now)
        return openWorkouts.filter { $0.scheduledDate >= today }
    }

    @Query(sort: \SeasonPhase.order) private var phases: [SeasonPhase]

    @State private var selectedWorkout: Workout? = nil
    @State private var completionDate: Date = .now
    @State private var completionDuration: Double = 30
    @State private var showSettings = false
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        SeasonPlanView()
                    } label: {
                        SeasonPlanSummary(phases: phases)
                    }
                } header: {
                    Text("Season Plan")
                }

                Section {
                    if upcomingWorkouts.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No workouts scheduled")
                                .font(.headline)
                            Text("Ask the coach in the Coach tab to plan your week.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(upcomingWorkouts) { workout in
                            Button {
                                openWorkout(workout)
                            } label: {
                                WorkoutCard(workout: workout) {
                                    openWorkout(workout)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("Next Workouts")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Upcoming")
            .toolbar {
                #if DEBUG
                if upcomingWorkouts.isEmpty {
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
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .sheet(item: $selectedWorkout) { workout in
                WorkoutDetailSheet(
                    workout: workout,
                    completionDate: $completionDate,
                    completionDuration: $completionDuration,
                    onCancel: { selectedWorkout = nil },
                    onComplete: {
                        markCompleted(workout, date: completionDate, duration: completionDuration)
                        selectedWorkout = nil
                    }
                )
            }
        }
    }

    private func openWorkout(_ workout: Workout) {
        completionDate = .now
        completionDuration = Double(workout.actualTotalDistance) / 50.0
        selectedWorkout = workout
    }

    private func markCompleted(_ workout: Workout, date: Date, duration: Double) {
        workout.isCompleted = true
        workout.completedDate = date

        let difficulty = parseDifficulty(from: workout.effortLevel)
        let session = SwimSession(
            date: date,
            distance: Double(workout.actualTotalDistance),
            duration: duration,
            notes: "\(workout.title) — \(workout.focus)",
            difficulty: difficulty,
            workoutId: workout.id.uuidString
        )
        modelContext.insert(session)
        do {
            try modelContext.save()
            Haptics.success()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func parseDifficulty(from effortLevel: String) -> Int {
        let digits = effortLevel.compactMap { $0.wholeNumberValue }
        return digits.max() ?? 5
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
