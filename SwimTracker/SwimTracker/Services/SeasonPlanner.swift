import Foundation
import SwiftData
import OSLog

/// Value copy of a phase. Used for generation, tests and the coach prompt.
struct PhaseSpec: Equatable, Identifiable {
    var order: Int
    var kind: PhaseKind
    var name: String
    var startDate: Date
    var endDate: Date      // inclusive (start of the last day)
    var focus: String
    var milestone: String
    var milestoneMet: Bool = false

    var id: Int { order }

    func contains(_ date: Date, calendar: Calendar = SeasonCalendar.calendar) -> Bool {
        let day = calendar.startOfDay(for: date)
        return day >= calendar.startOfDay(for: startDate) && day <= calendar.startOfDay(for: endDate)
    }

    var lengthInDays: Int { SeasonCalendar.days(from: startDate, to: endDate) + 1 }
}

enum SeasonPlanner {
    static let taperDays = 14

    /// Builds the default plan backward from the event date. Phase lengths (preferred): Rebuild 6 weeks,
    /// Build 10 weeks, Open water 8 weeks, Taper 14 days; Base takes whatever is left. When the season is too
    /// short for that, phases shrink in proportion and phases with no room are dropped.
    static func generate(profile: AthleteProfile, calendar: Calendar = SeasonCalendar.calendar) -> [PhaseSpec] {
        let start = calendar.startOfDay(for: SeasonCalendar.weekStart(for: profile.trainingStartDate))
        let event = calendar.startOfDay(for: profile.eventDate)
        func add(_ days: Int, to date: Date) -> Date { calendar.date(byAdding: .day, value: days, to: date) ?? date }

        let totalDays = max(SeasonCalendar.days(from: start, to: event), 0)
        let taperLength = min(taperDays, totalDays)
        let taperStart = add(-(taperLength - 1), to: event)
        let preTaper = max(totalDays - taperLength + 1, 0) // days from start up to the day before taper

        // Lengths in days for rebuild, base, build, open water.
        var lengths: [Int]
        if preTaper >= 28 * 7 {
            lengths = [42, preTaper - 42 - 70 - 56, 70, 56]
        } else if preTaper >= 28 {
            let weights = [6.0, 6.0, 10.0, 8.0]
            let weeks = Double(preTaper) / 7.0
            var l = weights.map { max(7, Int((($0 / 30.0) * weeks).rounded()) * 7) }
            let used = l[0] + l[2] + l[3]
            l[1] = preTaper - used
            // Base too small: borrow from build then open water.
            var i = 2
            while l[1] < 7 && i < 4 {
                let take = min(l[i] - 7, 7 - l[1])
                if take > 0 { l[i] -= take; l[1] += take }
                if l[1] >= 7 { break }
                i += 1
            }
            lengths = l
        } else {
            let quarter = preTaper / 4
            lengths = [quarter, quarter, quarter, preTaper - 3 * quarter]
        }

        let kinds: [PhaseKind] = [.rebuild, .base, .build, .openWater]
        var specs: [PhaseSpec] = []
        var cursor = start
        for (kind, length) in zip(kinds, lengths) where length > 0 {
            let end = add(length - 1, to: cursor)
            specs.append(makeSpec(kind: kind, order: specs.count, start: cursor, end: end, profile: profile))
            cursor = add(1, to: end)
        }
        if taperLength > 0 {
            specs.append(makeSpec(kind: .taper, order: specs.count, start: max(taperStart, cursor), end: event, profile: profile))
        }
        return specs
    }

