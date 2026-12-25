import Foundation
import SwiftData

struct WorkoutSet: Codable, Identifiable {
    var id: UUID
    var type: String // "Warm-up", "KICK", "PULL", "Main", "Anaerobic", "Open Water"
    var reps: Int
    var distance: Int // yards per rep
    var rest: Int // seconds between reps
    var instructions: String

    init(id: UUID = UUID(), type: String, reps: Int, distance: Int, rest: Int, instructions: String) {
        self.id = id
        self.type = type
        self.reps = reps
        self.distance = distance
        self.rest = rest
        self.instructions = instructions
    }
}

@Model
final class Workout {
    var id: UUID
    var scheduledDate: Date
    var title: String
    var totalDistance: Int
    var focus: String
    var effortLevel: String
    var isCompleted: Bool
    var completedDate: Date?
    var notes: String?
    var setsJSON: String
    var source: String? // "builtin" (rule-based week plan) or "coach"; nil for older workouts

    var isBuiltIn: Bool { source == WorkoutSource.builtin.rawValue }

    static let shortVersionPrefix = "Short version (~25 min):"

    /// The ~25 minute version the coach wrote, stored inside `notes`.
    var shortVersion: String? {
        guard let notes, let range = notes.range(of: Self.shortVersionPrefix) else { return nil }
        let rest = notes[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    /// Coach notes without the short version.
    var notesWithoutShortVersion: String? {
        guard let notes else { return nil }
        let main = notes.components(separatedBy: Self.shortVersionPrefix).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return main.isEmpty ? nil : main
    }

    /// The week's longer swim, whichever day it is swum.
    var isLongSwim: Bool {
        let f = focus.lowercased()
        return f.contains("long") && !f.contains("technique")
    }

    var isOpenWater: Bool { focus.lowercased().contains("open water") || sets.contains { $0.type == "Open Water" } }

    /// Yards of the longest single piece.
    var longestPiece: Int { sets.map(\.distance).max() ?? totalDistance }

    /// The day it was swum, or the day it is suggested for.
    var displayDate: Date { isCompleted ? completedDate ?? scheduledDate : scheduledDate }

    var actualTotalDistance: Int {
        let setsTotal = sets.reduce(0) { $0 + ($1.reps * $1.distance) }
        return setsTotal > 0 ? setsTotal : totalDistance
    }

    var sets: [WorkoutSet] {
        get {
            guard let data = setsJSON.data(using: .utf8) else { return [] }
            return (try? JSONDecoder().decode([WorkoutSet].self, from: data)) ?? []
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else {
                setsJSON = "[]"
                return
            }
            setsJSON = String(data: data, encoding: .utf8) ?? "[]"
        }
    }

    init(
        scheduledDate: Date,
        title: String,
        totalDistance: Int,
        focus: String,
        effortLevel: String,
        sets: [WorkoutSet] = [],
        notes: String? = nil
    ) {
        self.id = UUID()
        self.scheduledDate = scheduledDate
        self.title = title
        self.totalDistance = totalDistance
        self.focus = focus
        self.effortLevel = effortLevel
        self.isCompleted = false
        self.completedDate = nil
        self.notes = notes
        // Encode sets to JSON
        if let data = try? JSONEncoder().encode(sets) {
            self.setsJSON = String(data: data, encoding: .utf8) ?? "[]"
        } else {
            self.setsJSON = "[]"
        }
    }
}

extension Workout {
    /// Looks up a workout by the UUID string stored on a SwimSession.
    static func find(idString: String?, in context: ModelContext) -> Workout? {
        guard let idString, let uuid = UUID(uuidString: idString) else { return nil }
        let descriptor = FetchDescriptor<Workout>(predicate: #Predicate { $0.id == uuid })
        return try? context.fetch(descriptor).first
    }
}
