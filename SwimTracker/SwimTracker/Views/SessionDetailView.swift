import SwiftUI
import SwiftData

struct SessionDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Bindable var session: SwimSession

    @Query(sort: \SwimSession.date, order: .reverse) private var recentSessions: [SwimSession]

    @State private var isEditing = false
    @State private var showDeleteConfirmation = false
    @State private var linkedWorkout: Workout?
    @State private var showingAnalysis = false
    @State private var isAnalyzing = false
    @State private var service = AnthropicService()
    @State private var showAnalysisError = false
    @State private var analysisErrorText = ""
    @State private var editReasons: Set<StopReason> = []
    @State private var editOpenWater = false
    @State private var editWaterTemp: Int?

    // Edit state
    @State private var editDate: Date = .now
    @State private var editDistance: Double = 0
    @State private var editDuration: Double = 0
    @State private var editDifficulty: Int = 5
    @State private var editNotes: String = ""

    private var pacePerHundred: String {
        guard session.distance > 0 else { return "--" }
        let totalSeconds = (session.duration * 60) / (session.distance / 100)
        let minutes = Int(totalSeconds) / 60
        let seconds = Int(totalSeconds) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    private var shareSummary: String {
        var text = """
        Swim Session — \(session.date.formatted(date: .abbreviated, time: .omitted))
        Distance: \(Int(session.distance))yd
        Duration: \(Int(session.duration)) min
        Pace: \(pacePerHundred) / 100yd
        Difficulty: \(session.difficulty)/10
        """
        if !session.notes.isEmpty {
            text += "\nNotes: \(session.notes)"
        }
        if let workout = linkedWorkout {
            text += "\n\nWorkout: \(workout.title) (\(workout.focus))"
            for set in workout.sets {
                text += "\n  \(set.type): \(set.reps)\u{00D7}\(set.distance)yd (rest: \(set.rest)s)"
            }
        }
        return text
    }

    var body: some View {
        Form {
            if isEditing {
                editContent
            } else {
                readContent
            }

            Section {
                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Label("Delete Session", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle(isEditing ? "Edit Session" : "Session Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isEditing {
                    Button("Save") {
                        saveChanges()
                    }
                } else {
                    Button("Edit") {
                        startEditing()
                    }
                }
            }
            if isEditing {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        isEditing = false
                    }
                }
            }
        }
        .sheet(isPresented: $showingAnalysis) {
            if let analysis = session.analysis {
                WorkoutAnalysisView(analysis: analysis, session: session)
            }
        }
        .alert("Delete Session?", isPresented: $showDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                deleteSession()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This session will be permanently removed.")
        }
        .alert("Analysis Unavailable", isPresented: $showAnalysisError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(analysisErrorText.isEmpty ? "Unable to analyze this workout. Check your API key in Settings and try again." : analysisErrorText)
        }
        .onAppear {
            loadLinkedWorkout()
        }
    }

    // MARK: - Read Mode

    @State private var dataRefresh = 0

    @ViewBuilder
    private var dataQualitySection: some View {
        let _ = dataRefresh
        let suspect = PaceFilter.suspects(Array(recentSessions)).first { $0.key == session.recordKey }
        let excludedLabel = RecordExclusions.excluded()[session.recordKey]
        if let factor = session.poolFixFactor {
            Section {
                Label("Pool length fixed: distances × \(factor == 0.5 ? "½" : String(format: "%g", factor)). Apple Health is unchanged.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.good)
                Button("Undo Pool Length Fix") { session.undoPoolFix(); try? modelContext.save(); dataRefresh += 1 }
            }
        } else if let suspect {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Pool length looks wrong", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(Color.behind)
                    Text("This swim reads \(formatPace(suspect.pace / 60))/100 yd against your usual \(formatPace(suspect.usualPace / 60)) around then: \(suspect.lengthText). It's left out of records and pace charts until you decide.")
                        .font(.subheadline)
                }
                Button {
                    session.applyPoolFix(factor: suspect.factor)
                    try? modelContext.save()
                    Haptics.success()
                    dataRefresh += 1
                } label: {
                    Label("Fix Pool Length (\(Int(session.distance).formatted()) → \(Int((session.distance * suspect.factor).rounded()).formatted()) yd)", systemImage: "wrench.adjustable")
                }
                Button("The Numbers Are Right") {
                    RecordExclusions.markVerified(session.recordKey)
                    dataRefresh += 1
                }
            } footer: {
                Text("Fixing rescales this swim's distances and paces in SwimTracker only, and can be undone.")
            }
        } else if excludedLabel != nil {
            Section {
                Label("Left out of records and pace statistics", systemImage: "hand.thumbsdown")
                Button("Use in Records Again") { RecordExclusions.restore(session.recordKey); dataRefresh += 1 }
            }
        }
    }

    @ViewBuilder
    private var readContent: some View {
        dataQualitySection
        Section("Session Details") {
            LabeledContent("Date") {
                Text(session.date, style: .date)
            }
            LabeledContent("Distance") {
                Text("\(Int(session.distance)) yards")
            }
            LabeledContent("Duration") {
                Text("\(Int(session.duration)) minutes")
            }
            LabeledContent("Pace per 100yd") {
                Text(pacePerHundred)
                    .monospacedDigit()
            }
            LabeledContent("Difficulty") {
                DifficultyIndicator(level: session.difficulty)
            }
            LabeledContent("Where") {
                Label(session.isOpenWaterSwim ? "Open water" : "Pool",
                      systemImage: session.isOpenWaterSwim ? "water.waves" : "figure.pool.swim")
            }
            if session.isTimeTrial == true {
                LabeledContent("Type") { Label("Timed test", systemImage: "stopwatch") }
            }
            if let temp = session.waterTemperatureF {
                LabeledContent("Water temperature", value: "\(Int(temp.rounded()))°F")
            }
            if let reasons = StopReason.describe(session.stopReason) {
                LabeledContent("Stopped because of", value: reasons)
            }
            if session.healthKitId != nil {
                LabeledContent("Source") {
                    HStack(spacing: 4) {
                        Image(systemName: "applewatch")
                        Text("Apple Watch")
                    }
                    .foregroundStyle(.blue)
                    .font(.caption)
                }
            }
        }

        if session.isOpenWaterSwim, let hkId = session.healthKitId {
            Section("Route") {
                SwimRouteMap(healthKitId: hkId)
            }
        }

        // Workout Summary (from HealthKit detailed data)
        if let data = session.detailedData {
            Section("Workout Summary") {
                if let swolf = data.averageSWOLF {
                    LabeledContent("Avg SWOLF") {
                        HStack(spacing: 4) {
                            Text("\(Int(swolf))")
                                .bold()
                            Text("(\(swolfLabel(Int(swolf))))")
                                .font(.caption)
                        }
                        .foregroundStyle(swolfColor(Int(swolf)))
                    }
                } else {
                    LabeledContent("Avg SWOLF") { Text("N/A").foregroundStyle(.secondary) }
                }

                if let pace = data.averagePace {
                    LabeledContent("Avg Pace") {
                        Text("\(formatPace(pace)) /100yd")
                            .monospacedDigit()
                    }
                } else {
                    LabeledContent("Avg Pace") { Text("N/A").foregroundStyle(.secondary) }
                }
            }

            if let hr = HeartRateSummary.from(data) {
                HeartRateSection(summary: hr)
            }

            // AI Analysis button
            if session.analysis != nil {
                Section {
                    Button {
                        showingAnalysis = true
                    } label: {
                        HStack {
                            Image(systemName: "chart.bar.doc.horizontal.fill")
                                .font(.title3)
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Coach Analysis")
                                    .font(.subheadline.bold())
                                Text("View AI insights for this workout")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } else if session.detailedData != nil {
                Section {
                    Button {
                        requestAnalysis()
                    } label: {
                        HStack {
                            if isAnalyzing {
                                ProgressView()
                                    .frame(width: 24, height: 24)
                            } else {
                                Image(systemName: "wand.and.stars")
                                    .font(.title3)
                                    .foregroundStyle(.purple)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isAnalyzing ? "Analyzing..." : "Get AI Analysis")
                                    .font(.subheadline.bold())
                                Text("AI-powered insights for this workout")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !isAnalyzing {
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isAnalyzing)
                }
            }

            // Sets breakdown
            Section("Sets") {
                ForEach(Array(data.sets.enumerated()), id: \.offset) { index, set in
                    DisclosureGroup {
                        // Lap-by-lap breakdown
                        ForEach(Array(set.laps.enumerated()), id: \.offset) { lapIndex, lap in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text("Lap \(lapIndex + 1)")
                                        .font(.caption.bold())
                                        .frame(width: 48, alignment: .leading)
                                    Text("\(Int(lap.distance))yd")
                                        .font(.caption)
                                    Text(formatLapDuration(lap.duration))
                                        .font(.caption.monospacedDigit())

                                    if let swolf = lap.swolf {
                                        Text("SWOLF \(swolf)")
                                            .font(.caption2)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(swolfColor(swolf).opacity(0.2), in: Capsule())
                                            .foregroundStyle(swolfColor(swolf))
                                    }

                                    Spacer()

                                    if let hr = lap.heartRate {
                                        HStack(spacing: 2) {
                                            Circle()
                                                .fill(hrZoneColor(hr))
                                                .frame(width: 6, height: 6)
                                            Text("\(hr)")
                                                .font(.caption2)
                                        }
                                    }
                                }

                                HStack(spacing: 8) {
                                    if let pace = lap.pace {
                                        Text("\(formatPace(pace))/100yd")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let stroke = lap.strokeType {
                                        Text(stroke)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let count = lap.strokeCount {
                                        Text("\(count) strokes")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Set \(index + 1): \(Int(set.totalDistance))yd")
                                    .font(.subheadline.bold())
                                Text("· \(set.laps.count) laps")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if set.restAfter > 0 {
                                    Text("· rest \(Int(set.restAfter))s")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            HStack(spacing: 12) {
                                Text(set.strokeType)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.blue.opacity(0.1), in: Capsule())
                                if let swolf = set.averageSWOLF {
                                    Text("SWOLF \(Int(swolf))")
                                        .font(.caption2)
                                        .foregroundStyle(swolfColor(Int(swolf)))
                                }
                                if let pace = set.averagePace {
                                    Text("\(formatPace(pace))/100yd")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if let hr = set.averageHeartRate {
                                    HStack(spacing: 2) {
                                        Circle()
                                            .fill(hrZoneColor(hr))
                                            .frame(width: 6, height: 6)
                                        Text("\(hr) bpm")
                                            .font(.caption2)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        Section {
            NavigationLink {
                SwimComparisonView(session: session)
            } label: {
                Label("Compare with a Similar Swim", systemImage: "arrow.left.arrow.right")
            }
        }

        if !session.notes.isEmpty {
            Section("Notes") {
                Text(session.notes)
            }
        }

        if let workout = linkedWorkout {
            Section("Workout: \(workout.title)") {
                LabeledContent("Focus") {
                    Text(workout.focus)
                }
                LabeledContent("Effort") {
                    Text(workout.effortLevel)
                }
                ForEach(workout.sets) { set in
                    SetRow(set: set)
                }
            }
        }

        Section {
            ShareLink(item: shareSummary) {
                Label("Share Swim Summary", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Edit Mode

    @ViewBuilder
    private var editContent: some View {
        Section("Session Details") {
            DatePicker("Date", selection: $editDate, displayedComponents: .date)

            NumberRow(title: "Distance", value: Binding(get: { Int(editDistance) }, set: { editDistance = Double($0) }),
                      unit: "yd", step: 25, range: 25...20_000)
            NumberRow(title: "Time", value: Binding(get: { Int(editDuration) }, set: { editDuration = Double($0) }),
                      unit: "min", step: 5, range: 1...600)
        }

        Section {
            Toggle("Open water", isOn: $editOpenWater.animation())
            if editOpenWater {
                OptionalNumberRow(title: "Water temperature", value: $editWaterTemp, unit: "°F", placeholder: "Optional")
            }
        }

        Section {
            Stepper(value: $editDifficulty, in: 1...10) {
                LabeledContent("How hard did it feel?", value: "\(editDifficulty)/10")
            }
        }

        Section("What made you stop or rest?") {
            StopReasonPicker(selection: $editReasons)
        }

        Section("Notes") {
            TextField("How did the swim feel?", text: $editNotes, axis: .vertical)
                .lineLimit(3...6)
        }
    }

    // MARK: - Helpers

    private func formatLapDuration(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }

    // MARK: - Actions

    private func startEditing() {
        editDate = session.date
        editDistance = session.distance
        editDuration = session.duration
        editDifficulty = session.difficulty
        editNotes = session.notes
        editReasons = StopReason.parse(session.stopReason)
        editOpenWater = session.isOpenWaterSwim
        editWaterTemp = session.waterTemperatureF.map { Int($0) }
        isEditing = true
    }

    private func saveChanges() {
        session.date = editDate
        session.distance = editDistance
        session.duration = editDuration
        session.difficulty = editDifficulty
        session.notes = editNotes
        session.stopReason = StopReason.encode(editReasons)
        session.isOpenWater = editOpenWater
        session.waterTemperatureF = editOpenWater ? editWaterTemp.map(Double.init) : nil
        do {
            try modelContext.save()
            Haptics.success()
        } catch {
            analysisErrorText = "Couldn't save changes: \(error.localizedDescription)"
            showAnalysisError = true
        }
        isEditing = false
    }

    private func deleteSession() {
        if let id = session.healthKitId { DismissedImports.add(id) }
        AutoImportService.passLink(from: session, to: recentSessions)
        modelContext.delete(session)
        dismiss()
    }

    private func requestAnalysis() {
        isAnalyzing = true
        Task {
            do {
                let analysis = try await service.analyzeWorkout(session: session, recentSessions: recentSessions, plannedWorkout: linkedWorkout)
                isAnalyzing = false
                if let analysis {
                    session.analysis = analysis
                    showingAnalysis = true
                } else {
                    analysisErrorText = ""
                    showAnalysisError = true
                }
            } catch {
                isAnalyzing = false
                analysisErrorText = error.localizedDescription
                showAnalysisError = true
            }
        }
    }

    private func loadLinkedWorkout() {
        guard let workoutIdString = session.workoutId,
              let uuid = UUID(uuidString: workoutIdString) else { return }
        let predicate = #Predicate<Workout> { $0.id == uuid }
        let descriptor = FetchDescriptor<Workout>(predicate: predicate)
        linkedWorkout = try? modelContext.fetch(descriptor).first
    }
}

// MARK: - Difficulty Indicator

struct DifficultyIndicator: View {
    let level: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...10, id: \.self) { i in
                Circle()
                    .fill(i <= level ? colorForLevel(i) : Color(.systemGray4))
                    .frame(width: 10, height: 10)
            }
        }
    }

    private func colorForLevel(_ i: Int) -> Color {
        switch i {
        case 1...3: return .green
        case 4...6: return .yellow
        case 7...8: return .orange
        default: return .red
        }
    }
}

#Preview {
    NavigationStack {
        SessionDetailView(session: SwimSession(
            date: .now,
            distance: 1200,
            duration: 45,
            notes: "Felt great today!",
            difficulty: 7
        ))
    }
    .modelContainer(for: [SwimSession.self, Workout.self], inMemory: true)
}
