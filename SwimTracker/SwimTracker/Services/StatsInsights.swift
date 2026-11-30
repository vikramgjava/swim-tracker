import Foundation

/// Range for the Statistics tab.
enum StatsRange: String, CaseIterable, Identifiable {
    case fourWeeks = "4 weeks", season = "This season", allTime = "All time"
    var id: String { rawValue }

    func start(profile: AthleteProfile, earliest: Date?, now: Date = .now) -> Date {
        switch self {
        case .fourWeeks: return Calendar.current.date(byAdding: .day, value: -28, to: SeasonCalendar.weekStart(for: now).addingTimeInterval(7 * 86_400)) ?? now
        case .season: return profile.seasonStart
        case .allTime: return min(earliest ?? profile.seasonStart, profile.seasonStart)
        }
    }
}

/// "What changed": the biggest movers over the last 4 weeks against the 4 before.
struct Mover: Identifiable, Equatable {
    var id: String { title }
    var title: String
    var current: Double
    var previous: Double
    var lowerIsBetter: Bool
    var format: Format

    enum Format: Equatable { case yards, pace, count, minutes }

    var delta: Double { current - previous }
    var relative: Double { previous == 0 ? (current == 0 ? 0 : 1) : abs(delta) / abs(previous) }
    var isImprovement: Bool { lowerIsBetter ? delta < 0 : delta > 0 }

    func text(_ v: Double) -> String {
        switch format {
        case .yards: return "\(Int(v.rounded()).formatted()) yd"
        case .pace: return formatPace(v) + "/100"
        case .count: return String(format: v.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f" : "%.1f", v)
        case .minutes: return "\(Int(v.rounded())) min"
        }
    }

    var deltaText: String {
        let sign = delta > 0 ? "+" : "−"
        switch format {
        case .pace: return "\(sign)\(Int((abs(delta) * 60).rounded())) s"
        default: return sign + text(abs(delta))
        }
    }
}

enum StatsInsights {
    /// Windows: last 28 days ending now, and the 28 days before.
    static func windows(now: Date = .now) -> (recent: ClosedRange<Date>, prior: ClosedRange<Date>) {
        let cal = Calendar.current
        let recentStart = cal.date(byAdding: .day, value: -28, to: now) ?? now
        let priorStart = cal.date(byAdding: .day, value: -56, to: now) ?? now
        return (recentStart...now, priorStart...recentStart.addingTimeInterval(-1))
    }

