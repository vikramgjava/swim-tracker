import Foundation

/// Plain inputs so the maths can be tested without SwiftData.
struct SessionPoint {
    var date: Date
    var durationMinutes: Double
    var distance: Double
    var longestContinuous: Double
    var longestContinuousSeconds: Double?
    var isOpenWater: Bool = false
}

struct WorkoutPoint {
    var date: Date
    var isCompleted: Bool
    var distance: Int = 0
}

struct WeekRecord: Equatable {
    var weekNumber: Int
    var weekStart: Date
    var swims: Int
    var qualifyingSwims: Int
    var totalDistance: Double
    var longestContinuous: Double
    var plannedWorkouts: Int
    var completedWorkouts: Int
    var kept: Bool
    var plannedYards: Int = 0
    var minutes: Double = 0
    /// A declared trip (no swimming or hotel pool) covers most of this week: no streak penalty, not a missed week.
    var isTravel: Bool = false
}

/// What to do after missed weeks.
enum ReturnAdvice: Equatable {
    case onTrack
    /// One week missed: repeat the last completed week.
    case repeatLastWeek
    /// Two or more weeks missed: step the long swim back by `percent`.
    case stepBack(percent: Int)

    var summary: String {
        switch self {
        case .onTrack: return "On track - continue the plan."
        case .repeatLastWeek: return "Last week was missed - repeat the last completed week before progressing."
        case .stepBack(let p): return "Two or more weeks missed or away - step back about \(p)% from the last completed week. Do not chase the old schedule."
        }
    }
}

struct TrainingMetrics {
    var currentLongestContinuous: Double?
    var currentLongestIsFromLog: Bool
    var currentLongestMinutes: Double?
    var daysSinceLastSwim: Int?
    var currentWeek: WeekRecord?
    /// Last four complete weeks inside the season, oldest first.
    var recentWeeks: [WeekRecord]
    var keptStreak: Int
    var keptWeeksTotal: Int
    var completeWeeks: Int
    var consecutiveMissedWeeks: Int
    /// Trip weeks right before now (since the last kept week): the re-entry rule uses these.
    var travelWeeksJustEnded: Int = 0
    var advice: ReturnAdvice
    var suggestedLongSwim: Double?
    /// Every week of the season so far, including the current one.
    var seasonWeeks: [WeekRecord] = []
    var openWaterSwims: Int = 0
    var lastOpenWaterSwim: Date?

    static func weekIsKept(swims: [SessionPoint], profile: AthleteProfile) -> Bool {
        swims.filter { $0.durationMinutes >= Double(profile.minimumSwimMinutes) }.count >= profile.minimumWeekSwims
    }

    /// A week counts as travel when declared trips that interrupt swimming cover 4 or more of its days.
    static func isTravelWeek(_ weekStart: Date, profile: AthleteProfile) -> Bool {
        guard !profile.trips.isEmpty else { return false }
        let cal = Calendar.current
        let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
        return days.filter { profile.trip(on: $0)?.mode.interruptsTraining == true }.count >= 4
    }

    static func advice(forConsecutiveMissedWeeks missed: Int) -> ReturnAdvice {
        switch missed {
        case ..<1: return .onTrack
        case 1: return .repeatLastWeek
        case 2...3: return .stepBack(percent: 20)
        default: return .stepBack(percent: 30)
        }
    }