    static func makeSpec(kind: PhaseKind, order: Int, start: Date, end: Date, profile: AthleteProfile) -> PhaseSpec {
        let goal = Int(profile.goalDistance).formatted()
        let (focus, milestone): (String, String) = {
            switch kind {
            case .rebuild:
                return ("Make swimming a habit again. Sessions of 30-40 minutes: technique, relaxed breathing and short varied sets with one skill goal per swim. No long grinding laps.",
                        "4 kept weeks in a row and about 500 yd of relaxed continuous freestyle")
            case .base:
                return ("Grow the long swim by about 10% a week, with an easier week every fourth week. A technique swim and a steady interval swim keep the week varied.",
                        "1,760 yd (1 mile) continuous")
            case .build:
                return ("Build the long swim to 60-75 minutes and add steady intervals. First supervised open water swim from about May and start cold-water acclimatisation. Consider dropping to 3 strength days.",
                        "2,600 yd continuous and a first open water swim")
            case .openWater:
                return ("A weekly group open water swim plus two pool swims. Practise sighting, wetsuit and cold water, and do a rehearsal event of about 1 mile.",
                        "\(goal) yd or 80 minutes continuous")
            case .taper:
                return ("Final 10-14 days before \(profile.eventName): about half the usual volume, keep a little pace work, sleep well and rehearse the logistics.",
                        "Rested and ready on \(profile.eventDate.formatted(date: .abbreviated, time: .omitted))")
            }
        }()
        return PhaseSpec(order: order, kind: kind, name: kind.displayName, startDate: start, endDate: end,
                         focus: focus, milestone: milestone)
    }

    /// Makes phases contiguous after some were edited. Edited phases keep their dates; unedited neighbours
    /// are trimmed or extended to meet them. Every phase keeps at least one day.
    static func makeContiguous(_ phases: [PhaseSpec], changed: Set<Int>, calendar: Calendar = SeasonCalendar.calendar) -> [PhaseSpec] {
        var p = phases.sorted { $0.order < $1.order }
        guard p.count > 1 else { return p }
        func day(_ d: Date, _ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: calendar.startOfDay(for: d)) ?? d }
        for i in 1..<p.count {
            let prev = p[i - 1], cur = p[i]
            if changed.contains(cur.order) && !changed.contains(prev.order) {
                p[i - 1].endDate = day(cur.startDate, -1)
                if p[i - 1].endDate < p[i - 1].startDate { p[i - 1].startDate = p[i - 1].endDate }
            } else {
                p[i].startDate = day(p[i - 1].endDate, 1)
                if p[i].endDate < p[i].startDate { p[i].endDate = p[i].startDate }
            }
        }
        return p
    }

    /// The phase that contains `date`; before the plan starts the first phase, after it ends the last.
    static func currentPhase(in phases: [PhaseSpec], on date: Date = .now) -> PhaseSpec? {
        let sorted = phases.sorted { $0.order < $1.order }
        if let hit = sorted.first(where: { $0.contains(date) }) { return hit }
        guard let first = sorted.first, let last = sorted.last else { return nil }
        return date < first.startDate ? first : last
    }

    /// Whole or partial weeks left in a phase, counting today.
    static func weeksRemaining(in phase: PhaseSpec, from date: Date = .now) -> Int {
        let days = SeasonCalendar.days(from: date, to: phase.endDate) + 1
        return max(Int((Double(days) / 7.0).rounded(.up)), 0)
    }
}

/// SwiftData helpers for the stored plan.
@MainActor
enum SeasonPlanStore {
    private static let log = Logger(subsystem: "com.vikramgjava.swimtracker", category: "SeasonPlan")

    static func fetch(_ context: ModelContext) -> [SeasonPhase] {
        let descriptor = FetchDescriptor<SeasonPhase>(sortBy: [SortDescriptor(\.order)])
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Creates the default plan if there is none.
    static func ensurePlan(_ context: ModelContext, profile: AthleteProfile) {
        if fetch(context).isEmpty {
            regenerate(context, profile: profile)
        }
    }

    /// Replaces the stored plan with freshly generated default dates.
    static func regenerate(_ context: ModelContext, profile: AthleteProfile) {
        for phase in fetch(context) { context.delete(phase) }
        for spec in SeasonPlanner.generate(profile: profile) {
            context.insert(SeasonPhase(spec: spec))
        }
        do {
            try context.save()
        } catch {
            log.error("Saving regenerated plan failed: \(error.localizedDescription)")
        }
    }
}
