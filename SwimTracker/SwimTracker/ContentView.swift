import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Query(filter: #Predicate<Workout> { !$0.isCompleted }, sort: \Workout.scheduledDate)
    private var openWorkouts: [Workout]

    @Bindable private var router = AppRouter.shared
    @State private var importer = AutoImportService.shared
    @State private var checkInSession: SwimSession?
    @AppStorage(OnboardingView.doneKey) private var didOnboard = false
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.dark.rawValue
    #if DEBUG
    @State private var debugScreen: DebugScreen?
    #endif

    var body: some View {
        TabView(selection: $router.selectedTab) {
            DashboardView()
                .tabItem { Label("Dashboard", systemImage: "chart.bar.fill") }
                .tag(AppTab.dashboard)

            StatisticsView()
                .tabItem { Label("Statistics", systemImage: "chart.xyaxis.line") }
                .tag(AppTab.statistics)

            UpcomingView()
                .tabItem { Label("Plan", systemImage: "calendar") }
                .tag(AppTab.upcoming)

            CoachTimelineView()
                .tabItem { Label("Coach", systemImage: "bubble.left.and.bubble.right.fill") }
                .badge(CoachConversation.shared.unreadCount)
                .tag(AppTab.coach)
        }
        .preferredColorScheme(AppAppearance(rawValue: appearance)?.colorScheme)
        .task {
            UnitMigration.migrateIfNeeded(modelContext: modelContext)
            #if DEBUG
            if !DemoData.isRequested, didOnboard { StartDateMigration.runIfNeeded(modelContext) }
            #else
            if didOnboard { StartDateMigration.runIfNeeded(modelContext) }
            #endif
            SeasonPlanStore.ensurePlan(modelContext, profile: ProfileStore.shared.profile)
            #if DEBUG
            if DemoData.isRequested { didOnboard = true }
            DemoData.seedIfRequested(modelContext)
            if let tab = ProcessInfo.processInfo.environment["START_TAB"].flatMap(AppTab.init(rawValue:)) {
                router.selectedTab = tab
            }
            if let anchor = ProcessInfo.processInfo.environment["STATS_ANCHOR"] {
                router.statsAnchor = anchor
            }
            #endif
            await refreshInBackground()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                CoachConversation.shared.resumePending()
                Task { await refreshInBackground() }
            }
        }
        .onChange(of: reminderSignature) {
            Task { await rescheduleNotifications() }
        }
        .onChange(of: importer.pendingCheckIns) {
            showNextCheckIn()
        }
        #if DEBUG
        .sheet(item: $debugScreen) { screen in
            DebugScreenView(screen: screen)
        }
        .task {
            if ProcessInfo.processInfo.environment["DEBUG_EXPORT"] != nil,
               let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
               let data = try? ClaudeBridge.exportJSON(context: modelContext) {
                try? data.write(to: docs.appendingPathComponent("swimtracker-export.json"))
            }
            if let raw = ProcessInfo.processInfo.environment["DEBUG_SCREEN"], let screen = DebugScreen(rawValue: raw) {
                try? await Task.sleep(for: .seconds(1.5))
                debugScreen = screen
            }
        }
        #endif
        .fullScreenCover(isPresented: Binding(get: { !didOnboard }, set: { _ in })) {
            OnboardingView()
        }
        .sheet(item: $checkInSession, onDismiss: showNextCheckIn) { session in
            PostSwimCheckInView(session: session) {
                importer.pendingCheckIns.removeAll { $0 == session.persistentModelID }
            }
        }
    }

    /// Changes whenever anything that affects reminders changes.
    private var reminderSignature: String {
        let p = ProfileStore.shared.profile
        let ids = openWorkouts.map { "\($0.id)\($0.scheduledDate.timeIntervalSince1970)" }.joined()
        return "\(p.workoutRemindersEnabled)\(p.workoutReminderHour)\(p.weeklyCheckInEnabled)\(ids)"
    }

    private func refreshInBackground() async {
        await importer.run(modelContext: modelContext)
        if didOnboard { PlanActions.ensureWeekPlanned(in: modelContext) }
        if didOnboard && ProfileStore.shared.profile.autoSendToWatch {
            let workouts = (try? modelContext.fetch(FetchDescriptor<Workout>())) ?? []
            await WatchScheduler.shared.scheduleUpcoming(workouts, hour: max(ProfileStore.shared.profile.workoutReminderHour - 1, 5))
        }
        await rescheduleNotifications()
    }

    private func rescheduleNotifications() async {
        let today = Calendar.current.startOfDay(for: .now)
        let optional = optionalSwims()
        let reminders = openWorkouts.filter { $0.scheduledDate >= today }.map {
            NotificationService.WorkoutReminder(id: $0.id, date: $0.scheduledDate, title: $0.title,
                                                distance: $0.actualTotalDistance, hasShortVersion: $0.shortVersion != nil,
                                                isOptional: optional.contains($0.id))
        }
        await NotificationService.shared.reschedule(workouts: reminders, profile: ProfileStore.shared.profile,
                                                    weeklySummary: currentWeekSummary())
    }

    private func optionalSwims() -> Set<UUID> {
        let sessions = (try? modelContext.fetch(FetchDescriptor<SwimSession>())) ?? []
        let workouts = (try? modelContext.fetch(FetchDescriptor<Workout>())) ?? []
        let profile = ProfileStore.shared.profile
        let week = TrainingMetrics.compute(swimSessions: sessions, workouts: workouts, profile: profile).currentWeek
        return WeekPlanner.optionalSwims(in: workouts, currentWeek: week, profile: profile)
    }

    /// Headline for the Sunday notification: how the current week is going (it ends on Saturday).
    private func currentWeekSummary() -> String? {
        let sessions = (try? modelContext.fetch(FetchDescriptor<SwimSession>())) ?? []
        let workouts = (try? modelContext.fetch(FetchDescriptor<Workout>())) ?? []
        let profile = ProfileStore.shared.profile
        let metrics = TrainingMetrics.compute(swimSessions: sessions, workouts: workouts, profile: profile)
        let nextSunday = Calendar.current.date(byAdding: .day, value: 7, to: SeasonCalendar.weekStart(for: .now)) ?? .now
        return WeeklyRecap.make(swims: sessions.map(MilestoneSwim.init), weeks: metrics.seasonWeeks, records: [],
                                plannedNextWeek: 0, today: nextSunday)?.headline
    }

    private func showNextCheckIn() {
        guard didOnboard, checkInSession == nil, let id = importer.pendingCheckIns.first else { return }
        if let session = modelContext.model(for: id) as? SwimSession {
            checkInSession = session
        } else {
            importer.pendingCheckIns.removeFirst()
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [SwimSession.self, ChatMessage.self, Workout.self, EnduranceTarget.self, SeasonPhase.self, CoachNote.self], inMemory: true)
}
