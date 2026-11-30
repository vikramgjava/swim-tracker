import Foundation

/// Best pace for each distance (from non-stop efforts), recent against all time.
enum PaceCurve {
    struct Point: Identifiable, Equatable {
        var id: String { "\(window)-\(distance)" }
        var distance: Int
        var secondsPer100: Double
        var date: Date
        var window: String   // "Last 4 weeks" or "All time"
    }
    static let distances = [100, 500, 1000, 1760]

    static func compute(_ swims: [RecordsComparison.Swim], now: Date = .now) -> [Point] {
        let recentStart = Calendar.current.date(byAdding: .day, value: -28, to: now) ?? now
        func best(_ list: [RecordsComparison.Swim], _ d: Int, _ label: String) -> Point? {
            list.compactMap { s in BestEfforts.bestPace(sets: s.sets, over: Double(d)).map { ($0, s.date) } }
                .min { $0.0 < $1.0 }
                .map { Point(distance: d, secondsPer100: $0.0, date: $0.1, window: label) }
        }
        let recent = swims.filter { $0.date >= recentStart }
        return distances.compactMap { best(swims, $0, "All time") } + distances.compactMap { best(recent, $0, "Last 4 weeks") }
    }

    static func takeaway(_ points: [Point]) -> String {
        let all = points.filter { $0.window == "All time" }
        guard !all.isEmpty else { return "Needs Apple Watch swims with lengths; each distance needs one non-stop effort that long." }
        let recent = Dictionary(uniqueKeysWithValues: points.filter { $0.window != "All time" }.map { ($0.distance, $0.secondsPer100) })
        let close = all.filter { a in recent[a.distance].map { $0 <= a.secondsPer100 * 1.03 } ?? false }
        if let longest = all.max(by: { $0.distance < $1.distance }) {
            let note = close.isEmpty ? "" : " Last 4 weeks within 3% of your best at \(close.map { $0.distance.formatted() }.joined(separator: ", ")) yd."
            return "Best non-stop distance so far: \(longest.distance.formatted()) yd at \(formatPace(longest.secondsPer100 / 60))/100." + note
        }
        return ""
    }
}

/// Threshold pace from timed test swims: the pace you can hold for a hard 500–1,000+ yd effort.
enum ThresholdPace {
    struct Test: Equatable { var date: Date; var distance: Double; var minutes: Double }
    struct Point: Identifiable, Equatable {
        var id: Date { date }
        var date: Date
        var secondsPer100: Double
        var distance: Int
    }

    /// Test pace, nudged slower for short tests (a 500 is a few seconds per 100 faster than a sustainable threshold).
    static func estimate(_ t: Test) -> Double? {
        guard t.distance >= 300, t.minutes > 0 else { return nil }
        let pace = t.minutes * 60 / t.distance * 100
        guard pace >= BestEfforts.fastestPlausibleSecondsPer100 else { return nil }
        switch t.distance {
        case ..<500: return pace + 6
        case ..<1000: return pace + 3
        default: return pace
        }
    }

    static func series(_ tests: [Test]) -> [Point] {
        tests.sorted { $0.date < $1.date }.compactMap { t in estimate(t).map { Point(date: t.date, secondsPer100: $0, distance: Int(t.distance)) } }
    }

    /// Interval targets derived from the latest threshold: steady repeats a little slower, the long swim slower again.
    static func targets(threshold: Double) -> (steady: Double, long: Double) { (threshold + 5, threshold + 12) }

    static func takeaway(_ s: [Point]) -> String {
        guard let last = s.last else { return "Do a timed test swim (500 or 1,000 yd, steady, no stopping) to set your threshold pace." }
        var text = "Threshold \(formatPace(last.secondsPer100 / 60))/100 from your \(last.distance.formatted()) yd test on \(last.date.formatted(.dateTime.month(.abbreviated).day()))."
        if s.count >= 2 {
            let d = Int((s[s.count - 2].secondsPer100 - last.secondsPer100).rounded())
            if d != 0 { text += " \(abs(d)) s \(d > 0 ? "faster" : "slower") than the test before." }
        }
        let t = targets(threshold: last.secondsPer100)
        return text + " Steady repeats ≈ \(formatPace(t.steady / 60)), long swim ≈ \(formatPace(t.long / 60))."
    }
}

/// How much of the race distance you can hold at the pace the cut-off requires.
enum RacePaceReadiness {
    /// Seconds per 100 yd needed to make the cut-off (minutes per mile).
    static func cutoffPace(minutesPerMile: Double) -> Double { minutesPerMile * 60 / 17.6 }

    struct Result: Equatable {
        var yards: Double
        var date: Date?
        var raceYards: Double
        var cutoffSecondsPer100: Double
        var fraction: Double { raceYards > 0 ? min(yards / raceYards, 1) : 0 }
    }

