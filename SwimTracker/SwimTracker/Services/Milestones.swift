import Foundation

/// Inputs shared by the recap, readiness checklist and badges.
struct MilestoneSwim {
    var date: Date
    var distance: Double
    var minutes: Double
    var longest: Double
    var longestMinutes: Double?
    var isOpenWater: Bool
    var waterTempF: Double?
    var isTimeTrial: Bool
    var reasons: Set<StopReason>
}

extension MilestoneSwim {
    init(_ s: SwimSession) {
        self.init(date: s.date, distance: s.distance, minutes: s.duration, longest: s.longestContinuousDistance,
                  longestMinutes: s.longestSingleSet.map { $0.duration / 60 }, isOpenWater: s.isOpenWaterSwim,
                  waterTempF: s.waterTemperatureF, isTimeTrial: s.isTimeTrial ?? false, reasons: StopReason.parse(s.stopReason))
    }
}

// MARK: - Weekly recap

struct WeeklyRecap: Equatable {
    var weekStart: Date
    var kept: Bool
    var swims: Int
    var yards: Int
    var longest: Int
    var longestChange: Int?
    var topStopReason: String?
    var newRecords: [String]
    var nextWeekSwims: Int

    var headline: String {
        kept ? "Week kept: \(swims) swim\(swims == 1 ? "" : "s"), \(yards.formatted()) yd." : (swims == 0 ? "Missed week. Restart gently." : "Not kept: \(swims) swim\(swims == 1 ? "" : "s"). Two counts.")
    }

    var lines: [String] {
        var out: [String] = []
        if longest > 0 {
            var l = "Longest swim \(longest) yd"
            if let c = longestChange, c != 0 { l += " (\(c > 0 ? "+" : "−")\(abs(c)) vs week before)" }
            out.append(l + ".")
        }
        if !newRecords.isEmpty { out.append("New record: \(newRecords.joined(separator: ", ")).") }
        if let r = topStopReason { out.append("Most often stopped for: \(r.lowercased()).") }
        out.append(nextWeekSwims > 0 ? "\(nextWeekSwims) swim\(nextWeekSwims == 1 ? "" : "s") planned ahead." : "Plan next week in the Plan tab.")
        return out
    }

    /// Recap of the last complete week before `today`.
    static func make(swims: [MilestoneSwim], weeks: [WeekRecord], records: [PersonalRecord], plannedNextWeek: Int,
                     today: Date = .now) -> WeeklyRecap? {
        let cal = SeasonCalendar.calendar
        let thisWeek = SeasonCalendar.weekStart(for: today)
        guard let lastStart = cal.date(byAdding: .day, value: -7, to: thisWeek) else { return nil }
        let inWeek = swims.filter { $0.date >= lastStart && $0.date < thisWeek }
        let before = swims.filter { $0.date >= (cal.date(byAdding: .day, value: -7, to: lastStart) ?? lastStart) && $0.date < lastStart }
        let record = weeks.first { cal.isDate($0.weekStart, inSameDayAs: lastStart) }
        let longest = Int(inWeek.map(\.longest).max() ?? 0)
        let prevLongest = before.map(\.longest).max().map(Int.init)
        let reasonCounts = Dictionary(grouping: inWeek.flatMap(\.reasons), by: { $0 }).mapValues(\.count)
        let top = reasonCounts.max { $0.value < $1.value }?.key.label
        return WeeklyRecap(
            weekStart: lastStart,
            kept: record?.kept ?? (inWeek.filter { $0.minutes >= 20 }.count >= 2),
            swims: inWeek.count,
            yards: Int(inWeek.reduce(0) { $0 + $1.distance }),
            longest: longest,
            longestChange: prevLongest.map { longest - $0 },
            topStopReason: top,
            newRecords: records.filter { $0.date >= lastStart && $0.date < thisWeek }.map(\.title),
            nextWeekSwims: plannedNextWeek)
    }
}

// MARK: - Race readiness

struct ReadinessItem: Identifiable, Equatable {
    var id: String { title }
    var title: String
    var detail: String
    var done: Bool
}

enum RaceReadiness {
    static let openWaterTarget = 4
    static let coldTarget = 2
    static let coldThresholdF = 62.0

