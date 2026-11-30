import Foundation

/// Technique takeaways from Apple Watch lap data. Only laps from the current pool length are compared,
/// because stroke counts and SWOLF change with pool length (the 25 m → 25 yd switch in 2026 would
/// otherwise look like a big "improvement").
enum TechniqueAnalytics {
    struct Lap {
        var date: Date
        var distance: Double       // yards
        var seconds: Double
        var strokes: Int?
        var stroke: String?
        var heartRate: Int?
    }

    struct SwimData {
        var date: Date
        var laps: [Lap]            // in order
        var longestSetLaps: [Lap]  // laps of the longest continuous set
        var swimSeconds: Double
        var restSeconds: Double
    }

    /// Laps whose length matches the pool (±1 yd), e.g. 25 yd laps but not 27.3 yd (25 m) ones.
    static func matchesPool(_ lap: Lap, poolYards: Double) -> Bool {
        abs(lap.distance - poolYards) <= 1.0
    }

    struct WeekValue: Equatable { var week: Date; var value: Double? }

    /// Weekly medians of a per-swim value; weeks with no swims stay nil so charts can break the line.
    static func weekly(_ values: [(date: Date, value: Double)], from start: Date, to end: Date) -> [WeekValue] {
        let cal = SeasonCalendar.calendar
        var out: [WeekValue] = []
        var w = SeasonCalendar.weekStart(for: start)
        while w <= end {
            let next = cal.date(byAdding: .day, value: 7, to: w) ?? end
            let vals = values.filter { $0.date >= w && $0.date < next }.map(\.value)
            out.append(WeekValue(week: w, value: median(vals)))
            w = next
        }
        return out
    }

    static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Splits a weekly series into runs without gaps (so a chart never draws across empty weeks).
    static func runs(_ series: [WeekValue]) -> [[WeekValue]] {
        var out: [[WeekValue]] = []
        var current: [WeekValue] = []
        for v in series {
            if v.value != nil { current.append(v) } else if !current.isEmpty { out.append(current); current = [] }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Change of the last value against the average of the four weeks before it (only weeks with data).
    static func change(_ series: [WeekValue]) -> (current: Double, delta: Double?)? {
        let vals = series.compactMap(\.value)
        guard let last = vals.last else { return nil }
        let prior = Array(vals.dropLast().suffix(4))
        return (last, prior.isEmpty ? nil : last - prior.reduce(0, +) / Double(prior.count))
    }

    // MARK: Metrics per swim

    /// Median strokes per length on freestyle laps of the pool length.
    static func strokesPerLength(_ s: SwimData, poolYards: Double) -> Double? {
        let counts = s.laps.filter { matchesPool($0, poolYards: poolYards) && ($0.stroke ?? "Freestyle") == "Freestyle" }
            .compactMap { $0.strokes }.map(Double.init)
        return counts.count >= 4 ? median(counts) : nil
    }

    /// Pace fade in the longest continuous set: last third vs first third, percent slower (negative = faster).
    static func paceFade(_ s: SwimData) -> Double? {
        let laps = s.longestSetLaps.filter { $0.distance > 0 && $0.seconds > 0 }
        guard laps.count >= 6 else { return nil }
        let third = laps.count / 3
        let first = laps.prefix(third).map { $0.seconds / $0.distance }
        let last = laps.suffix(third).map { $0.seconds / $0.distance }
        let f = first.reduce(0, +) / Double(first.count)
        let l = last.reduce(0, +) / Double(last.count)
        guard f > 0 else { return nil }
        return (l - f) / f * 100
    }

    /// Share of yards swum freestyle (0–100).
    static func freestyleShare(_ s: SwimData) -> Double? {
        let typed = s.laps.filter { $0.stroke != nil && $0.stroke != "Unknown" }
        let total = typed.reduce(0) { $0 + $1.distance }
        guard total > 0 else { return nil }
        let free = typed.filter { $0.stroke == "Freestyle" }.reduce(0) { $0 + $1.distance }
        return free / total * 100
    }

    /// Share of time swimming (vs resting), 0–100.
    static func swimShare(_ s: SwimData) -> Double? {
        let total = s.swimSeconds + s.restSeconds
        return total > 0 ? s.swimSeconds / total * 100 : nil
    }

    /// Minutes in each heart-rate zone (Recovery, Aerobic, Threshold, Max), weighted by lap time.
    static func zoneMinutes(_ swims: [SwimData]) -> [String: Double] {
        var out: [String: Double] = [:]
        for s in swims {
            for lap in s.laps {
                guard let hr = lap.heartRate else { continue }
                out[hrZoneLabel(hr), default: 0] += lap.seconds / 60
            }
        }
        return out
    }
}

extension TechniqueAnalytics.SwimData {
    init?(_ session: SwimSession) {
        guard let detail = session.detailedData, !detail.sets.isEmpty else { return nil }
        let toLap: (LapData) -> TechniqueAnalytics.Lap = {
            TechniqueAnalytics.Lap(date: session.date, distance: $0.distance, seconds: $0.duration, strokes: $0.strokeCount,
                                   stroke: $0.strokeType, heartRate: $0.heartRate)
        }
        let laps = detail.sets.flatMap { $0.laps.map(toLap) }
        guard !laps.isEmpty else { return nil }
        self.init(date: session.date, laps: laps, longestSetLaps: (detail.longestContinuousSet?.laps ?? []).map(toLap),
                  swimSeconds: detail.sets.reduce(0) { $0 + $1.totalDuration },
                  restSeconds: detail.sets.dropLast().reduce(0) { $0 + $1.restAfter })
    }
}
