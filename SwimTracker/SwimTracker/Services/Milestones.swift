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

    /// Best mile-equivalent minutes from timed tests and long continuous swims with time.
    static func bestMileMinutes(_ swims: [MilestoneSwim]) -> Double? {
        swims.compactMap { s -> Double? in
            if s.isTimeTrial, s.distance >= 500, s.minutes > 0 { return s.minutes / s.distance * 1760 * (s.distance >= 1760 ? 1 : 1.06) }
            if let m = s.longestMinutes, s.longest >= 1000 { return m / s.longest * 1760 * (s.longest >= 1760 ? 1 : 1.06) }
            return nil
        }.min()
    }

    static func items(swims: [MilestoneSwim], profile: AthleteProfile, phases: [PhaseSpec], today: Date = .now) -> [ReadinessItem] {
        let race = profile.eventDistanceYards
        let longest = swims.map(\.longest).max() ?? 0
        let cutoff = profile.qualifyingMinutesPerMile
        let bestMile = bestMileMinutes(swims)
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

// MARK: - Will I be ready on the day?

/// The Dashboard's "On Track?" answer: one verdict from distance, consistency, pace and open water.
/// Counts this season's swims only, so an old best doesn't hide where training is now.
struct RaceDayCheck: Equatable {
    enum Verdict: Equatable {
        case tooEarly, onTrack, atRisk, eventPassed

        /// The words every screen and the coach use for this verdict.
        var label: String {
            switch self {
            case .tooEarly: return "Too early to tell"
            case .onTrack: return "On track"
            case .atRisk: return "At risk"
            case .eventPassed: return "Event done"
            }
        }
    }
    enum RowState: Equatable { case good, attention, pending }

    struct Row: Identifiable, Equatable {
        enum Kind: String { case distance, consistency, pace, openWater }
        var id: String { kind.rawValue }
        var kind: Kind
        var title: String
        var value: String
        var detail: String
        var state: RowState
        /// 0...1, for rows with a bar.
        var progress: Double?
    }

    var verdict: Verdict
    var headline: String
    var detail: String
    var rows: [Row]
    /// Yards the current trend reaches by the event, with expected travel budgeted.
    var projectedYards: Double?
    /// The trend that charts may draw and date; nil while it is too early to tell and once the event has passed.
    var drawableProjection: EnduranceProjection?

    /// The headline for screens that don't show the verdict's label: it says so when it is too early.
    var standaloneHeadline: String { verdict == .tooEarly ? "\(verdict.label). \(headline)" : headline }

    /// The whole answer in words, for every screen that shows it as text.
    var sentence: String { "\(standaloneHeadline) \(detail)" }

    /// Kept weeks needed before the trend is worth a verdict.
    static let keptWeeksNeeded = 4
    /// After this many weeks the lack of kept weeks is itself the answer, not a reason to wait.
    static let longestWait = 8
    /// Of the last four weeks, how many must be kept.
    static let recentWeeks = 4
    static let recentKeptNeeded = 3

    static func make(swims allSwims: [MilestoneSwim], snapshot: ProgressSnapshot, profile: AthleteProfile, phases: [PhaseSpec],
                     today: Date = .now) -> RaceDayCheck {
        let swims = allSwims.filter { $0.date >= profile.seasonStart }
        let metrics = snapshot.metrics
        let projection = snapshot.projection
        let race = profile.eventDistanceYards
        let daysToEvent = SeasonCalendar.days(from: today, to: profile.eventDate)

        // Weeks that count: complete ones (declared travel is skipped unless it was kept), plus this week once kept.
        let current = metrics.currentWeek
        var weeks = metrics.seasonWeeks.filter { $0.weekNumber != current?.weekNumber && ($0.kept || !$0.isTravel) }
        let tooEarly = metrics.keptWeeksTotal < keptWeeksNeeded && weeks.count < longestWait
        if let current, current.kept { weeks.append(current) }
        let recentKept = weeks.suffix(recentWeeks).filter(\.kept).count

        // Distance on the day at the current trend.
        let projected = projection.yards(on: profile.eventDate, from: today, cap: profile.projectionCap)
        let distanceShort = (projected ?? 0) < race
        let consistencyLow = recentKept < recentKeptNeeded

        let pace = paceRow(swims, profile: profile, phases: phases, today: today)
        let openWater = openWaterRow(swims, phases: phases, today: today)
        let rows = [
            distanceRow(projection, race: race, tooEarly: tooEarly, short: distanceShort),
            consistencyRow(metrics, profile: profile, tooEarly: tooEarly, recentKept: recentKept, today: today),
            pace,
            openWater
        ]

        func result(_ v: Verdict, _ headline: String, _ detail: String) -> RaceDayCheck {
            RaceDayCheck(verdict: v, headline: headline, detail: detail, rows: rows, projectedYards: projected,
                         drawableProjection: v == .onTrack || v == .atRisk ? projection : nil)
        }
        if daysToEvent < 0 {
            return result(.eventPassed, "Your event has passed.", "Set the next event date in Settings.")
        }
        if tooEarly {
            return result(.tooEarly, "No verdict before \(keptWeeksNeeded) kept weeks.",
                          earliestVerdictText(metrics: metrics, profile: profile, today: today))
        }
        guard let level = projection.currentLevel, let projected else {
            return result(.atRisk, "No swims to judge from yet.", "Log a swim to start the projection.")
        }
        if distanceShort {
            return result(.atRisk, consistencyLow ? "Missed weeks are costing you." : "Your distance is growing too slowly.",
                          "You would reach \(yards(projected)) of \(yards(race)) yd by race day.")
        }
        if consistencyLow {
            return result(.atRisk, "Missed weeks are the risk now.", "The distance is there if you keep swimming every week.")
        }
        if pace.state == .attention {
            return result(.atRisk, pace.value == notTested ? "Your pace is still untested." : "You are slower than the cut-off.", pace.detail)
        }
        if openWater.state == .attention {
            return result(.atRisk, "Open water practice is overdue.", openWater.detail)
        }
        if level >= profile.goalDistance {
            return result(.onTrack, "You have the distance.", "Now it is about pace, open water and staying healthy.")
        }
        if let date = projection.projectedGoalDate, SeasonCalendar.days(from: date, to: profile.eventDate) >= 0 {
            let days = SeasonCalendar.days(from: date, to: profile.eventDate)
            return result(.onTrack, "You reach \(yards(profile.goalDistance)) yd by \(day(date)).",
                          days == 0 ? "That is the day of the event." : "That is \(days) day\(days == 1 ? "" : "s") before the event.")
        }
        return result(.onTrack, "You reach \(yards(projected)) yd by race day.",
                      "Enough for the \(yards(race)) yd crossing, short of your \(yards(profile.goalDistance)) yd goal.")
    }

    // MARK: Rows

    private static let notTested = "Not tested"

    private static func distanceRow(_ p: EnduranceProjection, race: Double, tooEarly: Bool, short: Bool) -> Row {
        guard let level = p.currentLevel else {
            return Row(kind: .distance, title: "Distance", value: "No swims yet",
                       detail: "Plan expects about \(yards(p.expectedNow)) yd nonstop this week.", state: tooEarly ? .pending : .attention, progress: 0)
        }
        let lead: String
        let state: RowState
        if tooEarly {
            let diff = Int(level) - Int(p.expectedNow)
            lead = diff == 0 ? "Right on plan." : "\(abs(diff).formatted()) yd \(diff > 0 ? "ahead of" : "behind") plan."
            state = level >= p.expectedNow * (1 - EnduranceProjection.onTrackTolerance) ? .good : .attention
        } else {
            lead = p.weeklyGain.map { "Gaining \(Int($0.rounded())) yd a week." } ?? "Not trending up."
            state = short ? .attention : .good
        }
        return Row(kind: .distance, title: "Distance", value: "\(yards(level)) yd", detail: "\(lead) Crossing is \(yards(race)) yd.", state: state,
                   progress: race > 0 ? min(level / race, 1) : nil)
    }

    private static func consistencyRow(_ m: TrainingMetrics, profile: AthleteProfile, tooEarly: Bool, recentKept: Int, today: Date) -> Row {
        let kept = tooEarly ? m.keptWeeksTotal : recentKept
        let total = tooEarly ? keptWeeksNeeded : recentWeeks
        let state: RowState = tooEarly ? .pending : (recentKept >= recentKeptNeeded ? .good : .attention)
        let detail: String
        if !profile.hasStarted(today) {
            detail = "Training starts \(day(profile.trainingStartDate))."
        } else if state == .good, !(m.currentWeek?.kept ?? false) {
            detail = "\(m.keptWeeksTotal) kept this season."
        } else {
            detail = keepWeekText(m.currentWeek, profile: profile)
        }
        return Row(kind: .consistency, title: "Consistency", value: "\(kept) of \(total) weeks", detail: detail, state: state,
                   progress: Double(kept) / Double(total))
    }

    /// What keeps this week, from the athlete's own minimum. The card and the coach's "Fresh start." share it.
    static func keepWeekText(_ week: WeekRecord?, profile: AthleteProfile) -> String {
        if week?.kept ?? false { return "This week is kept." }
        let n = swimsToKeep(week, profile: profile)
        if week?.longSwimDone == false {
            return n == 1 ? "The longer swim keeps this week." : "\(n) more swims keep this week, one of them the longer swim."
        }
        return "\(n) more swim\(n == 1 ? " keeps" : "s keep") this week."
    }

    /// Swims still needed to keep this week; 0 once it is kept. A missing longer swim always needs one more.
    private static func swimsToKeep(_ week: WeekRecord?, profile: AthleteProfile) -> Int {
        if week?.kept ?? false { return 0 }
        return max(profile.minimumWeekSwims - (week?.qualifyingSwims ?? 0), 1)
    }

    private static func paceRow(_ swims: [MilestoneSwim], profile: AthleteProfile, phases: [PhaseSpec], today: Date) -> Row {
        let cutoff = profile.qualifyingMinutesPerMile
        guard let mile = RaceReadiness.bestMileMinutes(swims) else {
            // Fine to leave until the open water phase; after that it is a gap.
            let overdue = phases.first { $0.kind == .openWater }.map { today >= $0.startDate } ?? false
            return Row(kind: .pace, title: "Pace", value: notTested,
                       detail: "Time a 1,000 yd swim. Cut-off is \(Int(cutoff)) min a mile.", state: overdue ? .attention : .pending)
        }
        let under = mile <= cutoff
        return Row(kind: .pace, title: "Pace", value: "\(formatMinutes(mile)) a mile",
                   detail: "\(formatMinutes(abs(cutoff - mile))) \(under ? "under" : "over") the \(Int(cutoff)) min cut-off.",
                   state: under ? .good : .attention)
    }

    private static func openWaterRow(_ swims: [MilestoneSwim], phases: [PhaseSpec], today: Date) -> Row {
        let open = swims.filter(\.isOpenWater)
        let cold = open.filter { ($0.waterTempF ?? 99) <= RaceReadiness.coldThresholdF }.count
        let target = RaceReadiness.openWaterTarget, coldTarget = RaceReadiness.coldTarget
        let title = "Open and cold water"
        if open.count >= target && cold >= coldTarget {
            return Row(kind: .openWater, title: title, value: "\(open.count) swims", detail: "\(cold) of them in cold water.", state: .good)
        }
        let value = open.count >= target ? "\(cold) of \(coldTarget) cold" : "\(open.count) of \(target) swims"
        // The first swim belongs to the build phase, the full count to the end of the open water phase.
        let start = phases.first { $0.kind == .build }?.startDate
        let firstDue = phases.first { $0.kind == .openWater }?.startDate
        let allDue = phases.first { $0.kind == .taper }?.startDate
        let overdue = (open.isEmpty && (firstDue.map { today >= $0 } ?? false)) || (allDue.map { today >= $0 } ?? false)
        let detail: String
        if let start, today < start {
            let month = start.formatted(.dateTime.month(.wide))
            detail = SeasonCalendar.days(from: today, to: start) <= 35 ? "Next up. Book a group swim for \(month)." : "Not due yet. Starts in \(month)."
        } else {
            detail = "\(cold) of \(coldTarget) at \(Int(RaceReadiness.coldThresholdF))°F or below. Always with a group."
        }
        return Row(kind: .openWater, title: title, value: value, detail: detail, state: overdue ? .attention : .pending)
    }

    // MARK: Text

    /// The Saturday that completes the last kept week needed, if every week from now is kept.
    private static func earliestVerdictText(metrics: TrainingMetrics, profile: AthleteProfile, today: Date) -> String {
        guard profile.hasStarted(today) else { return "Training starts \(day(profile.trainingStartDate))." }
        let week = SeasonCalendar.weekStart(for: today)
        let swimsLeft = swimsToKeep(metrics.currentWeek, profile: profile)
        let daysLeft = 7 - SeasonCalendar.days(from: week, to: today) // today included
        let thisWeekCounts = swimsLeft > 0 && swimsLeft <= daysLeft
        let weeksToGo = keptWeeksNeeded - metrics.keptWeeksTotal
        let offset = (weeksToGo - (thisWeekCounts ? 1 : 0)) * 7 + 6
        guard let date = SeasonCalendar.calendar.date(byAdding: .day, value: offset, to: week) else { return "" }
        return "Earliest is \(day(date))\(thisWeekCounts ? ", if this week counts" : "")."
    }

    private static func yards(_ y: Double) -> String { Int(y).formatted() }
    private static func day(_ d: Date) -> String { d.formatted(.dateTime.month(.abbreviated).day()) }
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
