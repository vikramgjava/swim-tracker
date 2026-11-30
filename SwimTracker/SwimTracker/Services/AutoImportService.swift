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
        for workout in newWorkouts {
            let basics = healthKit.extractWorkoutData(workout: workout)
            let details = await healthKit.fetchWorkoutDetails(for: workout)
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

    /// An incomplete planned workout on the same day as the swim, else within a day either side.
    static func matchPlannedWorkout(for date: Date, in context: ModelContext) -> Workout? {
        let open = (try? context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { !$0.isCompleted }))) ?? []
        let calendar = Calendar.current
        if let sameDay = open.first(where: { calendar.isDate($0.scheduledDate, inSameDayAs: date) }) {
            return sameDay
        }
        return open
            .filter { abs($0.scheduledDate.timeIntervalSince(calendar.startOfDay(for: date))) <= 36 * 3600 }
            .min { abs($0.scheduledDate.timeIntervalSince(date)) < abs($1.scheduledDate.timeIntervalSince(date)) }
    }
}