    static func items(swims: [MilestoneSwim], profile: AthleteProfile, phases: [PhaseSpec], today: Date = .now) -> [ReadinessItem] {
        let race = profile.eventDistanceYards
        let longest = swims.map(\.longest).max() ?? 0
        let cutoff = profile.qualifyingMinutesPerMile
        // Best mile-equivalent from timed tests and long continuous swims with time.
        let bestMile: Double? = swims.compactMap { s -> Double? in
            if s.isTimeTrial, s.distance >= 500, s.minutes > 0 { return s.minutes / s.distance * 1760 * (s.distance >= 1760 ? 1 : 1.06) }
            if let m = s.longestMinutes, s.longest >= 1000 { return m / s.longest * 1760 * (s.longest >= 1760 ? 1 : 1.06) }
            return nil
        }.min()
        let ow = swims.filter(\.isOpenWater)
        let cold = ow.filter { ($0.waterTempF ?? 99) <= coldThresholdF }
        let bay = ow.contains { $0.distance >= 1760 }
        let taperStart = phases.first { $0.kind == .taper }?.startDate
        return [
            ReadinessItem(title: "Mile under the cut-off",
                          detail: bestMile.map { "Best: \(formatMinutes($0)) per mile (cut-off \(Int(cutoff)) min)" } ?? "Do a timed test of 1,000 yd or more",
                          done: (bestMile ?? .infinity) <= cutoff),
            ReadinessItem(title: "Race distance without stopping",
                          detail: "Longest: \(Int(longest).formatted()) of \(Int(race).formatted()) yd",
                          done: longest >= race),
            ReadinessItem(title: "\(openWaterTarget) open water swims",
                          detail: "\(ow.count) of \(openWaterTarget), always with a group",
                          done: ow.count >= openWaterTarget),
            ReadinessItem(title: "\(coldTarget) cold-water swims (≤ \(Int(coldThresholdF))°F)",
                          detail: "\(cold.count) of \(coldTarget)",
                          done: cold.count >= coldTarget),
            ReadinessItem(title: "A practice mile in open water",
                          detail: bay ? "Done" : "A supervised 1-mile swim, ideally in the bay",
                          done: bay),
            ReadinessItem(title: "Taper started",
                          detail: taperStart.map { "Starts \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? "Set in the season plan",
                          done: taperStart.map { today >= $0 } ?? false)
        ]
    }
}

// MARK: - Badges

struct Badge: Identifiable, Equatable {
    var id: String { title }
    var title: String
    var systemImage: String
    var earnedOn: Date?
}

enum Badges {
    static func compute(swims: [MilestoneSwim], weeks: [WeekRecord], raceYards: Double = 2640) -> [Badge] {
        let sorted = swims.sorted { $0.date < $1.date }
        func first(where f: (MilestoneSwim) -> Bool) -> Date? { sorted.first(where: f)?.date }
        var streakDate: Date?
        var run = 0
        for w in weeks.sorted(by: { $0.weekStart < $1.weekStart }) {
            run = w.kept ? run + 1 : 0
            if run >= 4 && streakDate == nil { streakDate = w.weekStart }
        }
        return [
            Badge(title: "First 500 yd", systemImage: "5.circle.fill", earnedOn: first { $0.longest >= 500 }),
            Badge(title: "First 1,000 yd", systemImage: "1.circle.fill", earnedOn: first { $0.longest >= 1000 }),
            Badge(title: "First mile", systemImage: "medal.fill", earnedOn: first { $0.longest >= 1760 }),
            Badge(title: "Race distance", systemImage: "flag.checkered", earnedOn: first { $0.longest >= raceYards }),
            Badge(title: "3,200 yd", systemImage: "trophy.fill", earnedOn: first { $0.longest >= 3200 }),
            Badge(title: "4 kept weeks", systemImage: "flame.fill", earnedOn: streakDate),
            Badge(title: "First timed test", systemImage: "stopwatch.fill", earnedOn: first { $0.isTimeTrial }),
            Badge(title: "First open water", systemImage: "water.waves", earnedOn: first { $0.isOpenWater })
        ]
    }
}
