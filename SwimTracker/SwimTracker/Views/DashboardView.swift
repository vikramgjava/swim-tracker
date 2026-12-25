import SwiftUI
import SwiftData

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
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.dark.rawValue
    @Environment(\.colorScheme) private var colorScheme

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
                    let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(sessions, workouts: allWorkouts), workouts: allWorkouts.map(WorkoutPoint.init),
                                                         profile: profile, phases: phaseSpecs)
                    let today = Calendar.current.startOfDay(for: .now)
                    let nextSwim = WeekPlanner.next(in: allWorkouts)
                    let weekStart = SeasonCalendar.weekStart(for: .now)
                    let weekEnd = Calendar.current.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart

                    let upcomingTrip = profile.trips.first { $0.end >= today && $0.start <= (Calendar.current.date(byAdding: .day, value: 14, to: today) ?? today) && $0.mode != .normal }
                    if !profile.hasStarted() {
                        // Before the training start: a calm preview, no streaks or "missed".
                        PreStartCard(profile: profile, firstWeek: allWorkouts.filter { !$0.isCompleted && $0.scheduledDate >= Calendar.current.startOfDay(for: profile.trainingStartDate) }.prefix(4).map { $0 })
                        if let upcomingTrip { TripCard(trip: upcomingTrip) }
                    } else {
                        // 1. What do I do next?
                        NextSwimCard(workout: nextSwim, isOptional: nextSwim.map { WeekPlanner.optionalSwims(in: allWorkouts, currentWeek: snapshot.metrics.currentWeek, profile: profile).contains($0.id) } ?? false) {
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
                        if let upcomingTrip { TripCard(trip: upcomingTrip) }
                    }

                    // 3. Am I improving?
                    OnTrackCard(projection: snapshot.projection, profile: profile,
                                bestEver: sessions.filter { $0.date >= profile.seasonStart }.map(\.longestContinuousDistance).max())
                        .onTapGesture { AppRouter.shared.openStatistics("ontrack") }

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
                            .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    // Recent swims
                    if !sessions.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Recent Sessions")
                                .font(.headline)

                            ForEach(sessions.prefix(5)) { session in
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
                        .cardStyle()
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
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        showingSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    Button {
                        appearance = (colorScheme == .dark ? AppAppearance.light : .dark).rawValue
                        Haptics.selection()
                    } label: {
                        Label(colorScheme == .dark ? "Light Mode" : "Dark Mode",
                              systemImage: colorScheme == .dark ? "sun.max" : "moon")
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
            Label("Trends appear once two weeks in the last 12 have swims.", systemImage: "chart.line.uptrend.xyaxis")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .cardStyle()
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
                thisMonthTile
            }
            Text("Tap a card above for the full charts in Statistics. Changes compare with the average of the previous 4 weeks.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { AppRouter.shared.openStatistics("fitter") }
    }

    /// Month-to-date yards against the same days of last month.
    private var thisMonthTile: some View {
        let months = MonthlyProgress.months(sessions.map { MonthlyProgress.Swim(date: $0.date, yards: $0.distance, longest: $0.longestContinuousDistance) },
                                            monthsBack: 5)
        let current = months.last
        let previous = months.dropLast().last
        let prevSame = current.flatMap { c in previous.map { $0.yards(through: c.daysElapsed) } }
        let tile = TrendTile(current: current?.yards, previousAverage: prevSame, history: months.map(\.yards))
        let prevName = previous?.start.formatted(.dateTime.month(.abbreviated)) ?? "last month"
        return TrendTileView(title: "This month", tile: tile, format: { "\(Int($0).formatted()) yd" }, tint: .blue,
                             comparison: "vs \(prevName) 1–\(current?.daysElapsed ?? 1)",
                             comparisonSpoken: "compared with the same days of \(prevName)")
    }

    private func personalRecords(metrics: TrainingMetrics) -> [PersonalRecord] {
        let excluded = PaceFilter.excludedKeys(Array(sessions))
        let swims = sessions.filter { !excluded.contains($0.recordKey) }.map { s in
            PersonalRecords.Swim(date: s.date, distance: s.distance, minutes: s.duration, longest: s.longestContinuousDistance,
                                 setPaces: (s.detailedData?.sets ?? []).map { (distance: $0.totalDistance, seconds: $0.totalDuration) },
                                 laps: RecordsComparison.Swim(s).sets)
        }
        return PersonalRecords.compute(swims: swims, weeks: metrics.seasonWeeks)
    }

}

#Preview {
    DashboardView()
        .modelContainer(for: SwimSession.self, inMemory: true)
}
