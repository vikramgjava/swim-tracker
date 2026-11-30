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

    var body: some View {
        TabView(selection: $router.selectedTab) {
            DashboardView()
                .tabItem { Label("Dashboard", systemImage: "chart.bar.fill") }
                .tag(AppTab.dashboard)

            StatisticsView()
                .tabItem { Label("Statistics", systemImage: "chart.xyaxis.line") }
                .tag(AppTab.statistics)

            UpcomingView()
                .tabItem { Label("Upcoming", systemImage: "calendar") }
                .tag(AppTab.upcoming)

            ChatView()
                .tabItem { Label("Coach", systemImage: "bubble.left.and.bubble.right.fill") }
                .tag(AppTab.coach)
        }
        .task {
            UnitMigration.migrateIfNeeded(modelContext: modelContext)
            APIKeyStore.migrateFromUserDefaults()
            SeasonPlanStore.ensurePlan(modelContext, profile: ProfileStore.shared.profile)
            #if DEBUG
            if DemoData.isRequested { didOnboard = true }
            DemoData.seedIfRequested(modelContext)
            if let tab = ProcessInfo.processInfo.environment["START_TAB"].flatMap(AppTab.init(rawValue:)) {
                router.selectedTab = tab
            }
            #endif
            NotificationService.shared.activate()
            await refreshInBackground()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await refreshInBackground() }
            }
        }
        .onChange(of: reminderSignature) {
            Task { await rescheduleNotifications() }
        }
        .onChange(of: importer.pendingCheckIns) {
            showNextCheckIn()
        }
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
        await rescheduleNotifications()
    }

    private func rescheduleNotifications() async {
        let today = Calendar.current.startOfDay(for: .now)
        let reminders = openWorkouts.filter { $0.scheduledDate >= today }.map {
            NotificationService.WorkoutReminder(id: $0.id, date: $0.scheduledDate, title: $0.title,
                                                distance: $0.actualTotalDistance, hasShortVersion: $0.shortVersion != nil)
        }
        await NotificationService.shared.reschedule(workouts: reminders, profile: ProfileStore.shared.profile)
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