    static func compute(sessions: [SessionPoint], workouts: [WorkoutPoint], profile: AthleteProfile,
                        today: Date = .now) -> TrainingMetrics {
        let seasonStart = profile.seasonStart
        let seasonSessions = sessions.filter { $0.date >= seasonStart }
        let currentWeekNumber = SeasonCalendar.weekNumber(of: today, seasonStart: seasonStart)

        func record(week n: Int) -> WeekRecord {
            let start = SeasonCalendar.startOfWeek(number: n, seasonStart: seasonStart)
            let end = SeasonCalendar.startOfWeek(number: n + 1, seasonStart: seasonStart)
            let swims = seasonSessions.filter { $0.date >= start && $0.date < end }
            let planned = workouts.filter { $0.date >= start && $0.date < end }
            return WeekRecord(
                weekNumber: n,
                weekStart: start,
                swims: swims.count,
                qualifyingSwims: swims.filter { $0.durationMinutes >= Double(profile.minimumSwimMinutes) }.count,
                totalDistance: swims.reduce(0) { $0 + $1.distance },
                longestContinuous: swims.map(\.longestContinuous).max() ?? 0,
                plannedWorkouts: planned.count,
                completedWorkouts: planned.filter(\.isCompleted).count,
                kept: weekIsKept(swims: swims, profile: profile),
                plannedYards: planned.reduce(0) { $0 + $1.distance },
                minutes: swims.reduce(0) { $0 + $1.durationMinutes },
                isTravel: isTravelWeek(start, profile: profile)
            )
        }

        let completeWeekNumbers = currentWeekNumber > 0 ? Array(0..<currentWeekNumber) : []
        let completeRecords = completeWeekNumbers.map(record(week:))

        // Declared travel weeks neither break nor extend the streak.
        var streak = 0
        for r in completeRecords.reversed() where !(r.isTravel && !r.kept) {
            if r.kept { streak += 1 } else { break }
        }
        // The current week counts towards the streak once it is already kept.
        let current = currentWeekNumber >= 0 ? record(week: currentWeekNumber) : nil
        if let current, current.kept { streak += 1 }

        var missed = 0
        var travelled = 0
        for r in completeRecords.reversed() {
            if r.kept { break }
            if r.isTravel { travelled += 1 } else { missed += 1 }
        }
        // Weeks before the first kept week of the season are the restart, not missed weeks.
        if !completeRecords.contains(where: \.kept) { missed = 0; travelled = 0 }

        // Back from a trip: repeat the last week after one week away, step back 15% after two or more.
        let advice: ReturnAdvice = missed == 0 && travelled > 0
            ? (travelled == 1 ? .repeatLastWeek : .stepBack(percent: 15))
            : advice(forConsecutiveMissedWeeks: missed + travelled)
        let lastKept = completeRecords.last(where: \.kept)
        var suggested: Double?
        if let lastKept, lastKept.longestContinuous > 0 {
            switch advice {
            case .onTrack: suggested = nil
            case .repeatLastWeek: suggested = lastKept.longestContinuous
            case .stepBack(let p):
                let raw = lastKept.longestContinuous * (1 - Double(p) / 100)
                suggested = (raw / 25).rounded() * 25
            }
        }

        let best = seasonSessions.max { $0.longestContinuous < $1.longestContinuous }
        let lastSwim = sessions.max { $0.date < $1.date }

        return TrainingMetrics(
            currentLongestContinuous: best?.longestContinuous ?? profile.currentLongestOverride,
            currentLongestIsFromLog: best != nil,
            currentLongestMinutes: best?.longestContinuousSeconds.map { $0 / 60 },
            daysSinceLastSwim: lastSwim.map { SeasonCalendar.days(from: $0.date, to: today) },
            currentWeek: current,
            recentWeeks: Array(completeRecords.suffix(4)),
            keptStreak: streak,
            keptWeeksTotal: completeRecords.filter(\.kept).count + ((current?.kept ?? false) ? 1 : 0),
            completeWeeks: completeRecords.count,
            consecutiveMissedWeeks: missed,
            travelWeeksJustEnded: travelled,
            advice: advice,
            suggestedLongSwim: suggested,
            seasonWeeks: completeRecords + (current.map { [$0] } ?? []),
            openWaterSwims: seasonSessions.filter(\.isOpenWater).count,
            lastOpenWaterSwim: seasonSessions.filter(\.isOpenWater).map(\.date).max()
        )
    }
}

extension SessionPoint {
    init(_ s: SwimSession) {
        self.init(date: s.date, durationMinutes: s.duration, distance: s.distance,
                  longestContinuous: s.longestContinuousDistance,
                  longestContinuousSeconds: s.longestSingleSet?.duration,
                  isOpenWater: s.isOpenWaterSwim)
    }
}

extension WorkoutPoint {
    init(_ w: Workout) {
        self.init(date: w.scheduledDate, isCompleted: w.isCompleted, distance: w.actualTotalDistance)
    }
}

extension TrainingMetrics {
    @MainActor
    static func compute(swimSessions sessions: [SwimSession], workouts: [Workout], profile: AthleteProfile, today: Date = .now) -> TrainingMetrics {
        compute(sessions: sessions.map(SessionPoint.init), workouts: workouts.map(WorkoutPoint.init), profile: profile, today: today)
    }
}
