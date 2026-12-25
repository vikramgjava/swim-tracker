import Foundation

/// Instant, rule-based plan adjustments for "life happens" moments. Pure functions over value types so they
/// can be previewed (before / after) and tested; applying them writes back to the Workout models.
enum CoachAdjustment: String, CaseIterable, Identifiable {
    case missedSwim, shortOnTime, tiredOrSore, travelling, tooEasy, tooHard

    var id: String { rawValue }

    var label: String {
        switch self {
        case .missedSwim: return "Missed a swim"
        case .shortOnTime: return "Short on time"
        case .tiredOrSore: return "Tired or sore"
        case .travelling: return "Travelling"
        case .tooEasy: return "Too easy"
        case .tooHard: return "Too hard"
        }
    }

    var systemImage: String {
        switch self {
        case .missedSwim: return "calendar.badge.exclamationmark"
        case .shortOnTime: return "timer"
        case .tiredOrSore: return "bed.double"
        case .travelling: return "airplane"
        case .tooEasy: return "arrow.up.circle"
        case .tooHard: return "arrow.down.circle"
        }
    }

    /// One sentence shown above the before/after preview.
    var explanation: String {
        switch self {
        case .missedSwim: return "No catching up or doubling up. If you missed this week's long swim, it takes the place of your next swim."
        case .shortOnTime: return "Your next swim becomes its 25-minute version: same skill, shorter main set."
        case .tiredOrSore: return "Your next swim becomes an easy technique swim with about 40% less main set and longer rests."
        case .travelling: return "Swims in the next 3 days are skipped. Two planned swims, or any swims of 20+ minutes, later in the week still keep the week if one is the longer swim."
        case .tooEasy: return "Main sets for the next 7 days grow by about 10%."
        case .tooHard: return "Main sets for the next 7 days shrink by about 15% with 10 s more rest."
        }
    }
}

struct WorkoutDraft: Equatable, Identifiable {
    var id: UUID
    var date: Date
    var title: String
    var focus: String
    var effort: String
    var sets: [WorkoutSet]
    var skipped = false

    var total: Int { skipped ? 0 : sets.reduce(0) { $0 + $1.reps * $1.distance } }

    static func == (a: WorkoutDraft, b: WorkoutDraft) -> Bool {
        a.id == b.id && a.date == b.date && a.title == b.title && a.effort == b.effort && a.skipped == b.skipped
            && a.sets.map { "\($0.type)\($0.reps)x\($0.distance)r\($0.rest)" } == b.sets.map { "\($0.type)\($0.reps)x\($0.distance)r\($0.rest)" }
    }
}

extension WorkoutDraft {
    init(_ w: Workout) {
        self.init(id: w.id, date: w.scheduledDate, title: w.title, focus: w.focus, effort: w.effortLevel, sets: w.sets)
    }
}

enum CoachAdjuster {
    /// Returns the drafts after the adjustment. Only future workouts (from `today`) are passed in.
    static func apply(_ adjustment: CoachAdjustment, to drafts: [WorkoutDraft], pool: Int = 25, today: Date = .now) -> [WorkoutDraft] {
        let cal = Calendar.current
        var out = drafts.sorted { $0.date < $1.date }
        guard !out.isEmpty else { return out }
        func round(_ x: Double) -> Int { max(Int((x / Double(pool)).rounded()) * pool, pool) }
        func scaleMain(_ d: inout WorkoutDraft, _ factor: Double, extraRest: Int = 0) {
            d.sets = d.sets.map { s in
                guard s.type == "Main" || s.type == "Drill" || s.type == "Open Water" else { return s }
                var n = s
                if s.reps > 1 {
                    let scaled = Double(s.reps) * factor
                    n.reps = max(factor > 1 ? Int(scaled.rounded(.up)) : Int(scaled.rounded(.down)), 1)
                } else {
                    n.distance = round(Double(s.distance) * factor)
                }
                n.rest = max(s.rest + extraRest, 0)
                return n
            }
        }

        switch adjustment {
        case .shortOnTime:
            scaleMain(&out[0], 0.5)
            out[0].sets = out[0].sets.map { s in
                guard s.type == "Warm-up" || s.type == "Cool Down" else { return s }
                var n = s; n.distance = min(s.distance, s.type == "Warm-up" ? 100 : 50); return n
            }
            if !out[0].title.hasSuffix("(short)") { out[0].title += " (short)" }
        case .tiredOrSore:
            scaleMain(&out[0], 0.6, extraRest: 15)
            out[0].effort = "3-4/10"
            out[0].title = "Easy technique"
            out[0].focus = "Technique"
        case .travelling:
            let cutoff = cal.date(byAdding: .day, value: 3, to: cal.startOfDay(for: today)) ?? today
            for i in out.indices where out[i].date < cutoff { out[i].skipped = true }
        case .tooEasy:
            let end = cal.date(byAdding: .day, value: 7, to: today) ?? today
            for i in out.indices where out[i].date < end { scaleMain(&out[i], 1.1) }
        case .tooHard:
            let end = cal.date(byAdding: .day, value: 7, to: today) ?? today
            for i in out.indices where out[i].date < end { scaleMain(&out[i], 0.85, extraRest: 10) }
        case .missedSwim:
            // If the long swim was earlier this week and missed, the caller passes it in as the first draft with a
            // past date; move it to the next free swim day by swapping with the first upcoming non-long swim.
            if let missedLong = out.firstIndex(where: { $0.date < cal.startOfDay(for: today) && $0.focus.lowercased().contains("long") }),
               let next = out.firstIndex(where: { $0.date >= cal.startOfDay(for: today) && !$0.focus.lowercased().contains("long") }) {
                let nextDate = out[next].date
                out[next].skipped = true
                out[missedLong].date = nextDate
            }
            // Past missed workouts that were not moved stay as history.
        }
        return out
    }
}
