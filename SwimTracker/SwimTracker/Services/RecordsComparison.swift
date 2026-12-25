import Foundation

/// Robust best paces from lap data, guarding against lap-detection artefacts.
enum BestEfforts {
    struct Lap: Equatable {
        var distance: Double
        var seconds: Double
        /// Measured rest at the wall before this length, inside a set (0 when unknown).
        var gapBefore: Double = 0
    }

    /// Fastest believable pace for 100 yd (60 s/100 yd); anything faster is treated as a glitch.
    static let fastestPlausibleSecondsPer100: Double = 60

    /// Marks lengths that are not believable: too short in time, a different length from the rest of the swim
    /// (a metres/yards mix or a missed turn), or far faster than the swim's typical length.
    static func validMask(_ laps: [Lap]) -> [Bool] {
        let paces = laps.map { $0.distance > 0 ? $0.seconds / $0.distance * 100 : 0 }
        let checkRelative = laps.count >= 4
        let medianDistance = laps.map(\.distance).sorted()[safe: laps.count / 2] ?? 0
        let medianPace = paces.sorted()[safe: paces.count / 2] ?? 0
        return laps.indices.map { i in
            let l = laps[i]
            guard l.distance > 0, l.seconds > 0, paces[i] >= fastestPlausibleSecondsPer100 else { return false }
            if l.distance <= 60 && l.seconds < 8 { return false }
            if checkRelative {
                if medianDistance > 0, abs(l.distance - medianDistance) / medianDistance > 0.1 { return false }
                if medianPace > 0, paces[i] < medianPace * 0.7 { return false }
            }
            return true
        }
    }

