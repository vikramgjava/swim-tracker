import Foundation

/// The plan's expected longest continuous swim over time: straight lines between the starting estimate and
/// each phase's milestone (at the phase end), ending at the goal on the goal date.
struct PlanCurve {
    var points: [(date: Date, yards: Double)]

    init(profile: AthleteProfile, phases: [PhaseSpec], startYards: Double? = nil) {
        var pts: [(Date, Double)] = [(profile.seasonStart, startYards ?? profile.currentLongestOverride ?? 0)]
        for p in phases.sorted(by: { $0.order < $1.order }) {
            if let y = milestoneYards(p.milestone) { pts.append((p.endDate, y)) }
        }
        if !pts.contains(where: { abs($0.1 - profile.goalDistance) < 1 }) {
            pts.append((profile.goalDate, profile.goalDistance))
        }
        points = pts.sorted { $0.0 < $1.0 }.map { (date: $0.0, yards: $0.1) }
    }

    /// Expected yards on a date (clamped to the first/last point).
    func value(at date: Date) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if date <= first.date { return first.yards }
        if date >= last.date { return last.yards }
        for (a, b) in zip(points, points.dropFirst()) where date >= a.date && date <= b.date {
            let span = b.date.timeIntervalSince(a.date)
            guard span > 0 else { return b.yards }
            return a.yards + (b.yards - a.yards) * date.timeIntervalSince(a.date) / span
        }
        return last.yards
    }
}

/// Live projection of the longest continuous swim from recent weeks. Recomputed every time it is shown.
struct EnduranceProjection: Equatable {
    enum Status: Equatable { case noData, ahead, onTrack, behind, goalReached }

    /// Weighted level from the best swims of the last three weeks with swims.
    var currentLevel: Double?
    /// Yards per week, from a recency-weighted fit over the last six weeks with swims. Nil if not trending up.
    var weeklyGain: Double?
    var expectedNow: Double
    var status: Status
    /// When the goal would be reached at this rate (nil if not trending up or no data).
    var projectedGoalDate: Date?
    /// Positive = ahead of the goal date, negative = behind.
    var weeksVersusGoalDate: Int?
    /// Share of future weeks budgeted for travel (`AthleteProfile.travelFraction`).
    var travelFraction: Double = 0

    var differenceFromPlan: Double? { currentLevel.map { $0 - expectedNow } }

    static let onTrackTolerance = 0.10

