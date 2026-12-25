import Foundation
import UserNotifications
import OSLog
import Observation

enum AppTab: String, Hashable {
    case dashboard, statistics, upcoming, coach
}

/// Small shared router so notifications can switch tabs.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()
    var selectedTab: AppTab = .dashboard
    /// A prompt to drop into the coach text field (set by the weekly check-in notification).
    var pendingCoachPrompt: String?
    /// Section of the Statistics tab to scroll to (e.g. "ontrack", "fitter").
    var statsAnchor: String?

    func openStatistics(_ anchor: String) {
        statsAnchor = anchor
        selectedTab = .statistics
    }
}

/// Schedules local workout reminders and the Sunday weekly check-in.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    static let workoutPrefix = "workout-"
    static let weeklyCheckInID = "weekly-checkin"
    static let weeklyCheckInPrompt = "Weekly check-in: here's how my week went. What should next week look like?"

    private let center = UNUserNotificationCenter.current()
    private let log = Logger(subsystem: "com.vikramgjava.swimtracker", category: "Notifications")

    func activate() {
        center.delegate = self
    }

    /// Asks for permission. Returns true if notifications are allowed.
    func requestAuthorization() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            log.error("Notification authorization failed: \(error.localizedDescription)")
            return false
        }
    }

    struct WorkoutReminder: Equatable {
        var id: UUID
        var date: Date
        var title: String
        var distance: Int
        var hasShortVersion: Bool
        var isOptional = false
    }

    /// Replaces all workout reminders and the weekly check-in to match the profile.
    private var generation = 0

    func reschedule(workouts: [WorkoutReminder], profile: AthleteProfile, weeklySummary: String? = nil, now: Date = .now) async {
        // Only the newest call may add reminders; an older call that resumes later stops quietly.
        generation += 1
        let mine = generation
        let pending = await center.pendingNotificationRequests()
        guard mine == generation else { return }
        let ours = pending.map(\.identifier).filter { $0.hasPrefix(Self.workoutPrefix) || $0 == Self.weeklyCheckInID }
        center.removePendingNotificationRequests(withIdentifiers: ours)

        let settings = await center.notificationSettings()
        guard mine == generation else { return }
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }

        if profile.workoutRemindersEnabled {
            let calendar = Calendar.current
            for w in workouts.sorted(by: { $0.date < $1.date }).prefix(20) {
                var comps = calendar.dateComponents([.year, .month, .day], from: w.date)
                comps.hour = profile.workoutReminderHour
                comps.minute = 0
                guard let fire = calendar.date(from: comps), fire > now else { continue }
                let content = UNMutableNotificationContent()
                content.title = "\(w.isOptional ? "Optional swim today?" : "Swim today?") \(w.title)"
                content.body = w.hasShortVersion
                    ? "\(w.distance) yd planned. Short on time? There's a 25-minute version. Another day this week works too."
                    : "\(w.distance) yd planned. Another day this week works too."
                content.sound = .default
                content.userInfo = ["tab": AppTab.upcoming.rawValue]
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                guard mine == generation else { return }
                await add(UNNotificationRequest(identifier: Self.workoutPrefix + w.id.uuidString, content: content, trigger: trigger))
            }
        }

        if profile.weeklyCheckInEnabled {
            let content = UNMutableNotificationContent()
            content.title = "Your week in review"
            content.body = (weeklySummary.map { $0 + " " } ?? "") + "Tap for the recap and next week's swims."
            content.sound = .default
            content.userInfo = ["tab": AppTab.coach.rawValue, "prompt": Self.weeklyCheckInPrompt]
            var comps = DateComponents()
            comps.weekday = 1
            comps.hour = 18
            comps.minute = 0
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            await add(UNNotificationRequest(identifier: Self.weeklyCheckInID, content: content, trigger: trigger))
        }
    }

    private func add(_ request: UNNotificationRequest) async {
        do {
            try await center.add(request)
        } catch {
            log.error("Scheduling \(request.identifier, privacy: .public) failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Delegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let tab = (info["tab"] as? String).flatMap(AppTab.init(rawValue:))
        let prompt = info["prompt"] as? String
        await MainActor.run {
            if let tab { AppRouter.shared.selectedTab = tab }
            if let prompt { AppRouter.shared.pendingCoachPrompt = prompt }
        }
    }
}