    /// Fastest seconds per 100 yd over at least `distance`, from consecutive valid lengths inside one continuous set.
    /// `restScale` stretches swimming time for swims whose short wall rests weren't measured (1 = none).
    static func bestPace(sets: [[Lap]], over distance: Double, restScale: Double = 1) -> Double? {
        let all = sets.flatMap { $0 }
        guard !all.isEmpty else { return nil }
        let mask = validMask(all)
        var best: Double?
        var offset = 0
        for set in sets {
            let valid = Array(mask[offset..<(offset + set.count)])
            offset += set.count
            var i = 0
            while i < set.count {
                var d = 0.0, s = 0.0, j = i
                while j < set.count, valid[j], d < distance {
                    d += set[j].distance; s += set[j].seconds + (j > i ? set[j].gapBefore : 0); j += 1
                }
                if d >= distance * 0.999, s > 0 {
                    let pace = s * restScale / d * 100
                    if best == nil || pace < best! { best = pace }
                }
                i += 1
            }
        }
        return best
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Personal records and totals compared across three windows: last 4 weeks, this season, all time.
struct RecordsComparison {
    enum Window: Int, CaseIterable, Identifiable {
        case fourWeeks, season, allTime
        var id: Int { rawValue }
        var title: String { ["4 weeks", "Season", "All time"][rawValue] }
    }

    struct Cell: Equatable {
        var value: Double?
        var text: String
        var date: Date?
        /// e.g. "Best ever" or "92% of best"; nil when not worth saying.
        var marker: String?
        var isBest: Bool = false
        var swimKey: String? = nil
    }

    struct Row: Identifiable, Equatable {
        var id: String { title }
        var title: String
        var cells: [Cell]   // one per Window
    }

    var records: [Row]
    var totals: [Row]

    struct Swim {
        var date: Date
        var distance: Double
        var minutes: Double
        var longest: Double
        var sets: [[BestEfforts.Lap]]
        var key: String = ""
        var isTimeTrial = false
        /// > 1 when the workout took longer than its lengths and set rests add up to (short wall rests not recorded).
        var restScale: Double = 1
        var shape: DataQuality.SwimShape? = nil
        /// Yards of the workout planned for this swim, for the kept-week rule.
        var plannedYards: Double? = nil
        /// See `LongSwim.marks`.
        var isLongSwim: Bool? = nil
    }

    /// The swims behind a value, for "open the swim" and "this looks wrong".
    func source(_ row: Row, _ window: Window) -> String? { row.cells[window.rawValue].swimKey }

    static func compute(swims allSwims: [Swim], profile: AthleteProfile, excluded: Set<String> = [], now: Date = .now) -> RecordsComparison {
        let swims = allSwims.filter { !excluded.contains($0.key) }
        let shapes = allSwims.compactMap(\.shape).filter { !excluded.contains($0.key) }
        let starts: [Date?] = [StatsRange.fourWeeks.start(profile: profile, earliest: nil, now: now), profile.seasonStart, nil]
        let windows = starts.map { s in swims.filter { s == nil || $0.date >= s! } }

        func row(_ title: String, lowerIsBetter: Bool, hint: String, format: (Double) -> String,
                 _ best: ([Swim]) -> (Double, Date, String?)?) -> Row {
            let values = windows.map(best)
            let allTime = values[2]?.0
            let cells: [Cell] = values.enumerated().map { i, v in
                guard let v else { return Cell(value: nil, text: "–", date: nil, marker: hint) }
                var marker: String?
                var isBest = false
                if i < 2, let allTime {
                    let ratio = lowerIsBetter ? allTime / v.0 : v.0 / allTime
                    if ratio >= 0.999 { marker = "Best ever"; isBest = true }
                    else if ratio >= 0.85 { marker = "\(Int((ratio * 100).rounded(.down)))% of best" }
                }
                return Cell(value: v.0, text: format(v.0), date: v.1, marker: marker, isBest: isBest, swimKey: v.2)
            }
            return Row(title: title, cells: cells)
        }

        // A best pace must also be believable against the athlete's usual pace in the surrounding 8 weeks.
        func believable(_ pace: Double, _ s: Swim) -> Bool {
            guard let shape = s.shape else { return true }
            return DataQuality.isBelievable(pace: pace, swim: shape, among: shapes)
        }
        func fastest(_ distance: Double) -> ([Swim]) -> (Double, Date, String?)? {
            { list in
                list.compactMap { s -> (Double, Date, String?)? in
                    guard let p = BestEfforts.bestPace(sets: s.sets, over: distance, restScale: s.restScale), believable(p, s) else { return nil }
                    return (p, s.date, s.key)
                }
                .min { $0.0 < $1.0 }
            }
        }
        let paceFormat: (Double) -> String = { formatPace($0 / 60) }

        var records: [Row] = [
            row("Longest continuous", lowerIsBetter: false, hint: "No swims", format: { "\(Int($0).formatted()) yd" }) { list in
                list.filter { $0.longest > 0 }.max { $0.longest < $1.longest }.map { ($0.longest, $0.date, $0.key) }
            },
            row("Fastest 100", lowerIsBetter: true, hint: "Needs Watch laps", format: paceFormat, fastest(100)),
            row("Fastest 500", lowerIsBetter: true, hint: "None non-stop", format: paceFormat, fastest(500)),
            row("Fastest 1,000", lowerIsBetter: true, hint: "None non-stop", format: paceFormat, fastest(1000)),
        ]
        records.append(row("Biggest swim", lowerIsBetter: false, hint: "No swims", format: { "\(Int($0).formatted()) yd" }) { list in
            list.max { $0.distance < $1.distance }.map { ($0.distance, $0.date, $0.key) }
        })
        records.append(row("Best swim pace", lowerIsBetter: true, hint: "No 500+ swim", format: paceFormat) { list in
            list.filter { $0.distance >= 500 && $0.minutes > 0 }
                .map { ($0.minutes * 60 / $0.distance * 100, $0.date, Optional($0.key), $0) }
                .filter { $0.0 >= BestEfforts.fastestPlausibleSecondsPer100 && believable($0.0 * 0.85, $0.3) }
                .min { $0.0 < $1.0 }
                .map { ($0.0, $0.1, $0.2) }
        })
        records.append(row("Biggest week", lowerIsBetter: false, hint: "No swims", format: { "\(Int($0).formatted()) yd" }) { list in
            Dictionary(grouping: list) { SeasonCalendar.weekStart(for: $0.date) }
                .map { ($0.value.reduce(0) { $0 + $1.distance }, $0.key, String?.none) }
                .max { $0.0 < $1.0 }
        })

        func total(_ title: String, _ format: @escaping (Double) -> String, _ f: @escaping ([Swim]) -> Double) -> Row {
            Row(title: title, cells: windows.map { list in
                let v = f(list)
                return Cell(value: v, text: format(v), date: nil, marker: nil)
            })
        }
        let kept: ([Swim]) -> Double = { list in
            Double(Dictionary(grouping: list) { SeasonCalendar.weekStart(for: $0.date) }.values.filter { week in
                let counting = week.filter { SwimCount.counts(minutes: $0.minutes, yards: $0.distance, plannedYards: $0.plannedYards, profile: profile) }.count
                return SwimCount.weekIsKept(countingSwims: counting, longMarks: week.map(\.isLongSwim), profile: profile)
            }.count)
        }
        let totals = [
            total("Swims", { "\(Int($0))" }) { Double($0.count) },
            total("Yards", { "\(Int($0).formatted())" }) { $0.reduce(0) { $0 + $1.distance } },
            total("Hours", { String(format: "%.1f", $0) }) { $0.reduce(0) { $0 + $1.minutes } / 60 },
            total("Weeks kept", { "\(Int($0))" }, kept),
            total("Average swim", { "\(Int($0).formatted()) yd" }) { $0.isEmpty ? 0 : $0.reduce(0) { $0 + $1.distance } / Double($0.count) },
            Row(title: "Average pace", cells: windows.map { list in
                let yd = list.reduce(0) { $0 + $1.distance }, mins = list.reduce(0) { $0 + $1.minutes }
                guard yd > 0, mins > 0 else { return Cell(value: nil, text: "–", date: nil, marker: nil) }
                let secs = mins * 60 / yd * 100
                return Cell(value: secs, text: formatPace(secs / 60), date: nil, marker: nil)
            }),
        ]
        return RecordsComparison(records: records, totals: totals)
    }
}

extension RecordsComparison.Swim {
    @MainActor
    init(_ s: SwimSession) {
        let detail = s.detailedData
        let sets: [[BestEfforts.Lap]] = (detail?.sets ?? []).map { set in
            guard !set.laps.isEmpty else { return [BestEfforts.Lap(distance: set.totalDistance, seconds: set.totalDuration)] }
            return set.laps.enumerated().map { i, lap in
                var gap = 0.0
                if i > 0, let start = lap.startOffset, let prevStart = set.laps[i - 1].startOffset {
                    gap = max(start - prevStart - set.laps[i - 1].duration, 0)
                }
                return BestEfforts.Lap(distance: lap.distance, seconds: lap.duration, gapBefore: gap)
            }
        }
        // Short wall rests weren't recorded before lap start times were stored: estimate them from the workout length.
        var scale = 1.0
        let lapsHaveStarts = detail?.sets.flatMap(\.laps).contains { $0.startOffset != nil } ?? false
        if let detail, !lapsHaveStarts, !detail.sets.flatMap(\.laps).isEmpty {
            let swimming = detail.sets.reduce(0) { $0 + $1.totalDuration }
            let rests = detail.sets.dropLast().reduce(0) { $0 + $1.restAfter }
            let hidden = s.duration * 60 - swimming - rests
            if swimming > 0, hidden > swimming * 0.1 { scale = min(1 + hidden / swimming, 1.5) }
        }
        self.init(date: s.date, distance: s.distance, minutes: s.duration, longest: s.longestContinuousDistance, sets: sets,
                  key: s.recordKey, isTimeTrial: s.isTimeTrial == true, restScale: scale, shape: DataQuality.SwimShape(s))
    }
}