    /// `weeklyBests`: best continuous swim per week (week start, yards), any order.
    static func compute(weeklyBests: [(week: Date, yards: Double)], plan: PlanCurve, profile: AthleteProfile,
                        today: Date = .now) -> EnduranceProjection {
        let cal = SeasonCalendar.calendar
        let expected = plan.value(at: today)
        let recent = weeklyBests.filter { $0.yards > 0 && $0.week <= today }.sorted { $0.week > $1.week }
        guard !recent.isEmpty else {
            return EnduranceProjection(currentLevel: nil, weeklyGain: nil, expectedNow: expected, status: .noData,
                                       projectedGoalDate: nil, weeksVersusGoalDate: nil)
        }

        // Level: 50/30/20 weighting of the last three weeks with swims, so one big day doesn't dominate.
        let weights = [0.5, 0.3, 0.2]
        let top = Array(recent.prefix(3))
        let wSum = weights.prefix(top.count).reduce(0, +)
        let level = zip(top, weights).reduce(0) { $0 + $1.0.yards * $1.1 } / wSum

        // Gain: weighted least squares over up to six weeks with swims (newer weeks count more).
        var gain: Double?
        let window = Array(recent.prefix(6))
        if window.count >= 2 {
            let xs = window.map { $0.week.timeIntervalSince(window.last!.week) / (7 * 86_400) }
            let ys = window.map(\.yards)
            let ws = (0..<window.count).map { Double(window.count - $0) } // newest gets the biggest weight
            let sw = ws.reduce(0, +)
            let mx = zip(xs, ws).reduce(0) { $0 + $1.0 * $1.1 } / sw
            let my = zip(ys, ws).reduce(0) { $0 + $1.0 * $1.1 } / sw
            var num = 0.0, den = 0.0
            for i in xs.indices {
                num += ws[i] * (xs[i] - mx) * (ys[i] - my)
                den += ws[i] * (xs[i] - mx) * (xs[i] - mx)
            }
            if den > 0 {
                // Cap at 25% of the current level per week so a single jump doesn't project an absurd date.
                let slope = min(num / den, level * 0.25)
                gain = slope > 1 ? slope : nil
            }
        }

        let goal = profile.goalDistance
        var status: Status
        if level >= goal {
            status = .goalReached
        } else if expected <= 0 {
            status = .onTrack
        } else {
            let diff = (level - expected) / expected
            status = diff > onTrackTolerance ? .ahead : (diff < -onTrackTolerance ? .behind : .onTrack)
        }

        var projected: Date?
        var weeksVs: Int?
        if level >= goal {
            projected = today
            weeksVs = max(cal.dateComponents([.day], from: today, to: profile.goalDate).day ?? 0, 0) / 7
        } else if let gain {
            // Budget for expected travel: only (1 - travel share) of future weeks are swimming weeks.
            let weeksNeeded = (goal - level) / gain / (1 - profile.travelFraction)
            if weeksNeeded.isFinite, weeksNeeded < 520 {
                projected = cal.date(byAdding: .day, value: Int((weeksNeeded * 7).rounded()), to: cal.startOfDay(for: today))
                if let projected {
                    let days = cal.dateComponents([.day], from: projected, to: profile.goalDate).day ?? 0
                    weeksVs = Int((Double(days) / 7).rounded())
                }
            }
        }
        // Keep the headline and the projection consistent: a trend that reaches the goal more than two weeks
        // late can't be "ahead" or "on track".
        if let w = weeksVs, w < -2 {
            if status == .ahead { status = .onTrack } else if status == .onTrack { status = .behind }
        }
        return EnduranceProjection(currentLevel: level, weeklyGain: gain, expectedNow: expected, status: status,
                                   projectedGoalDate: projected, weeksVersusGoalDate: weeksVs,
                                   travelFraction: profile.travelFraction)
    }

    /// Yards the current trend reaches on a day: the level growing at the current gain, in the weeks not budgeted
    /// for travel, up to `cap`. The one place this is worked out, so the verdict and every chart agree. Nil without swims.
    func yards(on day: Date, from today: Date, cap: Double) -> Double? {
        guard let level = currentLevel else { return nil }
        let swimmingWeeks = Double(max(SeasonCalendar.days(from: today, to: day), 0)) / 7 * (1 - travelFraction)
        return min(level + (weeklyGain ?? 0) * swimmingWeeks, max(cap, level))
    }

    /// The trend as a line from today to `end`, one point a week. Empty without swims or once `end` has passed.
    func adaptiveLine(from today: Date, to end: Date, goal: Double) -> [(date: Date, yards: Double)] {
        guard currentLevel != nil, today < end else { return [] }
        var days: [Date] = []
        var d = today
        while d < end {
            days.append(d)
            d = SeasonCalendar.calendar.date(byAdding: .day, value: 7, to: d) ?? end
        }
        return (days + [end]).compactMap { day in yards(on: day, from: today, cap: goal).map { (date: day, yards: $0) } }
    }

    /// The trend in one sentence, for the coach's inputs. It is not a verdict: screens show `RaceDayCheck.sentence`.
    func summary(goal: Double) -> String {
        let goalText = "\(Int(goal).formatted()) yd"
        switch status {
        case .noData:
            return "Log a swim to see your projection."
        case .goalReached:
            return "You've already swum \(goalText) continuous."
        default:
            guard let projectedGoalDate, let weeks = weeksVersusGoalDate else {
                return "Not trending up yet. A few steady weeks will set a projection."
            }
            let when = projectedGoalDate.formatted(.dateTime.month(.abbreviated).day().year())
            if weeks > 0 { return "At this rate you reach \(goalText) around \(when), \(weeks) week\(weeks == 1 ? "" : "s") ahead of your goal date." }
            if weeks < 0 { return "At this rate you reach \(goalText) around \(when), \(-weeks) week\(weeks == -1 ? "" : "s") after your goal date." }
            return "At this rate you reach \(goalText) right around your goal date (\(when))."
        }
    }
}

/// A trend tile: latest value, change against the previous four weeks, and a short history for a sparkline.
struct TrendTile: Equatable {
    var current: Double?
    var previousAverage: Double?
    var history: [Double]

