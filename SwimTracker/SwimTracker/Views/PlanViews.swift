import SwiftUI
import SwiftData

// MARK: - Week strip

/// Seven days of the current week: swims done and suggested days for the rest, plus usual strength days.
/// A suggested day that passes isn't a miss; the swim stays open for the rest of the week.
struct WeekStrip: View {
    let workouts: [Workout]
    let sessions: [SwimSession]
    let profile: AthleteProfile
    var today: Date = .now

    enum DayState { case done, today, upcoming, rest }

    struct Day: Identifiable {
        let id: Date
        let state: DayState
        let isStrength: Bool
        let isToday: Bool
        let label: String
    }

    static func days(workouts: [Workout], sessions: [SwimSession], profile: AthleteProfile, today: Date) -> [Day] {
        let cal = Calendar.current
        let start = SeasonCalendar.weekStart(for: today)
        let todayStart = cal.startOfDay(for: today)
        return (0..<7).compactMap { i -> Day? in
            guard let day = cal.date(byAdding: .day, value: i, to: start) else { return nil }
            let weekday = cal.component(.weekday, from: day)
            let swam = sessions.contains { cal.isDate($0.date, inSameDayAs: day) }
            let done = workouts.contains { $0.isCompleted && cal.isDate($0.displayDate, inSameDayAs: day) }
            let planned = day >= todayStart && workouts.contains { !$0.isCompleted && cal.isDate($0.scheduledDate, inSameDayAs: day) }
            let state: DayState
            if swam || done { state = .done }
            else if planned && cal.isDate(day, inSameDayAs: today) { state = .today }
            else if planned { state = .upcoming }
            else { state = .rest }
            return Day(id: day, state: state, isStrength: profile.strengthDays.contains(weekday),
                       isToday: cal.isDate(day, inSameDayAs: today),
                       label: String(AthleteProfile.weekdayName(weekday, short: true).prefix(1)))
        }
    }

