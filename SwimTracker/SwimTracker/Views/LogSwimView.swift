import SwiftUI
import SwiftData

struct LogSwimView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    /// When logging a planned workout: prefilled and linked.
    var plannedWorkout: Workout? = nil

    @State private var date = Date.now
    @State private var distance: Int = 500
    @State private var duration: Int = 30
    @State private var longestContinuous: Int?
    @State private var notes = ""
    @State private var difficulty = 5
    @State private var reasons: Set<StopReason> = []
    @State private var isOpenWater = false
    @State private var waterTemp: Int?
    @State private var isTimeTrial = false
    @State private var saveError: String?
    @State private var loggedCount = 0

    var body: some View {
        NavigationStack {
            Form {
                Section("Swim") {
                    DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: [.date, .hourAndMinute])
                    NumberRow(title: "Distance", value: $distance, unit: "yd", step: 25, range: 25...20_000)
                    NumberRow(title: "Time", value: $duration, unit: "min", step: 5, range: 1...600)
                    OptionalNumberRow(title: "Longest without stopping", value: $longestContinuous, unit: "yd", placeholder: "Optional")
                }

                Section {
                    Toggle("Timed test swim", isOn: $isTimeTrial)
                } footer: {
                    Text("Swim a set distance (for example 1,000 yd) as steadily as you can, without stopping. Repeat every 6–8 weeks to see real progress; it also sharpens the mile-time projection.")
                }

                Section {
                    Toggle("Open water", isOn: $isOpenWater.animation())
                    if isOpenWater {
                        OptionalNumberRow(title: "Water temperature", value: $waterTemp, unit: "°F", placeholder: "Optional")
                    }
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
                }

                Section("Notes") {
                    TextField("How did the swim feel?", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                }

                if plannedWorkout == nil {
                    Section {
                        Button {
                            saveSession(another: true)
                        } label: {
                            Label("Save and Log Another", systemImage: "plus.circle")
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .disabled(distance <= 0 || duration <= 0)
                    } footer: {
                        if loggedCount > 0 {
                            Text("\(loggedCount) swim\(loggedCount == 1 ? "" : "s") saved. Change the date and details for the next one.")
                        }
                    }
                }
            }
            .onAppear {
                if let w = plannedWorkout, distance == 500 {
                    distance = w.actualTotalDistance
                    duration = WorkoutPurpose.estimatedMinutes(w)
                    if w.title.hasPrefix(WeekPlanner.testPrefix + "timed") {
                        isTimeTrial = true
                        distance = w.sets.first { $0.type == "Main" }?.distance ?? distance
                        // Time for the test piece only; edit to your actual time.
                        duration = max(Int((Double(distance) / 100 * 2.2).rounded()), 1)
                    }
                }
            }
            .navigationTitle(plannedWorkout?.title ?? "Log Swim")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveSession() }
                        .disabled(distance <= 0 || duration <= 0)
                }
            }
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private func saveSession(another: Bool = false) {
        var detail: WorkoutDetailedData?
        if let longest = longestContinuous, longest > 0 {
            // Keep the longest continuous swim the swimmer entered; no lap data for manual logs.
            detail = WorkoutDetailedData(sets: [], totalDistance: Double(distance), totalDuration: Double(duration) * 60,
                                         longestContinuousDistance: Double(min(longest, distance)))
        }
        let session = SwimSession(
            date: date,
            distance: Double(distance),
            duration: Double(duration),
            notes: notes,
            difficulty: difficulty,
            workoutId: (plannedWorkout ?? AutoImportService.matchPlannedWorkout(for: date, yards: Double(distance),
                                                                                    longest: detail?.longestContinuousDistance, openWater: isOpenWater, in: modelContext))?.id.uuidString,
            detailedData: detail
        )
        session.stopReason = StopReason.encode(reasons)
        session.isOpenWater = isOpenWater
        session.isTimeTrial = isTimeTrial ? true : nil
        if isTimeTrial, detail == nil {
            // A test is one continuous swim.
            session.detailedData = WorkoutDetailedData(sets: [], totalDistance: Double(distance), totalDuration: Double(duration) * 60,
                                                       longestContinuousDistance: Double(distance))
        }
        session.waterTemperatureF = isOpenWater ? waterTemp.map(Double.init) : nil
        modelContext.insert(session)
        if let planned = Workout.find(idString: session.workoutId, in: modelContext) {
            planned.isCompleted = true
            planned.completedDate = date
        }
        do {
            try modelContext.save()
            Haptics.success()
            if another {
                // Keep the form open for the next swim: clear the per-swim fields, step the date back a day.
                loggedCount += 1
                notes = ""
                reasons = []
                longestContinuous = nil
                isTimeTrial = false
                date = Calendar.current.date(byAdding: .day, value: -1, to: date) ?? date
            } else {
                dismiss()
            }
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// A labelled number field with − / + buttons, for whole numbers.
struct NumberRow: View {
    let title: String
    @Binding var value: Int
    let unit: String
    var step: Int = 1
    var range: ClosedRange<Int> = 0...Int.max

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: $value, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 60, maxWidth: 100)
                .monospacedDigit()
            Text(unit)
                .foregroundStyle(.secondary)
            Stepper(title, value: $value, in: range, step: step)
                .labelsHidden()
        }
        .accessibilityElement(children: .contain)
    }
}

/// Like NumberRow but the value may be empty.
struct OptionalNumberRow: View {
    let title: String
    @Binding var value: Int?
    let unit: String
    var placeholder: String = ""

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField(placeholder, value: $value, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 60, maxWidth: 110)
                .monospacedDigit()
            Text(unit)
                .foregroundStyle(.secondary)
        }
    }
}

#Preview {
    LogSwimView()
        .modelContainer(for: [SwimSession.self, Workout.self], inMemory: true)
}
