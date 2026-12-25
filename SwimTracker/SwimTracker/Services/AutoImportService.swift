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
        let dismissed = DismissedImports.ids
        let newWorkouts = healthKit.recentSwimWorkouts
            .filter { !importedIds.contains($0.uuid.uuidString) && !dismissed.contains($0.uuid.uuidString) }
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
                Self.merge(watch: workout, basics: basics, details: details, into: manual)
                continue
            }

            let effort = await healthKit.fetchEffortScore(for: workout)
            let planned = Self.matchPlannedWorkout(for: basics.date, yards: basics.distance,
                                                   longest: details?.effectiveLongestContinuousDistance,
                                                   openWater: Self.isOpenWater(workout), in: modelContext)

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

    /// The planned workout a swim did. Swim days are flexible, so any open workout of the same week can match.
    static func matchPlannedWorkout(for date: Date, yards: Double, longest: Double?, openWater: Bool = false, in context: ModelContext) -> Workout? {
        let open = (try? context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { !$0.isCompleted }))) ?? []
        return matchPlannedWorkout(for: date, yards: yards, longest: longest, openWater: openWater, among: open)
    }

    private static func isOpenWater(_ workout: HKWorkout) -> Bool {
        (workout.metadata?[HKMetadataKeySwimmingLocationType] as? NSNumber)?.intValue == HKWorkoutSwimmingLocationType.openWater.rawValue
    }

    /// First that day's workout, if the swim covers most of it. Then the workout of that week, planned for any day, that the
    /// swim covers and is closest to in yards. Else, for a swim cut short, that day's workout or the day before's.
    /// An open water swim takes that week's open water workout first, and a pool swim takes it last.
    /// `longest`: longest piece without stopping, nil when unknown.
    static func matchPlannedWorkout(for date: Date, yards: Double, longest: Double?, openWater: Bool = false, among open: [Workout]) -> Workout? {
        func covers(_ w: Workout) -> Bool {
            guard yards + 1 >= Double(w.actualTotalDistance) * SwimCount.planShare else { return false }
            guard w.isLongSwim, let longest else { return true }
            return longest + 1 >= Double(w.longestPiece) * SwimCount.planShare
        }
        let sorted = open.sorted { $0.scheduledDate < $1.scheduledDate }
        let week = SeasonCalendar.weekStart(for: date)
        if openWater, let planned = sorted.first(where: { SeasonCalendar.weekStart(for: $0.scheduledDate) == week && $0.isOpenWater && covers($0) }) { return planned }
        if let sameDay = sorted.first(where: { Calendar.current.isDate($0.scheduledDate, inSameDayAs: date) && covers($0) }) { return sameDay }
        let sameWeek = sorted.filter { SeasonCalendar.weekStart(for: $0.scheduledDate) == week && covers($0) }
        let pool = sameWeek.filter { !$0.isOpenWater }
        return (openWater || pool.isEmpty ? sameWeek : pool).min { abs(Double($0.actualTotalDistance) - yards) < abs(Double($1.actualTotalDistance) - yards) }
            ?? matchPlanned(for: date, among: sorted.map { ($0.scheduledDate, $0) })
    }

    /// By day only: planned for the same day, else for the day before (a swim done a day late).
    static func matchPlanned<T>(for date: Date, among candidates: [(Date, T)], calendar: Calendar = .current) -> T? {
        if let sameDay = candidates.first(where: { calendar.isDate($0.0, inSameDayAs: date) }) {
            return sameDay.1
        }
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: date) else { return nil }
        return candidates.first(where: { calendar.isDate($0.0, inSameDayAs: yesterday) })?.1
    }

    /// Copies the watch's measured values onto a hand-logged session (keeps the user's notes, effort and reasons).
    static func merge(watch workout: HKWorkout, basics: (distance: Double, duration: Double, date: Date),
                      details: WorkoutDetailedData?, into manual: SwimSession) {
        manual.healthKitId = workout.uuid.uuidString
        manual.date = basics.date
        if basics.distance > 0 { manual.distance = basics.distance }
        if basics.duration > 0 { manual.duration = basics.duration }
        if let details { manual.detailedData = details }
        manual.applyHealthKitMetadata(from: workout)
    }

    /// Links an unlinked swim to the planned workout it did, and ticks that workout off.
    static func link(_ session: SwimSession, toWorkoutId id: String?, in context: ModelContext) {
        guard session.workoutId == nil, let workout = Workout.find(idString: id, in: context) else { return }
        session.workoutId = workout.id.uuidString
        workout.isCompleted = true
        workout.completedDate = session.date
    }

    /// Before deleting a swim: if it is a duplicate (the same swim also came from the Watch, or was logged twice), the copy
    /// that stays takes over its planned workout. Otherwise the workout stays done with no swim linked to it.
    static func passLink(from deleted: SwimSession, to sessions: [SwimSession]) {
        guard let id = deleted.workoutId else { return }
        let others = sessions.filter { $0 !== deleted }
        guard !others.contains(where: { $0.workoutId == id }) else { return }
        let unlinked = others.filter { $0.workoutId == nil }
        guard let index = matchingManualSession(date: deleted.date, distance: deleted.distance, in: unlinked) else { return }
        unlinked[index].workoutId = id
    }

    /// Fresh check (not a cached query) for a session with this HealthKit id.
    static func isAlreadyImported(_ id: String, in context: ModelContext) -> Bool {
        let descriptor = FetchDescriptor<SwimSession>(predicate: #Predicate { $0.healthKitId == id })
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    /// Hand-logged sessions (no HealthKit id), fetched fresh.
    static func manualSessions(in context: ModelContext) -> [SwimSession] {
        let descriptor = FetchDescriptor<SwimSession>(predicate: #Predicate { $0.healthKitId == nil })
        return (try? context.fetch(descriptor)) ?? []
    }

    /// A hand-logged session on the same day whose distance is within 25% (or 200 yd) of the watch swim.
    static func matchingManualSession(date: Date, distance: Double, in sessions: [SwimSession], calendar: Calendar = .current) -> Int? {
        sessions.firstIndex { s in
            calendar.isDate(s.date, inSameDayAs: date)
                && abs(s.distance - distance) <= max(200, distance * 0.25)
        }
    }
}

/// HealthKit swims the user deleted from the app, so automatic import does not bring them back.
enum DismissedImports {
    private static let key = "dismissedHealthKitIds"

    static var ids: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func add(_ id: String) {
        var set = ids
        set.insert(id)
        UserDefaults.standard.set(Array(set), forKey: key)
    }

    static func remove(_ id: String) {
        var set = ids
        guard set.remove(id) != nil else { return }
        UserDefaults.standard.set(Array(set), forKey: key)
    }
}
