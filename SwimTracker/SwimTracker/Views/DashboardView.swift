import SwiftUI
import SwiftData

// MARK: - Helper Functions

func hrZoneColor(_ bpm: Int) -> Color {
    switch bpm {
    case ..<120: return .blue
    case 120..<150: return .green
    case 150..<170: return .orange
    default: return .red
    }
}

func hrZoneLabel(_ bpm: Int) -> String {
    switch bpm {
    case ..<120: return "Recovery"
    case 120..<150: return "Aerobic"
    case 150..<170: return "Threshold"
    default: return "Max Effort"
    }
}

func swolfColor(_ swolf: Int) -> Color {
    switch swolf {
    case ..<35: return .blue
    case 35...45: return .green
    default: return .orange
    }
}

func swolfLabel(_ swolf: Int) -> String {
    switch swolf {
    case ..<35: return "Excellent"
    case 35...45: return "Good"
    default: return "Needs Work"
    }
}

func formatPace(_ minutesPer100m: Double) -> String {
    let totalSeconds = Int(minutesPer100m * 60)
    let minutes = totalSeconds / 60
    let seconds = totalSeconds % 60
    return String(format: "%d:%02d", minutes, seconds)
}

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

// MARK: - DashboardView

struct DashboardView: View {
    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]
    @Query(sort: \EnduranceTarget.weekNumber) private var enduranceTargets: [EnduranceTarget]
    @Query(sort: \Workout.scheduledDate) private var allWorkouts: [Workout]
    @Query(sort: \SeasonPhase.order) private var phases: [SeasonPhase]
    @Environment(\.modelContext) private var modelContext
    @State private var showingLogSwim = false
    @State private var showingSettings = false
    @State private var healthKitManager = HealthKitManager()
    @State private var showingHealthKitImport = false
    @State private var selectedSession: SwimSession?
    @AppStorage("healthKitEnabled") private var healthKitEnabled = false

    private var weeklyDistance: Double {
        let calendar = Calendar.current
        let startOfWeek = calendar.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now
        return sessions.filter { $0.date >= startOfWeek }.reduce(0) { $0 + $1.distance }
    }

    private var monthlyDistance: Double {
        let calendar = Calendar.current
        let startOfMonth = calendar.dateInterval(of: .month, for: .now)?.start ?? .now
        return sessions.filter { $0.date >= startOfMonth }.reduce(0) { $0 + $1.distance }
    }

    private var importedIds: Set<String> {
        Set(sessions.compactMap(\.healthKitId))
    }

    private var unimportedCount: Int {
        let dismissed = DismissedImports.ids
        return healthKitManager.recentSwimWorkouts.filter { !importedIds.contains($0.uuid.uuidString) && !dismissed.contains($0.uuid.uuidString) }.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    let profile = ProfileStore.shared.profile
                    let phaseSpecs = phases.map(\.snapshot)
                    let snapshot = ProgressSnapshot.make(sessions: sessions.map(SessionPoint.init), workouts: allWorkouts.map(WorkoutPoint.init),
                                                         profile: profile, phases: phaseSpecs)
                    let today = Calendar.current.startOfDay(for: .now)
                    let nextSwim = allWorkouts.first { !$0.isCompleted && $0.scheduledDate >= today }
                    let weekStart = SeasonCalendar.weekStart(for: .now)
                    let weekEnd = Calendar.current.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart

                    // 1. What do I do next?
                    NextSwimCard(workout: nextSwim) {
                        try? PlanActions.generateWeek(in: modelContext, sessions: Array(sessions), workouts: allWorkouts, phases: phases)
                    }

                    // 2. This week: days, kept week, streak
                    ConsistencyCard(
                        metrics: snapshot.metrics,
                        profile: profile,
                        phaseName: SeasonPlanner.currentPhase(in: phaseSpecs).map { "\($0.name) phase" },
                        weekWorkouts: allWorkouts.filter { $0.scheduledDate >= weekStart && $0.scheduledDate < weekEnd },
                        weekSessions: sessions.filter { $0.date >= weekStart && $0.date < weekEnd },
                        onAskCoach: { prompt in
                            AppRouter.shared.pendingCoachPrompt = prompt
                            AppRouter.shared.selectedTab = .coach
                        }
                    )

                    // 3. Am I improving?
                    OnTrackCard(projection: snapshot.projection, profile: profile,
                                bestEver: sessions.filter { $0.date >= profile.seasonStart }.map(\.longestContinuousDistance).max())
                        .onTapGesture { AppRouter.shared.selectedTab = .statistics }

                    trendTiles

                    if let last = sessions.first {
                        let records = personalRecords(metrics: snapshot.metrics)
                        LastSwimCard(last: last, previous: sessions.dropFirst().first, records: records)
                        if !records.isEmpty {
                            RecordsCard(records: records)
                        }
                        BadgesCard(badges: Badges.compute(swims: sessions.map(MilestoneSwim.init), weeks: snapshot.metrics.seasonWeeks,
                                                          raceYards: profile.eventDistanceYards))
                    }

                    // HealthKit import banner
                    if healthKitEnabled && unimportedCount > 0 {
                        Button {
                            showingHealthKitImport = true
                        } label: {
                            HStack {
                                Image(systemName: "heart.fill")
                                    .foregroundStyle(.red)
                                Text("Found \(unimportedCount) swim workout\(unimportedCount == 1 ? "" : "s") — Tap to import")
                                    .font(.subheadline.bold())
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding()
                            .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }

                    // Recent swims
                    if !sessions.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Recent Sessions")
                                .font(.headline)

                            ForEach(sessions.prefix(3)) { session in
                                NavigationLink(value: session) {
                                    HStack {
                                        VStack(alignment: .leading) {
                                            HStack(spacing: 4) {
                                                Text(session.date, style: .date)
                                                    .font(.subheadline.bold())
                                                if session.isOpenWaterSwim {
                                                    Image(systemName: "water.waves")
                                                        .font(.caption2)
                                                        .foregroundStyle(.teal)
                                                        .accessibilityLabel("Open water")
                                                }
                                                if session.healthKitId != nil {
                                                    Image(systemName: "applewatch")
                                                        .font(.caption2)
                                                        .foregroundStyle(.blue)
                                                }
                                            }
                                            Text("\(Int(session.distance))yd  ·  \(Int(session.duration)) min")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(session.difficulty)/10")
                                            .font(.caption.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(.blue.opacity(0.15), in: Capsule())
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 4)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else {
                        ContentUnavailableView(
                            "No Swims Yet",
                            systemImage: "drop.triangle",
                            description: Text("Log your first swim to start tracking progress.")
                        )
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationDestination(for: SwimSession.self) { session in
                SessionDetailView(session: session)
            }
            .navigationTitle("Dashboard")

            .refreshable {
                await AutoImportService.shared.run(modelContext: modelContext, force: true)
                if healthKitEnabled {
                    await healthKitManager.fetchSwimWorkouts(from: ImportDateRange.last12Months.startDate, to: .now)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingLogSwim = true
                    } label: {
                        Label("Log Swim", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showingLogSwim) {
                LogSwimView()
            }
            .sheet(isPresented: $showingHealthKitImport) {
                HealthKitImportSheet(healthKitManager: healthKitManager)
            }
            .sheet(item: $selectedSession) { session in
                NavigationStack {
                    SessionDetailView(session: session)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { selectedSession = nil }
                            }
                        }
                }
            }
            .task {
                if healthKitEnabled {
                    await healthKitManager.requestAuthorization()
                    await healthKitManager.fetchSwimWorkouts(from: ImportDateRange.last12Months.startDate, to: .now)
                }
            }
        }
    }

    // MARK: - Trends

    @ViewBuilder
    private var trendTiles: some View {
        let series = WeeklySeries.make(sessions: Array(sessions))
        if series.swims.compactMap({ $0 }).count < 2 {
            Label("Trends appear after two weeks with swims. Week one is about turning up.", systemImage: "chart.line.uptrend.xyaxis")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            trendGrid(series)
        }
    }

    private func trendGrid(_ series: WeeklySeries) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Trends")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                TrendTileView(title: "Longest continuous", tile: .make(weekly: series.longest), format: { "\(Int($0).formatted()) yd" })
                TrendTileView(title: "Easy pace /100 yd", tile: .make(weekly: series.easyPace), format: { formatPace($0) }, lowerIsBetter: true, tint: .teal)
                TrendTileView(title: "Weekly yards", tile: .make(weekly: series.yards), format: { "\(Int($0).formatted())" }, tint: .indigo)
                TrendTileView(title: "Swims per week", tile: .make(weekly: series.swims), format: { "\(Int($0))" }, tint: .green)
                TrendTileView(title: "Projected mile", tile: .make(weekly: series.mile), format: { formatMinutes($0) }, lowerIsBetter: true, tint: .orange)
            }
            Text("Tap a card above for the full charts in Statistics. Changes compare with the average of the previous 4 weeks.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { AppRouter.shared.selectedTab = .statistics }
    }

    private func personalRecords(metrics: TrainingMetrics) -> [PersonalRecord] {
        let swims = sessions.map { s in
            PersonalRecords.Swim(date: s.date, distance: s.distance, minutes: s.duration, longest: s.longestContinuousDistance,
                                 setPaces: (s.detailedData?.sets ?? []).map { (distance: $0.totalDistance, seconds: $0.totalDuration) })
        }
        return PersonalRecords.compute(swims: swims, weeks: metrics.seasonWeeks)
    }

    // MARK: - Goal Progress

    private var goalProgressSection: some View {
        let profile = ProfileStore.shared.profile
        let goalDistance = profile.goalDistance
        let seasonSessions = sessions.filter { $0.date >= profile.seasonStart }
        let bestSession = seasonSessions.max { $0.longestContinuousDistance < $1.longestContinuousDistance }
        let longestContinuousSwim = bestSession?.longestContinuousDistance ?? profile.currentLongestOverride ?? 0
        let progress = goalDistance > 0 ? min(longestContinuousSwim / goalDistance, 1.0) : 0

        // Best longestContinuousDistance per calendar week (last 5 weeks)
        let calendar = Calendar.current
        let weeklyBests: [Double] = {
            var result: [Double] = []
            for weeksAgo in stride(from: 4, through: 0, by: -1) {
                let weekStart = calendar.date(byAdding: .day, value: -7 * (weeksAgo + 1), to: .now)!
                let weekEnd = calendar.date(byAdding: .day, value: -7 * weeksAgo, to: .now)!
                let weekSessions = sessions.filter { $0.date > weekStart && $0.date <= weekEnd }
                if let best = weekSessions.map(\.longestContinuousDistance).max() {
                    result.append(best)
                }
            }
            return result
        }()

        // Weighted rate (yards/week) from week-over-week improvements
        let weightedRate: Double? = {
            guard weeklyBests.count >= 2 else { return nil }
            var totalWeight = 0.0
            var weightedSum = 0.0
            for i in 0..<(weeklyBests.count - 1) {
                let improvement = weeklyBests[i + 1] - weeklyBests[i]
                let weight = pow(2.0, Double(i)) // recent pairs weigh more
                weightedSum += improvement * weight
                totalWeight += weight
            }
            let ratePerWeek = weightedSum / totalWeight
            return ratePerWeek > 0 ? ratePerWeek / 7.0 : nil // convert to yards/day
        }()

        let estimatedCompletion: String = {
            guard let rate = weightedRate else { return "Need more data" }
            let remaining = goalDistance - longestContinuousSwim
            guard remaining > 0 else { return "Done!" }
            let daysNeeded = remaining / rate
            let estimatedDate = Calendar.current.date(byAdding: .day, value: Int(daysNeeded), to: .now)
            return estimatedDate?.formatted(date: .abbreviated, time: .omitted) ?? "N/A"
        }()

        let deadline = profile.goalDate
        let remaining = goalDistance - longestContinuousSwim
        let daysUntilDeadline = max(Int(deadline.timeIntervalSince(.now) / 86400), 1)

        let isOnTrack: Bool = {
            guard let rate = weightedRate else { return false }
            guard remaining > 0 else { return true }
            let daysNeeded = remaining / rate
            let estimatedDate = Calendar.current.date(byAdding: .day, value: Int(daysNeeded), to: .now) ?? .distantFuture
            return estimatedDate <= deadline
        }()

        let currentRatePerWeek = (weightedRate ?? 0) * 7
        let requiredRatePerWeek = remaining > 0 ? remaining / Double(daysUntilDeadline) * 7 : 0

        return VStack(spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "target")
                    .foregroundStyle(.blue)
                Text("Goal Progress")
                    .font(.headline)
                Spacer()
            }

            // Progress ring
            ZStack {
                Circle()
                    .stroke(Color(.systemGray5), lineWidth: 12)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(progress >= 1.0 ? Color.green : Color.blue, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut, value: progress)
                VStack(spacing: 4) {
                    Text("\(Int(progress * 100))%")
                        .font(.title.bold())
                    Text("\(Int(longestContinuousSwim))yd / \(Int(goalDistance))yd")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 140, height: 140)

            Divider()

            HStack(spacing: 24) {
                if let best = bestSession {
                    Button {
                        selectedSession = best
                    } label: {
                        VStack(spacing: 4) {
                            Text("Longest Continuous")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(Int(longestContinuousSwim))yd")
                                .font(.subheadline.bold())
                            HStack(spacing: 2) {
                                Text(best.date, format: .dateTime.month(.abbreviated).day().year())
                                    .font(.caption2)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                            }
                            .foregroundStyle(.blue)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    VStack(spacing: 4) {
                        Text("Longest Continuous")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(longestContinuousSwim > 0 ? "\(Int(longestContinuousSwim))yd" : "--")
                            .font(.subheadline.bold())
                        if longestContinuousSwim > 0 {
                            Text("your estimate")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                VStack(spacing: 4) {
                    Text("Target")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(Int(goalDistance))yd")
                        .font(.subheadline.bold())
                }
                VStack(spacing: 4) {
                    Text("Est. Completion")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(estimatedCompletion)
                        .font(.subheadline.bold())
                }
            }

            // On track indicator
            HStack(spacing: 6) {
                Image(systemName: isOnTrack ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(isOnTrack ? .green : .red)
                if isOnTrack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Int(remaining))yd to go · \(daysUntilDeadline) days left")
                            .font(.caption.bold())
                        Text("Current: ~\(Int(currentRatePerWeek))yd/wk · Need: ~\(Int(requiredRatePerWeek))yd/wk")
                            .font(.caption2)
                    }
                    .foregroundStyle(.green)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Int(remaining))yd to go · \(daysUntilDeadline) days left")
                            .font(.caption.bold())
                        Text("Current: ~\(Int(currentRatePerWeek))yd/wk · Need: ~\(Int(requiredRatePerWeek))yd/wk")
                            .font(.caption2)
                    }
                    .foregroundStyle(.red)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
            .background((isOnTrack ? Color.green : Color.red).opacity(0.1), in: RoundedRectangle(cornerRadius: 10))

        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

}

// MARK: - HKWorkoutProxy

import HealthKit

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

// MARK: - StatCard

struct StatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
            Text(value)
                .font(.title3.bold())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

#Preview {
    DashboardView()
        .modelContainer(for: SwimSession.self, inMemory: true)
}
