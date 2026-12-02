import Foundation

/// Finds swims whose numbers can't be right, so records and pace statistics don't use them.
enum DataQuality {
    /// What one swim looks like, for comparing with the swims around it.
    struct SwimShape: Equatable {
        var key: String
        var date: Date
        /// Median recorded length in yards (nil without Apple Watch lengths).
        var medianLapYards: Double?
        /// Median seconds per 100 yd of its lengths (or the whole swim, rests included, scaled to swimming).
        var typicalPace: Double?
        var isTimeTrial = false
    }

    struct PoolSuspect: Equatable, Identifiable {
        var id: String { key }
        var key: String
        var date: Date
        /// Multiply recorded distances by this to correct them (0.5 = recorded at double length).
        var factor: Double
        var recordedLapYards: Double
        var pace: Double
        var usualPace: Double

        /// e.g. "recorded as 50 m lengths, probably 25 m".
        var lengthText: String {
            func name(_ yd: Double) -> String {
                let m = yd / 1.09361
                if abs(m - 50) < 3 { return "50 m" }
                if abs(m - 25) < 2 { return "25 m" }
                if abs(yd - 25) < 2 { return "25 yd" }
                if abs(yd - 50) < 3 { return "50 yd" }
                return "\(Int(yd.rounded())) yd"
            }
            return "recorded as \(name(recordedLapYards)) lengths, probably \(name(recordedLapYards * factor))"
        }
    }

    private static func median(_ v: [Double]) -> Double? {
        let s = v.sorted()
        guard !s.isEmpty else { return nil }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// The athlete's usual pace around a date: median of the other swims within ±8 weeks (all swims if fewer than 3).
    static func usualPace(around date: Date, excluding key: String, in swims: [SwimShape]) -> Double? {
        let others = swims.filter { $0.key != key && $0.typicalPace != nil }
        let near = others.filter { abs($0.date.timeIntervalSince(date)) <= 56 * 86_400 }
        let pool = near.count >= 3 ? near : others
        guard pool.count >= 3 else { return nil }
        return median(pool.compactMap(\.typicalPace))
    }

    /// Swims recorded with the wrong pool length on the Watch: every length is about double (or half) the real one,
    /// so the whole swim looks about twice as fast (or slow) as the swims around it, and nothing is an outlier inside it.
    static func poolLengthSuspects(_ swims: [SwimShape], verified: Set<String> = []) -> [PoolSuspect] {
        swims.compactMap { s in
            guard !verified.contains(s.key), let pace = s.typicalPace, let lap = s.medianLapYards,
                  let usual = usualPace(around: s.date, excluding: s.key, in: swims) else { return nil }
            let ratio = pace / usual
            // About half (0.4–0.65) or double (1.6–2.5) the usual pace is the signature of a 2× length error.
            if (0.4...0.65).contains(ratio) { return PoolSuspect(key: s.key, date: s.date, factor: 0.5, recordedLapYards: lap, pace: pace, usualPace: usual) }
            if (1.6...2.5).contains(ratio) { return PoolSuspect(key: s.key, date: s.date, factor: 2, recordedLapYards: lap, pace: pace, usualPace: usual) }
            return nil
        }
    }

    /// A record candidate more than 25% faster than the athlete's usual pace in the surrounding 8 weeks is not believed,
    /// unless the swim was a marked timed test.
    static func isBelievable(pace: Double, swim: SwimShape, among swims: [SwimShape]) -> Bool {
        if swim.isTimeTrial { return pace >= BestEfforts.fastestPlausibleSecondsPer100 }
        guard let usual = usualPace(around: swim.date, excluding: swim.key, in: swims) else { return true }
        return pace >= usual * 0.75
    }
}

/// Swims the athlete excluded from records and pace statistics ("This looks wrong"), and suspects they said are fine.
enum RecordExclusions {
    private static let excludedKey = "recordExclusions"      // [key: label]
    private static let verifiedKey = "recordVerifiedSwims"    // [key]

