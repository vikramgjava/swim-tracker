import SwiftUI
import SwiftData

@main
struct SwimTrackerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Before any view reads the key or a notification response arrives.
        APIKeyStore.migrateFromUserDefaults()
        NotificationService.shared.activate()
        AppAppearance.migrate()
        // Also when iOS relaunches the app in the background to deliver a coach answer (no window is shown then).
        CoachConversation.shared.configure(container)
        CoachBackgroundTransport.shared.reconnect()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seedDemoData") {
            UserDefaults.standard.set(true, forKey: "didOnboard.v1")
        }
        #endif
    }

    /// The same default store `.modelContainer(for:)` used; created here so the coach conversation can use it too.
    let container: ModelContainer = {
        do {
            return try ModelContainer(for: SwimSession.self, ChatMessage.self, Workout.self, EnduranceTarget.self, SeasonPhase.self, CoachNote.self)
        } catch {
            fatalError("Could not open the data store: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(container)
    }
}
