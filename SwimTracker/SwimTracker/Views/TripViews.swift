import SwiftUI
import SwiftData

/// The 15-minute routine for days away without a pool (bands for shoulders, core). Strength sessions count too.
enum DrylandRoutine {
    static let steps: [String] = [
        "2 min arm circles and shoulder rolls",
        "3 × 15 band pull-aparts",
        "3 × 12 band external rotations each arm",
        "3 × 10 band Y-T-W raises",
        "3 × 30 s plank, 3 × 20 s side plank each side",
        "2 × 12 dead bugs, slow",
        "1 min streamline stretch overhead"
    ]
}

/// Add or edit a trip.
struct TripEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var store = ProfileStore.shared
    @State var trip: Trip
    var isNew: Bool

    init(trip: Trip? = nil) {
        let cal = Calendar.current
        let start = cal.startOfDay(for: .now)
        _trip = State(initialValue: trip ?? Trip(start: start, end: cal.date(byAdding: .day, value: 13, to: start) ?? start))
        isNew = trip == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Leave", selection: $trip.start, displayedComponents: .date)
                    DatePicker("Back", selection: $trip.end, in: trip.start..., displayedComponents: .date)
                    LabeledContent("Length", value: "\(trip.days) day\(trip.days == 1 ? "" : "s")")
                }
                Section {
                    Picker("Swimming", selection: $trip.mode) {
                        ForEach(Trip.Mode.allCases) { Label($0.label, systemImage: $0.systemImage).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("What's possible")
                } footer: {
                    Text(trip.mode == .noSwim
                         ? "No swims planned. A 15-minute band and core routine is suggested most days, and strength sessions count. Nothing is marked missed and your streak is safe."
                         : trip.mode == .hotelPool ? "Short easy swims on your swim days, nothing long or hard. Nothing is marked missed."
                         : "The plan carries on as normal.")
                }
                Section("Note") {
                    TextField("Optional, e.g. Tokyo offsite", text: $trip.note)
                }
                if !isNew {
                    Section {
                        Button("Delete Trip", role: .destructive) {
                            store.profile.trips.removeAll { $0.id == trip.id }
                            replan()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "Add a Trip" : "Edit Trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let i = store.profile.trips.firstIndex(where: { $0.id == trip.id }) {
                            store.profile.trips[i] = trip
                        } else {
                            store.profile.trips.append(trip)
                        }
                        store.profile.trips.sort { $0.start < $1.start }
                        replan()
                        Haptics.success()
                        dismiss()
                    }
                }
            }
        }
    }

    /// Rebuild the built-in week so trip days lose (or regain) their swims.
    private func replan() {
        let sessions = (try? modelContext.fetch(FetchDescriptor<SwimSession>())) ?? []
        let workouts = (try? modelContext.fetch(FetchDescriptor<Workout>())) ?? []
        let phases = SeasonPlanStore.fetch(modelContext)
        try? PlanActions.generateWeek(in: modelContext, sessions: sessions, workouts: workouts, phases: phases)
    }
}

/// Settings and Plan: expected travel and the list of trips.
struct TripsSection: View {
    @State private var store = ProfileStore.shared
    @State private var editing: Trip?
    @State private var adding = false
    var showBudget = true

    var body: some View {
        Section {
            if showBudget {
                Stepper(value: $store.profile.expectedTravelWeeksPerQuarter, in: 0...6) {
                    LabeledContent("Expected travel", value: "\(store.profile.expectedTravelWeeksPerQuarter) wk / quarter")
                }
            }
            ForEach(store.profile.trips.filter { $0.end >= Calendar.current.startOfDay(for: .now) }) { t in
                Button { editing = t } label: { TripRow(trip: t) }
                    .buttonStyle(.plain)
            }
            Button { adding = true } label: { Label("Add a Trip", systemImage: "airplane") }
        } header: {
            Text("Travel")
        } footer: {
            Text("Add trips when the dates are known. Until then the projection allows for about \(store.profile.expectedTravelWeeksPerQuarter) weeks away per quarter. Trip weeks are never marked missed; the week after a trip is a re-entry week.")
        }
        .sheet(item: $editing) { TripEditor(trip: $0) }
        .sheet(isPresented: $adding) { TripEditor() }
    }
}

struct TripRow: View {
    let trip: Trip

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: trip.mode.systemImage).foregroundStyle(Color.accentColor).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(trip.note.isEmpty ? "Trip" : trip.note).font(.body)
                Text("\(trip.start.formatted(.dateTime.month(.abbreviated).day())) – \(trip.end.formatted(.dateTime.month(.abbreviated).day())) · \(trip.mode.label)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Plan tab: the trip now or in the next 2 weeks, with what to do.
struct TripCard: View {
    let trip: Trip

    var body: some View {
        let now = Calendar.current.startOfDay(for: .now)
        let away = trip.contains(now)
        VStack(alignment: .leading, spacing: 8) {
            CardHeader(away ? "Travelling now" : "Trip coming up", systemImage: trip.mode.systemImage)
            Text("\(trip.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) – \(trip.end.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · \(trip.mode.label)")
                .font(.subheadline)
            if trip.mode == .noSwim {
                Text("Most days, 15 minutes with a band:").font(.subheadline.weight(.semibold))
                ForEach(DrylandRoutine.steps, id: \.self) { step in
                    Label(step, systemImage: "circle.fill").labelStyle(BulletLabelStyle()).font(.subheadline)
                }
                Text("Strength sessions count. Nothing is marked missed.").font(.footnote).foregroundStyle(.secondary)
            } else if trip.mode == .hotelPool {
                Text("Short easy swims on your swim days, 20 minutes, nothing hard.").font(.subheadline)
            }
            if !away {
                Text("The week before is slightly fuller and the trip replaces your lighter week. After you're back: one re-entry week before the plan progresses.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }
}

private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Color.accentColor).frame(width: 5, height: 5).offset(y: -2)
            configuration.title
        }
    }
}

/// Before the training start day: a calm preview instead of empty or "behind" states.
struct PreStartCard: View {
    let profile: AthleteProfile
    let firstWeek: [Workout]

    var body: some View {
        let start = profile.trainingStartDate
        VStack(alignment: .leading, spacing: 10) {
            CardHeader("Training starts \(start.formatted(.dateTime.weekday(.wide).month(.wide).day()))", systemImage: "calendar.badge.clock")
            Text("Nothing to do until then: no swims planned, nothing counts as missed. Rest, sleep, and keep up your strength work.")
                .font(.subheadline).foregroundStyle(.secondary)
            if !firstWeek.isEmpty {
                Text("Week one").font(.subheadline.weight(.semibold))
                ForEach(firstWeek) { w in
                    NavigationLink { WorkoutDetailView(workout: w) } label: {
                        HStack {
                            Text(w.scheduledDate.formatted(.dateTime.weekday(.abbreviated))).font(.subheadline.weight(.semibold)).frame(width: 40, alignment: .leading)
                            Text(w.title).font(.subheadline).lineLimit(1)
                            Spacer()
                            Text("\(w.actualTotalDistance.formatted()) yd").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .cardStyle()
    }
}