    static func excluded(_ d: UserDefaults = .standard) -> [String: String] {
        d.dictionary(forKey: excludedKey) as? [String: String] ?? [:]
    }

    static func exclude(_ key: String, label: String, _ d: UserDefaults = .standard) {
        var e = excluded(d); e[key] = label; d.set(e, forKey: excludedKey)
    }

    static func restore(_ key: String, _ d: UserDefaults = .standard) {
        var e = excluded(d); e[key] = nil; d.set(e, forKey: excludedKey)
    }

    static func verified(_ d: UserDefaults = .standard) -> Set<String> {
        Set(d.stringArray(forKey: verifiedKey) ?? [])
    }

    static func markVerified(_ key: String, _ d: UserDefaults = .standard) {
        d.set(Array(verified(d).union([key])), forKey: verifiedKey)
    }
}

extension DataQuality.SwimShape {
    @MainActor
    init(_ s: SwimSession) {
        let laps = (s.detailedData?.sets ?? []).flatMap(\.laps).filter { $0.distance > 0 && $0.duration > 0 }
        let lapPaces = laps.map { $0.duration / $0.distance * 100 }
        let whole: Double? = s.distance > 0 && s.duration > 0 ? s.duration * 60 / s.distance * 100 * 0.85 : nil
        self.init(key: s.recordKey, date: s.date,
                  medianLapYards: laps.isEmpty ? nil : laps.map(\.distance).sorted()[laps.count / 2],
                  typicalPace: lapPaces.isEmpty ? whole : lapPaces.sorted()[lapPaces.count / 2],
                  isTimeTrial: s.isTimeTrial == true)
    }
}

/// What records and pace statistics leave out: the athlete's own exclusions plus unconfirmed pool-length suspects.
@MainActor
enum PaceFilter {
    static func excludedKeys(_ sessions: [SwimSession]) -> Set<String> {
        let shapes = sessions.filter { $0.poolFixFactor == nil }.map(DataQuality.SwimShape.init)
        let suspects = DataQuality.poolLengthSuspects(shapes, verified: RecordExclusions.verified()).map(\.key)
        return Set(RecordExclusions.excluded().keys).union(suspects)
    }

    static func suspects(_ sessions: [SwimSession]) -> [DataQuality.PoolSuspect] {
        DataQuality.poolLengthSuspects(sessions.filter { $0.poolFixFactor == nil }.map(DataQuality.SwimShape.init),
                                       verified: RecordExclusions.verified())
    }
}

extension SwimSession {
    /// Rescales this swim's stored distances (not Apple Health) by `factor`, e.g. 0.5 when the Watch was set to 50 m
    /// in a 25 m pool. Reversible with `undoPoolFix()`.
    func applyPoolFix(factor: Double) {
        guard poolFixFactor == nil, factor > 0 else { return }
        originalDistance = distance
        originalDetailedDataJSON = detailedDataJSON
        distance = (distance * factor).rounded()
        if var d = detailedData {
            d.totalDistance *= factor
            d.longestContinuousDistance = d.longestContinuousDistance.map { $0 * factor }
            d.averagePace = d.averagePace.map { $0 / factor }
            d.sets = d.sets.map { set in
                var s = set
                s.totalDistance *= factor
                s.averagePace = s.averagePace.map { $0 / factor }
                s.laps = s.laps.map { lap in
                    var l = lap
                    l.distance *= factor
                    l.pace = l.pace.map { $0 / factor }
                    return l
                }
                return s
            }
            detailedData = d
        }
        poolFixFactor = factor
    }

    func undoPoolFix() {
        guard poolFixFactor != nil else { return }
        if let d = originalDistance { distance = d }
        detailedDataJSON = originalDetailedDataJSON
        originalDistance = nil
        originalDetailedDataJSON = nil
        poolFixFactor = nil
    }
}