    static func movers(swims: [ChartSwim], now: Date = .now, limit: Int = 3) -> [Mover] {
        let w = windows(now: now)
        let recent = swims.filter { w.recent.contains($0.date) }
        let prior = swims.filter { w.prior.contains($0.date) }
        guard !recent.isEmpty, !prior.isEmpty else { return [] }

        func easyPace(_ s: [ChartSwim]) -> Double? {
            let v = s.filter { $0.effort <= 6 }.compactMap(\.avgPace)
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        var out: [Mover] = []
        func add(_ title: String, _ c: Double?, _ p: Double?, lower: Bool = false, _ f: Mover.Format) {
            guard let c, let p, c.isFinite, p.isFinite else { return }
            out.append(Mover(title: title, current: c, previous: p, lowerIsBetter: lower, format: f))
        }
        add("Longest continuous", recent.map(\.longest).max(), prior.map(\.longest).max(), .yards)
        add("Yards per week", recent.reduce(0) { $0 + $1.distance } / 4, prior.reduce(0) { $0 + $1.distance } / 4, .yards)
        add("Swims per week", Double(recent.count) / 4, Double(prior.count) / 4, .count)
        add("Easy pace", easyPace(recent), easyPace(prior), lower: true, .pace)
        add("Longest swim time", recent.compactMap(\.longestMinutes).max(), prior.compactMap(\.longestMinutes).max(), .minutes)
        return Array(out.filter { $0.delta != 0 }.sorted { $0.relative > $1.relative }.prefix(limit))
    }

    // MARK: Takeaways (one sentence, a number and a delta)

    /// Weekly median easy pace (min/100 yd) for swims rated 6/10 or easier; the same series the card draws.
    static func easyPaceSeries(swims: [ChartSwim], from start: Date, to end: Date = .now) -> [TechniqueAnalytics.WeekValue] {
        TechniqueAnalytics.weekly(swims.filter { $0.effort <= 6 }.compactMap { s in s.avgPace.map { (s.date, $0) } }, from: start, to: end)
    }

    static func fitnessTakeaway(series: [TechniqueAnalytics.WeekValue]) -> String {
        guard let c = TechniqueAnalytics.change(series) else {
            return "Log swims rated 6/10 or easier to track your easy pace."
        }
        guard let d = c.delta else { return "Easy pace \(formatPace(c.current))/100 yd. A trend appears after a second week of easy swims." }
        let secs = Int((d * 60).rounded())
        if secs == 0 { return "Easy pace \(formatPace(c.current))/100 yd, the same as the previous 4 weeks." }
        return "Easy pace \(formatPace(c.current))/100 yd, \(abs(secs)) s \(secs < 0 ? "faster" : "slower") than the previous 4 weeks."
    }

    static func consistencyTakeaway(metrics: TrainingMetrics) -> String {
        let recent = metrics.recentWeeks
        guard !recent.isEmpty else {
            return metrics.currentWeek?.kept == true ? "This week is already kept." : "Your first full week sets the baseline. Two swims keeps it."
        }
        let kept = recent.filter(\.kept).count
        return "Kept \(kept) of the last \(recent.count) weeks; current streak \(metrics.keptStreak) week\(metrics.keptStreak == 1 ? "" : "s")."
    }

    static func efficiencyTakeaway(strokes: [TechniqueAnalytics.WeekValue]) -> String {
        guard let c = TechniqueAnalytics.change(strokes) else {
            return "Strokes per length need Apple Watch swims with stroke counts in your current pool."
        }
        let v = String(format: "%.1f", c.current)
        guard let d = c.delta, abs(d) >= 0.1 else { return "\(v) freestyle strokes per length, steady." }
        return "\(v) freestyle strokes per length, \(String(format: "%.1f", abs(d))) \(d < 0 ? "fewer" : "more") than the previous 4 weeks."
    }

    static func holdingBackTakeaway(swims: [ChartSwim]) -> String {
        let withReasons = swims.filter { !$0.reasons.isEmpty }
        guard !withReasons.isEmpty else { return "Answer \"what made you stop\" after swims to see what limits you." }
        let counts = Dictionary(grouping: withReasons.flatMap(\.reasons), by: { $0 }).mapValues(\.count)
        guard let top = counts.max(by: { $0.value < $1.value }) else { return "" }
        return "\(top.key.label) stopped you in \(top.value) of \(withReasons.count) swims with an answer."
    }

    static func openWaterTakeaway(swims: [ChartSwim]) -> String {
        let ow = swims.filter(\.isOpenWater)
        guard !ow.isEmpty else { return "" }
        let minutes = Int(ow.reduce(0) { $0 + $1.minutes })
        let temps = ow.compactMap(\.waterTempF)
        let tempText = temps.isEmpty ? "" : ", water \(Int(temps.min()!))–\(Int(temps.max()!))°F"
        return "\(ow.count) open water swim\(ow.count == 1 ? "" : "s"), \(minutes) min in total\(tempText)."
    }

    struct Totals: Equatable { var swims: Int; var yards: Int; var hours: Double }

    static func totals(_ swims: [ChartSwim]) -> Totals {
        Totals(swims: swims.count, yards: Int(swims.reduce(0) { $0 + $1.distance }),
               hours: (swims.reduce(0) { $0 + $1.minutes } / 60 * 10).rounded() / 10)
    }
}
