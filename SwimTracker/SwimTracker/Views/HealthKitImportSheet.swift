import SwiftUI
import SwiftData
import HealthKit

// MARK: - Import Date Range

enum ImportDateRange: String, CaseIterable {
    case last7 = "Last 7 Days"
    case last30 = "Last 30 Days"
    case sinceSeasonStart = "Since Season Start"
    case last12Months = "Last 12 Months"
    case allTime = "All Time"

    var startDate: Date {
        switch self {
        case .last7: return Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .now
        case .last30: return Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .now
        case .sinceSeasonStart: return ProfileStore.shared.profile.seasonStart
        case .last12Months: return Calendar.current.date(byAdding: .month, value: -12, to: .now) ?? .now
        case .allTime: return Calendar.current.date(from: DateComponents(year: 2015, month: 1, day: 1)) ?? .now
        }
    }
}

// MARK: - HKWorkoutProxy


struct HKWorkoutProxy: Identifiable {
    let id: String
    let workout: HKWorkout
    let distance: Double
    let duration: Double
    let date: Date
    let effortScore: Int?
}

// MARK: - HealthKit Import Sheet

struct HealthKitImportSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    var healthKitManager: HealthKitManager

    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]
    @Query(sort: \Workout.scheduledDate) private var upcomingWorkouts: [Workout]

    @State private var dateRange: ImportDateRange = .last12Months
    @State private var selectedWorkout: HKWorkoutProxy?
    @State private var importDifficulty: Int = 5
    @State private var importNotes: String = ""
    @State private var importReasons: Set<StopReason> = []
    @State private var linkedWorkoutId: String?
    @State private var detailedData: WorkoutDetailedData?
    @State private var isLoadingDetails = false
    @State private var showImportSuccess = false

    // Bulk import state
    @State private var showBulkConfirm = false
    @State private var isBulkImporting = false
    @State private var bulkImportProgress = 0
    @State private var bulkImportTotal = 0
    @State private var bulkImportDone = false
    @State private var bulkImportedCount = 0

    // Analysis state
    @State private var service = AnthropicService()
    @State private var showingAnalysis = false
    @State private var currentAnalysis: WorkoutAnalysis?
    @State private var analyzedSession: SwimSession?

    private var importedIds: Set<String> {
        Set(sessions.compactMap(\.healthKitId))
    }

    /// Workouts eligible for linking: not completed, scheduled within last 7 days
    private var linkableWorkouts: [Workout] {
        let sevenDaysAgo = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .now
        let filtered = upcomingWorkouts.filter { !$0.isCompleted && $0.scheduledDate >= sevenDaysAgo }
            .sorted { $0.scheduledDate < $1.scheduledDate }
        return filtered
    }

    private var unimportedWorkouts: [HKWorkoutProxy] {
        healthKitManager.recentSwimWorkouts.compactMap { workout in
            let id = workout.uuid.uuidString
            guard !importedIds.contains(id) else { return nil }
            let data = healthKitManager.extractWorkoutData(workout: workout)
            return HKWorkoutProxy(id: id, workout: workout, distance: data.distance, duration: data.duration, date: data.date, effortScore: nil)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let selected = selectedWorkout {
                    importForm(for: selected)
                } else {
                    workoutListView
                }
            }
            .navigationTitle(selectedWorkout == nil ? "Import Workouts" : "Import Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(selectedWorkout == nil ? "Done" : "Back") {
                        if selectedWorkout != nil {
                            resetSingleImportState()
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(isBulkImporting)
                }
            }
            .alert("Workout Imported!", isPresented: $showImportSuccess) {
                Button("OK") {
                    resetSingleImportState()
                }
            }
            .alert("Import \(unimportedWorkouts.count) workouts?", isPresented: $showBulkConfirm) {
                Button("Import All", role: .none) {
                    startBulkImport()
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("This will import \(unimportedWorkouts.count) swim workouts from Apple Health with detailed lap data. This may take a moment.")
            }
            .sheet(isPresented: $showingAnalysis) {
                if let analysis = currentAnalysis, let session = analyzedSession {
                    WorkoutAnalysisView(analysis: analysis, session: session)
                }
            }
            .overlay {
                if service.isAnalyzing {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Analyzing workout...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(24)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .alert("Import Complete", isPresented: $bulkImportDone) {
                Button("OK") {
                    if unimportedWorkouts.isEmpty {
                        dismiss()
                    }
                }
            } message: {
                Text("Successfully imported \(bulkImportedCount) workout\(bulkImportedCount == 1 ? "" : "s").")
            }
        }
        .presentationDetents([.large])
        .onChange(of: dateRange) { _, newRange in
            Task {
                await healthKitManager.fetchSwimWorkouts(from: newRange.startDate, to: .now)
            }
        }
    }

    // MARK: - Workout List View

    private var workoutListView: some View {
        List {
            // Date range picker
            Section {
                Picker("Show workouts from:", selection: $dateRange) {
                    ForEach(ImportDateRange.allCases, id: \.self) { range in
                        Text(range.rawValue).tag(range)
                    }
                }
            }

            if healthKitManager.isLoading {
                Section {
                    HStack {
                        ProgressView()
                        Text("Loading workouts...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if isBulkImporting {
                Section {
                    VStack(spacing: 12) {
                        ProgressView(value: Double(bulkImportProgress), total: Double(bulkImportTotal)) {
                            Text("Importing workouts...")
                                .font(.subheadline.bold())
                        } currentValueLabel: {
                            Text("\(bulkImportProgress) of \(bulkImportTotal)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 8)
                }
            } else if unimportedWorkouts.isEmpty {
                Section {
                    HStack {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title)
                                .foregroundStyle(.green)
                            Text("All workouts imported!")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 16)
                }
            } else {
                // Bulk import button
                Section {
                    Button {
                        showBulkConfirm = true
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.down.on.square.fill")
                            Text("Import All (\(unimportedWorkouts.count))")
                                .font(.subheadline.bold())
                            Spacer()
                            if unimportedWorkouts.count > 50 {
                                Text("First 50")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                // Individual workouts
                Section("\(unimportedWorkouts.count) Unimported Workouts") {
                    ForEach(unimportedWorkouts) { proxy in
                        Button {
                            selectedWorkout = proxy
                            loadDetails(for: proxy)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(proxy.date, style: .date)
                                        .font(.subheadline.bold())
                                    Text("\(Int(proxy.distance))yd · \(Int(proxy.duration)) min")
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
                }
            }
        }
    }

    // MARK: - Import Form (single workout)

    private func importForm(for proxy: HKWorkoutProxy) -> some View {
        Form {
            Section("Workout Info") {
                LabeledContent("Date") {
                    Text(proxy.date, style: .date)
                }
                LabeledContent("Distance") {
                    Text("\(Int(proxy.distance)) yards")
                }
                LabeledContent("Duration") {
                    Text("\(Int(proxy.duration)) minutes")
                }
            }

            Section("Detailed Data") {
                if isLoadingDetails {
                    HStack {
                        ProgressView()
                        Text("Loading workout details...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let data = detailedData {
                    LabeledContent("Sets Detected") {
                        Text("\(data.sets.count)")
                    }
                    if let swolf = data.averageSWOLF {
                        LabeledContent("Avg SWOLF") {
                            Text("\(Int(swolf))")
                                .foregroundStyle(swolfColor(Int(swolf)))
                        }
                    }
                    if let pace = data.averagePace {
                        LabeledContent("Avg Pace") {
                            Text("\(formatPace(pace)) /100yd")
                                .monospacedDigit()
                        }
                    }
                    if let hr = data.averageHeartRate {
                        LabeledContent("Avg HR") {
                            Text("\(hr) bpm")
                                .foregroundStyle(hrZoneColor(hr))
                        }
                    }
                    if let maxHR = data.maxHeartRate {
                        LabeledContent("Max HR") {
                            Text("\(maxHR) bpm")
                                .foregroundStyle(hrZoneColor(maxHR))
                        }
                    }

                    // Set summary
                    ForEach(Array(data.sets.enumerated()), id: \.offset) { index, set in
                        Text("Set \(index + 1): \(Int(set.totalDistance))yd (\(set.laps.count) laps)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("No detailed data available")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Stepper(value: $importDifficulty, in: 1...10) {
                    LabeledContent("How hard did it feel?", value: "\(importDifficulty)/10")
                }
            }

            Section("What made you stop or rest?") {
                StopReasonPicker(selection: $importReasons)
            }

            Section("Notes") {
                TextField("How did the swim feel?", text: $importNotes, axis: .vertical)
                    .lineLimit(3...6)
            }

            if !linkableWorkouts.isEmpty {
                Section("Link to Workout") {
                    Picker("Workout", selection: $linkedWorkoutId) {
                        Text("None").tag(String?.none)
                        ForEach(linkableWorkouts) { workout in
                            Text("\(workout.title) — \(workout.scheduledDate.formatted(date: .abbreviated, time: .omitted))")
                                .tag(Optional(workout.id.uuidString))
                        }
                    }
                }
            }

            Section {
                Button {
                    importSingleWorkout(proxy: proxy)
                } label: {
                    Label("Import Workout", systemImage: "square.and.arrow.down.fill")
                        .frame(maxWidth: .infinity)
                        .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
    }

    // MARK: - Actions

    private func resetSingleImportState() {
        selectedWorkout = nil
        detailedData = nil
        importDifficulty = 5
        importNotes = ""
        importReasons = []
        linkedWorkoutId = nil
    }

    private func loadDetails(for proxy: HKWorkoutProxy) {
        isLoadingDetails = true
        Task {
            async let details = healthKitManager.fetchWorkoutDetails(for: proxy.workout)
            async let effort = healthKitManager.fetchEffortScore(for: proxy.workout)
            detailedData = await details
            if let effortScore = await effort {
                importDifficulty = effortScore
            } else {
                importDifficulty = 5
            }
            isLoadingDetails = false
        }
    }

    private func importSingleWorkout(proxy: HKWorkoutProxy) {
        DismissedImports.remove(proxy.id)
        guard !AutoImportService.isAlreadyImported(proxy.id, in: modelContext) else {
            showImportSuccess = true
            return
        }
        // Already logged by hand? Attach the watch data to that session instead of adding a second one.
        let manual = AutoImportService.manualSessions(in: modelContext)
        if let index = AutoImportService.matchingManualSession(date: proxy.date, distance: proxy.distance, in: manual) {
            let existing = manual[index]
            AutoImportService.merge(watch: proxy.workout, basics: (proxy.distance, proxy.duration, proxy.date), details: detailedData, into: existing)
            existing.difficulty = importDifficulty
            if !importNotes.isEmpty { existing.notes = importNotes }
            if let reasons = StopReason.encode(importReasons) { existing.stopReason = reasons }
            AutoImportService.link(existing, toWorkoutId: linkedWorkoutId, in: modelContext)
            try? modelContext.save()
            showImportSuccess = true
            return
        }
        let session = SwimSession(
            date: proxy.date,
            distance: proxy.distance,
            duration: proxy.duration,
            notes: importNotes,
            difficulty: importDifficulty,
            workoutId: linkedWorkoutId,
            healthKitId: proxy.id,
            detailedData: detailedData
        )
        session.stopReason = StopReason.encode(importReasons)
        session.applyHealthKitMetadata(from: proxy.workout)
        modelContext.insert(session)

        // Mark linked workout as completed (Bug 2)
        if let workoutIdString = linkedWorkoutId,
           let uuid = UUID(uuidString: workoutIdString) {
            let predicate = #Predicate<Workout> { $0.id == uuid }
            let descriptor = FetchDescriptor<Workout>(predicate: predicate)
            if let workout = try? modelContext.fetch(descriptor).first {
                workout.isCompleted = true
                workout.completedDate = Date()
            } else {
            }
        }

        // Trigger AI analysis if session has detailed data and API key is configured
        let hasApiKey = APIKeyStore.hasKey
        if session.detailedData != nil && hasApiKey {
            Task {
                do {
                    let recentSessions = sessions
                    let analysis = try await service.analyzeWorkout(
                        session: session,
                        recentSessions: recentSessions,
                        plannedWorkout: Workout.find(idString: session.workoutId, in: modelContext)
                    )
                    if let analysis {
                        session.analysis = analysis
                        analyzedSession = session
                        currentAnalysis = analysis
                        showImportSuccess = false
                        showingAnalysis = true
                    } else {
                        showImportSuccess = true
                    }
                } catch {
                    showImportSuccess = true
                }
            }
        } else {
            showImportSuccess = true
        }
    }

    private func startBulkImport() {
        // Limit to 200 at a time
        let workoutsToImport = Array(unimportedWorkouts.prefix(200))
        guard !workoutsToImport.isEmpty else { return }

        isBulkImporting = true
        bulkImportProgress = 0
        bulkImportTotal = workoutsToImport.count
        bulkImportedCount = 0

        Task {
            for proxy in workoutsToImport {
                // Fresh check: auto import may have added it meanwhile
                guard !AutoImportService.isAlreadyImported(proxy.id, in: modelContext) else {
                    bulkImportProgress += 1
                    continue
                }

                // Fetch detailed data and effort score for this workout
                async let details = healthKitManager.fetchWorkoutDetails(for: proxy.workout)
                async let effort = healthKitManager.fetchEffortScore(for: proxy.workout)
                let detailsResult = await details
                let effortResult = await effort
                let difficulty = effortResult ?? 5

                let manual = AutoImportService.manualSessions(in: modelContext)
                if let index = AutoImportService.matchingManualSession(date: proxy.date, distance: proxy.distance, in: manual) {
                    AutoImportService.merge(watch: proxy.workout, basics: (proxy.distance, proxy.duration, proxy.date), details: detailsResult, into: manual[index])
                    bulkImportedCount += 1
                    bulkImportProgress += 1
                    continue
                }

                let session = SwimSession(
                    date: proxy.date,
                    distance: proxy.distance,
                    duration: proxy.duration,
                    notes: "",
                    difficulty: difficulty,
                    healthKitId: proxy.id,
                    detailedData: detailsResult
                )
                session.applyHealthKitMetadata(from: proxy.workout)
                modelContext.insert(session)
                bulkImportedCount += 1
                bulkImportProgress += 1
            }

            isBulkImporting = false
            bulkImportDone = true
        }
    }
}