    /// Longest non-stop stretch (consecutive believable lengths in one set) at or faster than the cut-off pace, or a
    /// timed test swum at that pace.
    static func compute(_ swims: [RecordsComparison.Swim], tests: [ThresholdPace.Test], minutesPerMile: Double, raceYards: Double) -> Result {
        let cutoff = cutoffPace(minutesPerMile: minutesPerMile)
        var best: (Double, Date)?
        func consider(_ y: Double, _ d: Date) { if y > (best?.0 ?? 0) { best = (y, d) } }
        for s in swims {
            let all = s.sets.flatMap { $0 }
            guard !all.isEmpty else { continue }
            let mask = BestEfforts.validMask(all)
            var offset = 0
            for set in s.sets {
                let valid = Array(mask[offset..<(offset + set.count)])
                offset += set.count
                // Longest window from each start whose average pace stays at or under the cut-off.
                for i in set.indices where valid[i] {
                    var d = 0.0, t = 0.0, j = i
                    while j < set.count, valid[j] {
                        d += set[j].distance; t += set[j].seconds
                        if t / d * 100 <= cutoff { consider(d, s.date) }
                        j += 1
                    }
                }
            }
        }
        for t in tests where t.minutes > 0 && t.minutes * 60 / t.distance * 100 <= cutoff { consider(t.distance, t.date) }
        return Result(yards: best?.0 ?? 0, date: best?.1, raceYards: raceYards, cutoffSecondsPer100: cutoff)
    }
}

/// Finds an earlier swim like this one and lines them up set by set.
enum SwimComparison {
    struct Candidate { var id: Int; var date: Date; var distance: Double; var setCount: Int; var longest: Double }

    /// Earlier swims within ±30% of the distance, most similar first (distance, number of sets, longest set).
    static func similar(to s: Candidate, among others: [Candidate], limit: Int = 5) -> [Candidate] {
        others.filter { $0.date < s.date && $0.distance > 0 && abs($0.distance - s.distance) / max(s.distance, 1) <= 0.3 }
            .map { c -> (Candidate, Double) in
                let score = abs(c.distance - s.distance) / max(s.distance, 1)
                    + Double(abs(c.setCount - s.setCount)) * 0.08
                    + abs(c.longest - s.longest) / max(s.longest, 1) * 0.5
                    + min(s.date.timeIntervalSince(c.date) / 86_400 / 365, 1) * 0.1   // prefer recent
                return (c, score)
            }
            .sorted { $0.1 < $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    struct Row: Identifiable, Equatable {
        var id: Int
        var a: SetFigures?
        var b: SetFigures?
    }
    struct SetFigures: Equatable {
        var yards: Double
        var seconds: Double
        var heartRate: Int?
        var pacePer100: Double? { yards > 0 && seconds > 0 ? seconds / yards * 100 : nil }
    }

    static func rows(_ a: [SetFigures], _ b: [SetFigures]) -> [Row] {
        (0..<max(a.count, b.count)).map { i in Row(id: i, a: a.indices.contains(i) ? a[i] : nil, b: b.indices.contains(i) ? b[i] : nil) }
    }
}

/// When swims happen: weekday × time of day, and which planned days get done.
enum SwimTiming {
    static let slots = ["Morning", "Midday", "Afternoon", "Evening"]

    static func slot(hour: Int) -> Int {
        switch hour {
        case ..<11: return 0
        case ..<15: return 1
        case ..<19: return 2
        default: return 3
        }
    }

    /// counts[weekday 1...7][slot 0...3]
    static func grid(_ dates: [Date]) -> [Int: [Int]] {
        var g: [Int: [Int]] = [:]
        for w in 1...7 { g[w] = [0, 0, 0, 0] }
        let cal = Calendar.current
        for d in dates { g[cal.component(.weekday, from: d)]![slot(hour: cal.component(.hour, from: d))] += 1 }
        return g
    }

    struct DayReliability: Equatable { var weekday: Int; var planned: Int; var done: Int; var rate: Double { planned > 0 ? Double(done) / Double(planned) : 0 } }

    static func reliability(_ workouts: [(date: Date, done: Bool)], before now: Date = .now) -> [DayReliability] {
        let cal = Calendar.current
        let past = workouts.filter { $0.date < cal.startOfDay(for: now) }
        return (1...7).map { w in
            let list = past.filter { cal.component(.weekday, from: $0.date) == w }
            return DayReliability(weekday: w, planned: list.count, done: list.filter(\.done).count)
        }
    }

    static func takeaway(grid: [Int: [Int]], reliability: [DayReliability]) -> String {
        let total = grid.values.flatMap { $0 }.reduce(0, +)
        guard total >= 5 else { return "Needs a few more swims to show your pattern." }
        var best = (weekday: 1, slot: 0, n: -1)
        for (w, row) in grid { for (i, n) in row.enumerated() where n > best.n || (n == best.n && w < best.weekday) { best = (w, i, n) } }
        var text = "Most often: \(AthleteProfile.weekdayName(best.weekday, short: false)) \(slots[best.slot].lowercased())s (\(best.n) of \(total) swims)."
        let rated = reliability.filter { $0.planned >= 3 }
        if let top = rated.max(by: { $0.rate < $1.rate }), top.rate >= 0.8 {
            text += " You rarely miss \(AthleteProfile.weekdayName(top.weekday, short: false))s (\(top.done) of \(top.planned) planned done)."
        }
        if let low = rated.min(by: { $0.rate < $1.rate }), low.rate < 0.6 {
            text += " \(AthleteProfile.weekdayName(low.weekday, short: false))s slip most (\(low.done) of \(low.planned))."
        }
        return text
    }
}
