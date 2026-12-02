import Foundation
import SwiftData
import HealthKit

struct LapData: Codable, Identifiable {
    var id = UUID()
    var distance: Double        // yards
    var duration: TimeInterval  // seconds
    var strokeCount: Int?
    var swolf: Int?             // strokeCount + seconds (nil if no stroke data)
    var pace: Double?           // minutes per 100 yards
    var strokeType: String?     // "Freestyle", "Backstroke", etc.
    var heartRate: Int?         // average bpm for this lap
    var startOffset: TimeInterval? = nil // seconds from the workout start (imports from Dec 2026), so short wall rests can be measured
}

struct SwimSet: Codable, Identifiable {
    var id = UUID()
    var laps: [LapData]
    var restAfter: TimeInterval     // seconds of rest after this set
    var totalDistance: Double
    var totalDuration: TimeInterval
    var averageSWOLF: Double?
    var averagePace: Double?        // minutes per 100 yards
    var strokeType: String          // majority stroke type in set
    var averageHeartRate: Int?
    var maxHeartRate: Int?
}

struct WorkoutDetailedData: Codable {
    var sets: [SwimSet]
    var totalDistance: Double
    var totalDuration: TimeInterval
    var longestContinuousDistance: Double? // longest single set distance (no rest); nil for legacy data
    var averageSWOLF: Double?
    var averagePace: Double?        // minutes per 100 yards
    var averageHeartRate: Int?
    var maxHeartRate: Int?
    var heartRateSampleCount: Int? = nil // wrist readings during the swim; nil for data imported before Dec 2026

    /// Computed longest continuous distance: uses stored value, or derives from sets, or falls back to totalDistance
    var effectiveLongestContinuousDistance: Double {
        if let stored = longestContinuousDistance { return stored }
        let fromSets = sets.map(\.totalDistance).max()
        return fromSets ?? totalDistance
    }

    /// Longest single set distance (the set with maximum totalDistance)
    var longestContinuousSet: SwimSet? {
        sets.max { $0.totalDistance < $1.totalDistance }
    }
}

final class DecodeCache {
    var analysis: (json: String, value: WorkoutAnalysis)?
    var detail: (json: String, value: WorkoutDetailedData)?
}

@Model
final class SwimSession {
    var date: Date
    var distance: Double // yards
    var duration: Double // minutes
    var notes: String
    var difficulty: Int  // 1-10
    var workoutId: String? // UUID string linking to source Workout
    var healthKitId: String? // HKWorkout UUID to prevent duplicate imports
    var detailedDataJSON: String? // JSON-encoded WorkoutDetailedData
    var analysisJSON: String? // JSON-encoded WorkoutAnalysis
    var stopReason: String? // what made the swimmer stop: breath, arms, legs, boredom, time (comma separated)
    var isOpenWater: Bool? // nil = unknown/legacy (treated as pool)
    var waterTemperatureF: Double? // °F, from Apple Watch or entered by hand
    var locationName: String? // optional, e.g. "Aquatic Park"
    var isTimeTrial: Bool? // a timed test swim (e.g. 1,000 yd for time)
    /// Set when the athlete fixed a wrong Watch pool length (e.g. 0.5 for 50 m recorded in a 25 m pool); originals kept for undo.
    var poolFixFactor: Double?
    var originalDistance: Double?
    var originalDetailedDataJSON: String?

    /// Stable identity for settings that refer to a swim (records exclusions).
    var recordKey: String { healthKitId ?? "\(Int(date.timeIntervalSince1970))-\(Int(distance))" }

    /// Longest continuous swim distance (no rest). Uses detailed set data if available, falls back to total session distance.
    var longestContinuousDistance: Double {
        detailedData?.effectiveLongestContinuousDistance ?? distance
    }

    /// Longest single set info (distance and duration). Returns nil if no detailed data.
    var longestSingleSet: (distance: Double, duration: TimeInterval)? {
        guard let set = detailedData?.longestContinuousSet else { return nil }
        return (distance: set.totalDistance, duration: set.totalDuration)
    }

    // Decoded JSON is cached; decoding on every access made long lists and charts slow.
    // A reference-type box so filling the cache never mutates the model (no extra view updates).
    @Transient private var decodeCache = DecodeCache()

    var analysis: WorkoutAnalysis? {
        get {
            guard let json = analysisJSON else { return nil }
            if let cache = decodeCache.analysis, cache.json == json { return cache.value }
            guard let data = json.data(using: .utf8),
                  let value = try? JSONDecoder().decode(WorkoutAnalysis.self, from: data) else { return nil }
            decodeCache.analysis = (json, value)
            return value
        }
        set {
            guard let value = newValue, let data = try? JSONEncoder().encode(value) else {
                analysisJSON = nil
                decodeCache.analysis = nil
                return
            }
            analysisJSON = String(data: data, encoding: .utf8)
        }
    }

    var detailedData: WorkoutDetailedData? {
        get {
            guard let json = detailedDataJSON else { return nil }
            if let cache = decodeCache.detail, cache.json == json { return cache.value }
            guard let data = json.data(using: .utf8),
                  let value = try? JSONDecoder().decode(WorkoutDetailedData.self, from: data) else { return nil }
            decodeCache.detail = (json, value)
            return value
        }
        set {
            guard let value = newValue, let data = try? JSONEncoder().encode(value) else {
                detailedDataJSON = nil
                decodeCache.detail = nil
                return
            }
            detailedDataJSON = String(data: data, encoding: .utf8)
        }
    }

    init(date: Date = .now, distance: Double = 0, duration: Double = 0, notes: String = "", difficulty: Int = 5, workoutId: String? = nil, healthKitId: String? = nil, detailedData: WorkoutDetailedData? = nil) {
        self.date = date
        self.distance = distance
        self.duration = duration
        self.notes = notes
        self.difficulty = difficulty
        self.workoutId = workoutId
        self.healthKitId = healthKitId
        if let detailedData, let data = try? JSONEncoder().encode(detailedData) {
            self.detailedDataJSON = String(data: data, encoding: .utf8)
        } else {
            self.detailedDataJSON = nil
        }
    }
}

extension SwimSession {
    var isOpenWaterSwim: Bool { isOpenWater ?? false }

    /// Reads pool/open-water from the HealthKit workout metadata.
    func applyHealthKitMetadata(from workout: HKWorkout) {
        if let raw = workout.metadata?[HKMetadataKeySwimmingLocationType] as? NSNumber,
           let type = HKWorkoutSwimmingLocationType(rawValue: raw.intValue) {
            switch type {
            case .openWater: isOpenWater = true
            case .pool: isOpenWater = false
            default: break
            }
        }
    }
}
