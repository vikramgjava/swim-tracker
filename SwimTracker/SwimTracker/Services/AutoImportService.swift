import Foundation
import SwiftData
import HealthKit
import OSLog

/// Imports new Apple Watch swims when the app opens or comes back to the foreground.
@MainActor
@Observable
final class AutoImportService {
    static let shared = AutoImportService()

    /// Sessions imported automatically that still need the "how did it go?" check-in.
    var pendingCheckIns: [PersistentIdentifier] = []
    var isImporting = false
    var lastImportCount = 0
    var lastError: String?

    private let healthKit = HealthKitManager()
    private let log = Logger(subsystem: "com.vikramgjava.swimtracker", category: "AutoImport")
    private var lastRun: Date?

    /// Looks back this far for swims not yet in the app.
    static let lookbackDays = 30

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: "healthKitEnabled") }

    /// Imports new swims. Throttled to once a minute unless `force` is set.
    @discardableResult
    func run(modelContext: ModelContext, force: Bool = false) async -> Int {
        guard isEnabled, healthKit.isAvailable, !isImporting else { return 0 }
        if !force, let lastRun, Date.now.timeIntervalSince(lastRun) < 60 { return 0 }
        lastRun = .now
        isImporting = true
        defer { isImporting = false }

        await healthKit.requestAuthorization()
        await StrengthStore.shared.refresh(using: healthKit)
        let from = Calendar.current.date(byAdding: .day, value: -Self.lookbackDays, to: .now) ?? .now
        await healthKit.fetchSwimWorkouts(from: from, to: .now)
        if let error = healthKit.errorMessage {
            lastError = error
            healthKit.errorMessage = nil
        }

        let existing = (try? modelContext.fetch(FetchDescriptor<SwimSession>())) ?? []
        let importedIds = Set(existing.compactMap(\.healthKitId))
        let newWorkouts = healthKit.recentSwimWorkouts
            .filter { !importedIds.contains($0.uuid.uuidString) }
            .sorted { $0.startDate < $1.startDate }
        guard !newWorkouts.isEmpty else { return 0 }

        var imported: [SwimSession] = []
        var manualSessions = existing.filter { $0.healthKitId == nil }
        for workout in newWorkouts {
            let basics = healthKit.extractWorkoutData(workout: workout)
            let details = await healthKit.fetchWorkoutDetails(for: workout)

            // Already logged by hand (Log Swim or Mark Complete)? Attach the watch data instead of adding a duplicate.
            if let index = Self.matchingManualSession(date: basics.date, distance: basics.distance, in: manualSessions) {
                let manual = manualSessions.remove(at: index)
                manual.healthKitId = workout.uuid.uuidString
                if let details { manual.detailedData = details }
                manual.applyHealthKitMetadata(from: workout)
                continue
            }

            let effort = await healthKit.fetchEffortScore(for: workout)
            let planned = Self.matchPlannedWorkout(for: basics.date, in: modelContext)

            let session = SwimSession(
                date: basics.date,
                distance: basics.distance,
                duration: basics.duration,
                notes: "",
                difficulty: effort ?? 5,
                workoutId: planned?.id.uuidString,
                healthKitId: workout.uuid.uuidString,
                detailedData: details
            )
            session.applyHealthKitMetadata(from: workout)
            if session.isOpenWaterSwim {
                session.waterTemperatureF = await healthKit.fetchWaterTemperature(for: workout)
            }
            modelContext.insert(session)
            if let planned {
                planned.isCompleted = true
                planned.completedDate = basics.date
            }
            imported.append(session)
        }

        do {
            try modelContext.save()
        } catch {
            lastError = "Couldn't save imported swims: \(error.localizedDescription)"
            log.error("Save failed: \(error.localizedDescription)")
            return 0
        }

        // Only ask about swims from the last couple of days; older backfill is just imported.
        let recentCutoff = Calendar.current.date(byAdding: .day, value: -2, to: .now) ?? .now
        pendingCheckIns.append(contentsOf: imported.filter { $0.date >= recentCutoff }.map(\.persistentModelID))
        lastImportCount = imported.count
        log.info("Imported \(imported.count) swim(s)")
        return imported.count
    }

    /// An incomplete planned workout on the same day as the swim, else one planned for the day before
    /// (a swim done a day late). Never a future day's workout.
    static func matchPlannedWorkout(for date: Date, in context: ModelContext) -> Workout? {
        let open = (try? context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { !$0.isCompleted }))) ?? []
        return matchPlanned(for: date, among: open.map { ($0.scheduledDate, $0) }).map { $0 }
    }

    static func matchPlanned<T>(for date: Date, among candidates: [(Date, T)], calendar: Calendar = .current) -> T? {
        if let sameDay = candidates.first(where: { calendar.isDate($0.0, inSameDayAs: date) }) {
            return sameDay.1
        }
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: date) else { return nil }
        return candidates.first(where: { calendar.isDate($0.0, inSameDayAs: yesterday) })?.1
    }

    /// A hand-logged session on the same day whose distance is within 25% (or 200 yd) of the watch swim.
    static func matchingManualSession(date: Date, distance: Double, in sessions: [SwimSession], calendar: Calendar = .current) -> Int? {
        sessions.firstIndex { s in
            calendar.isDate(s.date, inSameDayAs: date)
                && abs(s.distance - distance) <= max(200, distance * 0.25)
        }
    }
}
