import Foundation

/// Heart rate for one swim, with a check on how complete the wrist readings were.
/// Wrist heart rate in water often drops out, so numbers are only shown as reliable when enough lengths have a reading.
struct HeartRateSummary: Equatable {
    var average: Int
    var maximum: Int?
    var lapsWithReading: Int
    var laps: Int
    var samples: Int?
    /// Minutes per zone label (Recovery, Aerobic, Threshold, Max Effort), from per-length readings.
    var zoneMinutes: [String: Double]

    static let zoneOrder = ["Recovery", "Aerobic", "Threshold", "Max Effort"]

    var coverage: Double { laps > 0 ? Double(lapsWithReading) / Double(laps) : 0 }

    /// Enough readings to trust: at least half the lengths (and 4) had one, or 10+ samples for a swim without lengths.
    var isReliable: Bool {
        if laps > 1 { return lapsWithReading >= 4 && coverage >= 0.5 }
        return (samples ?? 0) >= 10
    }

    /// Plain-language note when the readings were patchy (nil when they were fine).
    var caveat: String? {
        if isReliable { return nil }
        if laps > 1 {
            return "Patchy reading: \(lapsWithReading) of \(laps) lengths had heart rate. Wrist readings often drop out in water; treat these numbers as rough."
        }
        return "Only a whole-swim average was recorded (no per-length readings), so treat it as rough."
    }

    static func from(_ d: WorkoutDetailedData) -> HeartRateSummary? {
        guard let avg = d.averageHeartRate else { return nil }
        let laps = d.sets.flatMap(\.laps)
        var zones: [String: Double] = [:]
        for lap in laps {
            guard let hr = lap.heartRate else { continue }
            zones[hrZoneLabel(hr), default: 0] += lap.duration / 60
        }
        return HeartRateSummary(average: avg, maximum: d.maxHeartRate,
                                lapsWithReading: laps.filter { $0.heartRate != nil }.count,
                                laps: laps.count, samples: d.heartRateSampleCount, zoneMinutes: zones)
    }
}

enum HeartRateInsights {
    struct Trend: Equatable {
        var pace: Double          // min per 100 yd (the common pace band's centre)
        var recentBPM: Int
        var priorBPM: Int
        var recentSets: Int
        var priorSets: Int
        var delta: Int { recentBPM - priorBPM }
    }

    /// Heart rate at your usual pace: median bpm of sets within ±4 s/100 of the typical pace, last 28 days vs the 28 before.
    /// Needs 3+ sets in each window from swims with reliable heart rate.
    static func trend(swims: [ChartSwim], now: Date = .now) -> Trend? {
        let w = StatsInsights.windows(now: now)
        let recent = swims.filter { w.recent.contains($0.date) }.flatMap(\.setPacesWithHR)
        let prior = swims.filter { w.prior.contains($0.date) }.flatMap(\.setPacesWithHR)
        let paces = (recent + prior).map(\.pace).sorted()
        guard !paces.isEmpty else { return nil }
        let centre = paces[paces.count / 2]
        let band = (centre - 4.0 / 60)...(centre + 4.0 / 60)
        func median(_ v: [Int]) -> Int? { let s = v.sorted(); return s.isEmpty ? nil : s[s.count / 2] }
        let r = recent.filter { band.contains($0.pace) }.map(\.hr)
        let p = prior.filter { band.contains($0.pace) }.map(\.hr)
        guard r.count >= 3, p.count >= 3, let rm = median(r), let pm = median(p) else { return nil }
        return Trend(pace: centre, recentBPM: rm, priorBPM: pm, recentSets: r.count, priorSets: p.count)
    }

    static func takeaway(_ t: Trend?) -> String {
        guard let t else {
            return "Heart rate trend needs 3+ sets with a good wrist reading in each of the last two 4-week windows."
        }
        let pace = formatPace(t.pace)
        if abs(t.delta) < 2 { return "At your usual \(pace)/100 yd, heart rate is steady at \(t.recentBPM) bpm." }
        return "Same \(pace)/100 yd pace at \(abs(t.delta)) bpm \(t.delta < 0 ? "lower" : "higher") than the previous 4 weeks (\(t.recentBPM) vs \(t.priorBPM))."
    }
}