    var body: some View {
        let days = Self.days(workouts: workouts, sessions: sessions, profile: profile, today: today)
        HStack(spacing: 4) {
            ForEach(days) { d in
                VStack(spacing: 4) {
                    Text(d.label)
                        .font(.caption2.weight(d.isToday ? .bold : .regular))
                        .foregroundStyle(d.isToday ? Color.accentColor : .secondary)
                    ZStack {
                        Circle()
                            .fill(fill(d.state))
                            .overlay(Circle().stroke(d.isToday ? Color.accentColor : .clear, lineWidth: 2))
                        Image(systemName: icon(d.state))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(iconColor(d.state))
                    }
                    .frame(width: 32, height: 32)
                    Image(systemName: "dumbbell.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .opacity(d.isStrength ? 1 : 0)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibility(d))
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func fill(_ s: DayState) -> Color {
        switch s {
        case .done: return .green
        case .today: return Color.accentColor.opacity(0.18)
        case .upcoming: return Color(.tertiarySystemFill)
        case .rest: return .clear
        }
    }

    private func icon(_ s: DayState) -> String {
        switch s {
        case .done: return "checkmark"
        case .today, .upcoming: return "figure.pool.swim"
        case .rest: return "minus"
        }
    }

    private func iconColor(_ s: DayState) -> Color {
        switch s {
        case .done: return .white
        case .today: return Color.accentColor
        case .upcoming: return .secondary
        case .rest: return Color.secondary.opacity(0.4)
        }
    }

    private func accessibility(_ d: Day) -> String {
        let day = d.id.formatted(.dateTime.weekday(.wide))
        let state: String
        switch d.state {
        case .done: state = "swim done"
        case .today: state = "swim suggested today"
        case .upcoming: state = "swim suggested"
        case .rest: state = "no swim"
        }
        return "\(day): \(state)\(d.isStrength ? ", usual strength day" : "")"
    }
}

// MARK: - Move to another day

/// Days left this week for a swim. Picking a day with another open swim trades the two.
struct MoveDayMenu<MenuLabel: View>: View {
    let workout: Workout
    @ViewBuilder var label: () -> MenuLabel

    var body: some View {
        Menu {
            MoveDayButtons(workout: workout)
        } label: {
            label()
        }
    }
}

struct MoveDayButtons: View {
    @Environment(\.modelContext) private var modelContext
    @Query(filter: #Predicate<Workout> { !$0.isCompleted }) private var open: [Workout]
    let workout: Workout

    var body: some View {
        let cal = Calendar.current
        ForEach(WeekPlanner.daysLeft(), id: \.self) { day in
            if !cal.isDate(day, inSameDayAs: workout.scheduledDate) {
                let other = open.first { $0.id != workout.id && cal.isDate($0.scheduledDate, inSameDayAs: day) }
                Button {
                    PlanActions.move(workout, to: day, in: modelContext)
                } label: {
                    Text(cal.isDateInToday(day) ? "Today" : day.formatted(.dateTime.weekday(.wide)))
                    if let other { Text(other.title) }
                }
            }
        }
    }
}

// MARK: - Workout row

struct WorkoutRow: View {
    let workout: Workout
    /// The week can be kept without it.
    var isOptional = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 2) {
                if WeekPlanner.isStillOpenThisWeek(workout) {
                    Text("Any")
                        .font(.caption.weight(.semibold))
                    Text("day")
                        .font(.caption.weight(.semibold))
                } else {
                    Text(workout.displayDate.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Calendar.current.isDateInToday(workout.displayDate) ? Color.accentColor : .secondary)
                    Text(workout.displayDate.formatted(.dateTime.day()))
                        .font(.title3.weight(.bold).monospacedDigit())
                }
            }
            .frame(minWidth: 40)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(workout.title)
                        .font(.headline)
                    if workout.isCompleted {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            .accessibilityLabel("Done")
                    }
                }
                Text(WorkoutPurpose.oneLine(for: workout))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text([isOptional ? "Optional" : nil, workout.isLongSwim && !workout.title.lowercased().contains("long swim") ? "Longer swim" : nil, "\(workout.actualTotalDistance.formatted()) yd", "~\(WorkoutPurpose.estimatedMinutes(workout)) min",
                      workout.shortVersion != nil ? "25\u{2011}min\u{00A0}option" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

enum WorkoutPurpose {
    static func oneLine(for w: Workout) -> String {
        let f = w.focus.lowercased()
        if f.contains("long") { return "Build endurance: swim the main set without stopping, at an easy pace." }
        if f.contains("technique") { return "Make swimming easier: drills and short repeats with one skill to focus on." }
        if f.contains("interval") || f.contains("steady") { return "Build steady pace: even repeats with short rests." }
        if f.contains("open") { return "Open water practice: sighting, pacing and cold water, with a group." }
        return w.focus
    }

    /// About 2:20 per 100 yd swimming plus rest between repeats.
    static func estimatedMinutes(_ w: Workout) -> Int {
        let swim = Double(w.actualTotalDistance) / 100 * 2.33
        let rest = w.sets.reduce(0.0) { $0 + Double(max($1.reps - 1, 0) * $1.rest) } / 60
        return max(Int((swim + rest).rounded()), 5)
    }
}

// MARK: - Workout detail (readable at the pool)

struct WorkoutDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let workout: Workout
    @State private var showLog = false
    @State private var showQuickDone = false
    @State private var quickMinutes = 30
    @State private var doneDate = Date.now
    @State private var doneEffort = 5
    @State private var saveError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(WeekPlanner.isStillOpenThisWeek(workout) ? "Any day this week" : workout.displayDate.formatted(.dateTime.weekday(.wide).month().day()))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(workout.title)
                        .font(.largeTitle.weight(.bold))
                    Text(WorkoutPurpose.oneLine(for: workout))
                        .font(.title3)
                    HStack(spacing: 16) {
                        Label("\(workout.actualTotalDistance.formatted()) yd", systemImage: "arrow.left.and.right")
                        Label("~\(WorkoutPurpose.estimatedMinutes(workout)) min", systemImage: "clock")
                        Label(workout.effortLevel, systemImage: "flame")
                    }
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                    Text(workout.isBuiltIn ? "From your built-in plan" : "From your coach")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 0) {
                    ForEach(Array(workout.sets.enumerated()), id: \.offset) { i, set in
                        SetBlock(index: i + 1, set: set)
                        if i < workout.sets.count - 1 { Divider() }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                if workout.focus.lowercased().contains("open") || workout.sets.contains(where: { $0.type == "Open Water" }) {
                    BayConditionsCard(day: workout.scheduledDate)
                }

                if let short = workout.shortVersion {
                    infoCard(title: "Short on time? (~25 min)", systemImage: "bolt.fill", text: short, tint: .orange)
                }
                if let notes = workout.notesWithoutShortVersion {
                    infoCard(title: "Coach notes", systemImage: "text.bubble", text: notes, tint: .accentColor)
                }

                if !workout.isCompleted, isThisWeek {
                    MoveDayMenu(workout: workout) {
                        Label("Swim It Another Day", systemImage: "calendar")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }

                if !workout.isCompleted {
                    if workout.isOpenWater {
                        infoCard(title: "Apple Watch", systemImage: "applewatch",
                                 text: "Start Open Water Swim in the Watch's Workout app. The swim comes back through Apple Health and ticks this off.", tint: .accentColor)
                    } else {
                        WatchSendSection(workout: workout)
                    }
                }

                if !workout.isCompleted {
                    VStack(spacing: 12) {
                        Button {
                            showLog = true
                        } label: {
                            Label("Log This Swim", systemImage: "square.and.pencil")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        Button {
                            quickMinutes = WorkoutPurpose.estimatedMinutes(workout)
                            // A past workout defaults to its own day; today's or a future one to now.
                            doneDate = workout.scheduledDate < Calendar.current.startOfDay(for: .now)
                                ? (Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: workout.scheduledDate) ?? .now) : .now
                            doneEffort = Int(workout.effortLevel.compactMap(\.wholeNumberValue).first ?? 5)
                            showQuickDone = true
                        } label: {
                            Label("Mark Done as Planned", systemImage: "checkmark.circle")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                    }
                    Text("Swimming with an Apple Watch? Just swim: the app imports it and ticks this off.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Done", systemImage: "checkmark.seal.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(workout.focus)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLog) {
            LogSwimView(plannedWorkout: workout)
        }
        .sheet(isPresented: $showQuickDone) {
            NavigationStack {
                Form {
                    Section {
                        DatePicker("When", selection: $doneDate, in: ...Date.now, displayedComponents: [.date, .hourAndMinute])
                        NumberRow(title: "Time", value: $quickMinutes, unit: "min", step: 5, range: 1...600)
                        Stepper(value: $doneEffort, in: 1...10) {
                            LabeledContent("How hard did it feel?", value: "\(doneEffort)/10")
                        }
                    } footer: {
                        Text("Logs \(workout.actualTotalDistance.formatted()) yd as planned. Use Log This Swim to enter different distances or what made you stop.")
                    }
                }
                .navigationTitle("Mark Done")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showQuickDone = false } }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { markDone(); showQuickDone = false } }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private var isThisWeek: Bool { SeasonCalendar.weekStart(for: workout.scheduledDate) == SeasonCalendar.weekStart(for: .now) }

    private func infoCard(title: String, systemImage: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle(tint)
            Text(text)
                .font(.body)
        }
        .cardStyle()
    }

    private func markDone() {
        let now = doneDate
        workout.isCompleted = true
        workout.completedDate = now
        // Already imported from the Watch or logged that day? Link that swim instead of adding a second copy.
        let unlinked = ((try? modelContext.fetch(FetchDescriptor<SwimSession>())) ?? []).filter { $0.workoutId == nil }
        if let i = AutoImportService.matchingManualSession(date: now, distance: Double(workout.actualTotalDistance), in: unlinked) {
            unlinked[i].workoutId = workout.id.uuidString
            workout.completedDate = unlinked[i].date
        } else {
            modelContext.insert(SwimSession(date: now, distance: Double(workout.actualTotalDistance), duration: Double(quickMinutes),
                                            notes: "\(workout.title) (marked done)", difficulty: doneEffort, workoutId: workout.id.uuidString))
        }
        do {
            try modelContext.save()
            Haptics.success()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// One set, large and readable at the pool.
struct SetBlock: View {
    let index: Int
    let set: WorkoutSet

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(set.type.uppercased())
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 4) {
                Text(set.reps > 1 ? "\(set.reps) × \(set.distance) yd" : "\(set.distance) yd")
                    .font(.title2.weight(.bold).monospacedDigit())
                    .fontDesign(.rounded)
                if set.rest > 0 && set.reps > 1 {
                    Text("\(set.rest) s rest between")
                        .font(.headline)
                        .foregroundStyle(Color.accentColor)
                }
                if !set.instructions.isEmpty {
                    Text(set.instructions)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Next swim card (Dashboard)

struct NextSwimCard: View {
    let workout: Workout?
    var isOptional = false
    var onMakePlan: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Next Swim", systemImage: "figure.pool.swim")
                .font(.headline)
            if let w = workout {
                NavigationLink {
                    WorkoutDetailView(workout: w)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text((WeekPlanner.isStillOpenThisWeek(w) ? "Any day this week" : dayLabel(w.scheduledDate)) + (isOptional ? " · Optional" : ""))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                            Spacer()
                            Text("\(w.actualTotalDistance.formatted()) yd · ~\(WorkoutPurpose.estimatedMinutes(w)) min")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(w.title)
                            .font(.title3.weight(.semibold))
                        Text(WorkoutPurpose.oneLine(for: w))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let main = w.sets.first(where: { $0.type == "Main" }) {
                            Text("Main set: " + (main.reps > 1 ? "\(main.reps) × \(main.distance) yd, \(main.rest) s rest" : "\(main.distance) yd continuous"))
                                .font(.subheadline.weight(.medium))
                        }
                        HStack {
                            Text("Open workout")
                                .font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Text("Nothing planned yet.")
                    .foregroundStyle(.secondary)
                Button("Plan My Week", action: onMakePlan)
                    .buttonStyle(.borderedProminent)
            }
        }
        .cardStyle()
    }

    private func dayLabel(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return "Today" }
        if Calendar.current.isDateInTomorrow(d) { return "Tomorrow" }
        return d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }
}
