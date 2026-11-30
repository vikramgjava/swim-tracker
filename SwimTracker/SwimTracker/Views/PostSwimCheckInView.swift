import SwiftUI
import SwiftData

/// Multi-select chips for "what made you stop?".
struct StopReasonPicker: View {
    @Binding var selection: Set<StopReason>

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 8)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(StopReason.allCases) { reason in
                let isOn = selection.contains(reason)
                Button {
                    if isOn { selection.remove(reason) } else { selection.insert(reason) }
                    Haptics.selection()
                } label: {
                    Label(reason.label, systemImage: reason.systemImage)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(isOn ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

/// Short questionnaire shown after a swim is imported automatically.
struct PostSwimCheckInView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let session: SwimSession
    var onDone: () -> Void = {}

    @State private var difficulty: Int
    @State private var reasons: Set<StopReason>
    @State private var notes: String
    @State private var saveError: String?

    init(session: SwimSession, onDone: @escaping () -> Void = {}) {
        self.session = session
        self.onDone = onDone
        _difficulty = State(initialValue: session.difficulty)
        _reasons = State(initialValue: StopReason.parse(session.stopReason))
        _notes = State(initialValue: session.notes)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Date", value: session.date.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Distance", value: "\(Int(session.distance)) yd")
                    LabeledContent("Time", value: "\(Int(session.duration)) min")
                    LabeledContent("Longest continuous", value: "\(Int(session.longestContinuousDistance)) yd")
                } header: {
                    Text("New Swim from Apple Watch")
                }

                Section {
                    Stepper(value: $difficulty, in: 1...10) {
                        LabeledContent("How hard did it feel?", value: "\(difficulty)/10")
                    }
                }

                Section {
                    StopReasonPicker(selection: $reasons)
                } header: {
                    Text("What made you stop or rest?")
                } footer: {
                    Text("Pick any that apply. The coach uses this to adjust your next workouts.")
                }

                Section("Notes") {
                    TextField("Anything else? (optional)", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .navigationTitle("How Did It Go?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") { finish() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled()
    }

    private func save() {
        session.difficulty = difficulty
        session.stopReason = StopReason.encode(reasons)
        session.notes = notes
        do {
            try modelContext.save()
            Haptics.success()
            reviewInBackground()
            finish()
        } catch {
            saveError = error.localizedDescription
        }
    }

    /// With an API key, the coach reviews the swim against the plan; the Coach tab shows it as "Last swim".
    private func reviewInBackground() {
        guard APIKeyStore.hasKey, session.analysis == nil else { return }
        let context = modelContext
        let session = session
        Task { @MainActor in
            let recent = (try? context.fetch(FetchDescriptor<SwimSession>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
            let service = AnthropicService()
            if let analysis = try? await service.analyzeWorkout(session: session, recentSessions: Array(recent.prefix(6)),
                                                                plannedWorkout: Workout.find(idString: session.workoutId, in: context)) {
                session.analysis = analysis
                try? context.save()
            }
        }
    }

    private func finish() {
        onDone()
        dismiss()
    }
}