    var delta: Double? {
        guard let current, let previousAverage else { return nil }
        return current - previousAverage
    }

    /// `weekly` is oldest first; the last element is the current (or latest) week.
    static func make(weekly: [Double?]) -> TrendTile {
        let values = weekly.compactMap { $0 }
        guard let index = weekly.lastIndex(where: { $0 != nil }), let last = weekly[index] else {
            return TrendTile(current: nil, previousAverage: nil, history: [])
        }
        let prior = weekly[..<index].suffix(4).compactMap { $0 }
        let avg = prior.isEmpty ? nil : prior.reduce(0, +) / Double(prior.count)
        return TrendTile(current: last, previousAverage: avg, history: Array(values.suffix(12)))
    }
}

struct PersonalRecord: Identifiable, Equatable {
    var id: String { title }
    var title: String
    var value: String
    var date: Date
}

enum PersonalRecords {
    struct Swim {
        var date: Date
        var distance: Double
        var minutes: Double
        var longest: Double
        var setPaces: [(distance: Double, seconds: Double)] // continuous sets
        var laps: [[BestEfforts.Lap]]? = nil              // lengths per set, when the Watch recorded them
    }

    static func compute(swims: [Swim], weeks: [WeekRecord]) -> [PersonalRecord] {
        var out: [PersonalRecord] = []
        if let best = swims.max(by: { $0.longest < $1.longest }), best.longest > 0 {
            out.append(PersonalRecord(title: "Longest continuous", value: "\(Int(best.longest).formatted()) yd", date: best.date))
        }
        func fastest(over distance: Double, label: String) {
            var bestPace: (pace: Double, date: Date)?
            for s in swims {
                let sets = s.laps ?? s.setPaces.map { [BestEfforts.Lap(distance: $0.distance, seconds: $0.seconds)] }
                if let pace = BestEfforts.bestPace(sets: sets, over: distance), bestPace == nil || pace < bestPace!.pace {
                    bestPace = (pace, s.date)
                }
            }
            if let bestPace {
                out.append(PersonalRecord(title: label, value: formatPace(bestPace.pace / 60) + " /100yd", date: bestPace.date))
            }
        }
        fastest(over: 100, label: "Fastest 100 pace")
        fastest(over: 1000, label: "Fastest 1,000 pace")
        if let week = weeks.max(by: { $0.totalDistance < $1.totalDistance }), week.totalDistance > 0 {
            out.append(PersonalRecord(title: "Biggest week", value: "\(Int(week.totalDistance).formatted()) yd", date: week.weekStart))
        }
        return out
    }
}

/// Everything the Dashboard, Statistics and the coach need about progress, computed once from the same inputs.
struct ProgressSnapshot {
    var metrics: TrainingMetrics
    var plan: PlanCurve
    var projection: EnduranceProjection
    var weeklyBests: [(week: Date, yards: Double)]

    /// Best continuous swim per week. Swims on trip days (hotel-pool maintenance) don't count: they aren't the level.
    static func weeklyBests(_ sessions: [SessionPoint], since start: Date, profile: AthleteProfile? = nil) -> [(week: Date, yards: Double)] {
        Dictionary(grouping: sessions.filter { s in
            s.date >= start && !(profile?.trip(on: s.date)?.mode.interruptsTraining ?? false)
        }) { SeasonCalendar.weekStart(for: $0.date) }
            .map { (week: $0.key, yards: $0.value.map(\.longestContinuous).max() ?? 0) }
            .sorted { $0.week < $1.week }
    }

    static func make(sessions: [SessionPoint], workouts: [WorkoutPoint], profile: AthleteProfile, phases: [PhaseSpec],
                     today: Date = .now) -> ProgressSnapshot {
        let metrics = TrainingMetrics.compute(sessions: sessions, workouts: workouts, profile: profile, today: today)
        let plan = PlanCurve(profile: profile, phases: phases)
        let bests = weeklyBests(sessions, since: profile.seasonStart, profile: profile)
        let projection = EnduranceProjection.compute(weeklyBests: bests, plan: plan, profile: profile, today: today)
        return ProgressSnapshot(metrics: metrics, plan: plan, projection: projection, weeklyBests: bests)
    }
}
