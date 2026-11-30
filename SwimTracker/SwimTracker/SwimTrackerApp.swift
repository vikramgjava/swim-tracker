import SwiftUI
import SwiftData

@main
struct SwimTrackerApp: App {
    init() {
        // Before any view reads the key or a notification response arrives.
        APIKeyStore.migrateFromUserDefaults()
        NotificationService.shared.activate()
        AppAppearance.migrate()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seedDemoData") {
            UserDefaults.standard.set(true, forKey: "didOnboard.v1")
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(for: [SwimSession.self, ChatMessage.self, Workout.self, EnduranceTarget.self, SeasonPhase.self, CoachNote.self])
    }
}
