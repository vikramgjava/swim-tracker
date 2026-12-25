import Foundation
import Observation

/// A work trip: dates (inclusive) and what training is possible.
struct Trip: Codable, Equatable, Identifiable, Hashable {
    enum Mode: String, Codable, CaseIterable, Identifiable {
        case noSwim, hotelPool, normal, openWater
        var id: String { rawValue }
        var label: String {
            switch self {
            case .noSwim: return "No swimming"
            case .hotelPool: return "Hotel pool, short swims"
            case .normal: return "Normal training"
            case .openWater: return "Open water possible"
            }
        }
        var systemImage: String {
            switch self {
            case .noSwim: return "airplane"
            case .hotelPool: return "building.2"
            case .normal: return "figure.pool.swim"
            case .openWater: return "water.waves"
            }
        }
        /// Trips that interrupt swimming (no streak penalty, re-entry afterwards).
        var interruptsTraining: Bool { self == .noSwim || self == .hotelPool }
    }
    var id = UUID()
    var start: Date
    var end: Date
    var mode: Mode = .noSwim
    var note: String = ""

    func contains(_ day: Date) -> Bool {
        let cal = Calendar.current
        let d = cal.startOfDay(for: day)
        return d >= cal.startOfDay(for: start) && d <= cal.startOfDay(for: end)
    }

    var days: Int { (Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: start), to: Calendar.current.startOfDay(for: end)).day ?? 0) + 1 }
}

/// Pool distance unit. The app stores and shows distances in yards; the unit tells the coach what pool you swim in.
enum PoolUnit: String, Codable, CaseIterable, Identifiable {
    case yards
    case meters

    var id: String { rawValue }
    var shortLabel: String { self == .yards ? "yd" : "m" }
    var label: String { self == .yards ? "Yards" : "Meters" }
}

/// Everything the app knows about the athlete and their season. Persisted as JSON in UserDefaults.
/// Weekdays use `Calendar` numbering: 1 = Sunday … 7 = Saturday.
struct AthleteProfile: Codable, Equatable {
    // Event
    var eventName: String
    var eventDate: Date
    var eventDistanceMiles: Double
    /// Event cut-off pace in minutes per mile. Default 40 — to be confirmed against the event rules.
    var qualifyingMinutesPerMile: Double

    // Pool goal
    var goalDistance: Double        // yards continuous
    var goalDate: Date

    // Season
    var trainingStartDate: Date

    // Pool
    var poolLength: Int
    var poolUnit: PoolUnit
    var poolLengthChangedAt: Date?

    // Week shape
    var swimDaysPerWeek: Int
    var preferredSwimDays: [Int]
    var strengthDays: [Int]
    var heavyLegDays: [Int]
    var minimumWeekSwims: Int
    var minimumSwimMinutes: Int

    // Fitness
    /// Used as "current longest continuous swim" until a swim is logged in the current season.
    var currentLongestOverride: Double?

    // About the athlete (free text passed to the coach)
    var athleteNotes: String

    // Coach
    var aiModel: String

    // Reminders
    var workoutRemindersEnabled: Bool
    var workoutReminderHour: Int
    var weeklyCheckInEnabled: Bool

    // NOAA stations for bay conditions
    var waterTempStation: String = "9414750"
    var tideStation: String = "9414290"
    var currentStation: String = "SFB1201"

    /// Send the coming week's swims to the Apple Watch automatically.
    var autoSendToWatch: Bool = false

    // Travel
    /// Trips with known dates.
    var trips: [Trip] = []
    /// Work travel expected before dates are known (weeks per quarter); the projection budgets for it.
    var expectedTravelWeeksPerQuarter: Int = 2

    static let defaultModel = "claude-opus-5-5"
    /// Earlier default; migrated to the new default unless the user picked something else.
    static let previousDefaultModel = "claude-sonnet-5-5"
    static let modelChoices: [(id: String, label: String, detail: String)] = [
        ("claude-opus-5-5", "Opus 5.5", "Most thorough coaching (default)"),
        ("claude-sonnet-5-5", "Sonnet 5.5", "Faster, lower cost"),
        ("claude-haiku-5-5", "Haiku 5.5", "Fastest, lowest cost")
    ]

    static var `default`: AthleteProfile {
        let cal = Calendar.current
        func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
            cal.date(from: DateComponents(year: y, month: m, day: d)) ?? .now
        }
        return AthleteProfile(
            eventName: "Alcatraz Sharkfest",
            eventDate: date(2027, 9, 25),
            eventDistanceMiles: 1.5,
            qualifyingMinutesPerMile: 40,
            goalDistance: 3200,
            goalDate: date(2027, 8, 28),
            trainingStartDate: nextMonday(after: .now),
            poolLength: 25,
            poolUnit: .yards,
            poolLengthChangedAt: nil,
            swimDaysPerWeek: 3,
            preferredSwimDays: [2, 4, 7],     // Mon, Wed, Sat
            strengthDays: [1, 3, 5],          // Sun, Tue, Thu
            heavyLegDays: [1],                // Sun
            minimumWeekSwims: 2,
            minimumSwimMinutes: 20,
            currentLongestOverride: 350,
            athleteNotes: defaultAthleteNotes,
            aiModel: defaultModel,
            workoutRemindersEnabled: false,
            workoutReminderHour: 7,
            weeklyCheckInEnabled: false
        )
    }

    init(eventName: String, eventDate: Date, eventDistanceMiles: Double, qualifyingMinutesPerMile: Double, goalDistance: Double, goalDate: Date,
         trainingStartDate: Date, poolLength: Int, poolUnit: PoolUnit, poolLengthChangedAt: Date?,
         swimDaysPerWeek: Int, preferredSwimDays: [Int], strengthDays: [Int], heavyLegDays: [Int],
         minimumWeekSwims: Int, minimumSwimMinutes: Int, currentLongestOverride: Double?,
         athleteNotes: String, aiModel: String, workoutRemindersEnabled: Bool, workoutReminderHour: Int,
         weeklyCheckInEnabled: Bool) {
        self.eventName = eventName
        self.eventDate = eventDate
        self.eventDistanceMiles = eventDistanceMiles
        self.qualifyingMinutesPerMile = qualifyingMinutesPerMile
        self.goalDistance = goalDistance
        self.goalDate = goalDate
        self.trainingStartDate = trainingStartDate
        self.poolLength = poolLength
        self.poolUnit = poolUnit
        self.poolLengthChangedAt = poolLengthChangedAt
        self.swimDaysPerWeek = swimDaysPerWeek
        self.preferredSwimDays = preferredSwimDays
        self.strengthDays = strengthDays
        self.heavyLegDays = heavyLegDays
        self.minimumWeekSwims = minimumWeekSwims
        self.minimumSwimMinutes = minimumSwimMinutes
        self.currentLongestOverride = currentLongestOverride
        self.athleteNotes = athleteNotes
        self.aiModel = aiModel
        self.workoutRemindersEnabled = workoutRemindersEnabled
        self.workoutReminderHour = workoutReminderHour
        self.weeklyCheckInEnabled = weeklyCheckInEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case eventName, eventDate, eventDistanceMiles, qualifyingMinutesPerMile, goalDistance, goalDate, trainingStartDate
        case poolLength, poolUnit, poolLengthChangedAt, swimDaysPerWeek, preferredSwimDays
        case strengthDays, heavyLegDays, minimumWeekSwims, minimumSwimMinutes, currentLongestOverride
        case athleteNotes, aiModel, workoutRemindersEnabled, workoutReminderHour, weeklyCheckInEnabled
        case waterTempStation, tideStation, currentStation, autoSendToWatch
        case trips, expectedTravelWeeksPerQuarter
    }

    /// Tolerant decoding: any field missing from an older saved profile falls back to the default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AthleteProfile.default
        eventName = (try? c.decodeIfPresent(String.self, forKey: .eventName)).flatMap { $0 } ?? d.eventName
        eventDate = (try? c.decodeIfPresent(Date.self, forKey: .eventDate)).flatMap { $0 } ?? d.eventDate
        eventDistanceMiles = (try? c.decodeIfPresent(Double.self, forKey: .eventDistanceMiles)).flatMap { $0 } ?? d.eventDistanceMiles
        qualifyingMinutesPerMile = (try? c.decodeIfPresent(Double.self, forKey: .qualifyingMinutesPerMile)).flatMap { $0 } ?? d.qualifyingMinutesPerMile
        goalDistance = (try? c.decodeIfPresent(Double.self, forKey: .goalDistance)).flatMap { $0 } ?? d.goalDistance
        goalDate = (try? c.decodeIfPresent(Date.self, forKey: .goalDate)).flatMap { $0 } ?? d.goalDate
        trainingStartDate = (try? c.decodeIfPresent(Date.self, forKey: .trainingStartDate)).flatMap { $0 } ?? d.trainingStartDate
        poolLength = (try? c.decodeIfPresent(Int.self, forKey: .poolLength)).flatMap { $0 } ?? d.poolLength
        poolUnit = (try? c.decodeIfPresent(PoolUnit.self, forKey: .poolUnit)).flatMap { $0 } ?? d.poolUnit
        poolLengthChangedAt = (try? c.decodeIfPresent(Date.self, forKey: .poolLengthChangedAt)).flatMap { $0 }
        swimDaysPerWeek = (try? c.decodeIfPresent(Int.self, forKey: .swimDaysPerWeek)).flatMap { $0 } ?? d.swimDaysPerWeek
        preferredSwimDays = (try? c.decodeIfPresent([Int].self, forKey: .preferredSwimDays)).flatMap { $0 } ?? d.preferredSwimDays
        strengthDays = (try? c.decodeIfPresent([Int].self, forKey: .strengthDays)).flatMap { $0 } ?? d.strengthDays
        heavyLegDays = (try? c.decodeIfPresent([Int].self, forKey: .heavyLegDays)).flatMap { $0 } ?? d.heavyLegDays
        minimumWeekSwims = (try? c.decodeIfPresent(Int.self, forKey: .minimumWeekSwims)).flatMap { $0 } ?? d.minimumWeekSwims
        minimumSwimMinutes = (try? c.decodeIfPresent(Int.self, forKey: .minimumSwimMinutes)).flatMap { $0 } ?? d.minimumSwimMinutes
        currentLongestOverride = (try? c.decodeIfPresent(Double.self, forKey: .currentLongestOverride)).flatMap { $0 }
        athleteNotes = (try? c.decodeIfPresent(String.self, forKey: .athleteNotes)).flatMap { $0 } ?? d.athleteNotes
        aiModel = (try? c.decodeIfPresent(String.self, forKey: .aiModel)).flatMap { $0 } ?? d.aiModel
        workoutRemindersEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .workoutRemindersEnabled)).flatMap { $0 } ?? d.workoutRemindersEnabled
        workoutReminderHour = (try? c.decodeIfPresent(Int.self, forKey: .workoutReminderHour)).flatMap { $0 } ?? d.workoutReminderHour
        weeklyCheckInEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .weeklyCheckInEnabled)).flatMap { $0 } ?? d.weeklyCheckInEnabled
        waterTempStation = (try? c.decodeIfPresent(String.self, forKey: .waterTempStation)).flatMap { $0 } ?? d.waterTempStation
        tideStation = (try? c.decodeIfPresent(String.self, forKey: .tideStation)).flatMap { $0 } ?? d.tideStation
        currentStation = (try? c.decodeIfPresent(String.self, forKey: .currentStation)).flatMap { $0 } ?? d.currentStation
        autoSendToWatch = (try? c.decodeIfPresent(Bool.self, forKey: .autoSendToWatch)).flatMap { $0 } ?? d.autoSendToWatch
        trips = (try? c.decodeIfPresent([Trip].self, forKey: .trips)).flatMap { $0 } ?? []
        expectedTravelWeeksPerQuarter = (try? c.decodeIfPresent(Int.self, forKey: .expectedTravelWeeksPerQuarter)).flatMap { $0 } ?? d.expectedTravelWeeksPerQuarter
    }

    /// Monday on or after the day after `date` (the default training start for a new season).
    static func nextMonday(after date: Date) -> Date {
        let cal = Calendar.current
        var d = cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: date) ?? date)
        while cal.component(.weekday, from: d) != 2 { d = cal.date(byAdding: .day, value: 1, to: d) ?? d }
        return d
    }

    /// True once the training start day has come.
    func hasStarted(_ now: Date = .now) -> Bool { now >= Calendar.current.startOfDay(for: trainingStartDate) }

    /// The declared trip covering this day, if any.
    func trip(on day: Date) -> Trip? { trips.first { $0.contains(day) } }

    /// Share of weeks budgeted for travel (2 per quarter = 2/13).
    var travelFraction: Double { min(Double(max(expectedTravelWeeksPerQuarter, 0)) / 13, 0.5) }

    // MARK: - Derived

    var seasonStart: Date { SeasonCalendar.weekStart(for: trainingStartDate) }

    var eventDistanceYards: Double { eventDistanceMiles * 1760 }

    /// Where projections stop growing: the pool goal, or the crossing if that is longer.
    var projectionCap: Double { max(goalDistance, eventDistanceYards) }

    var formattedGoal: String {
        "\(Int(goalDistance).formatted()) yd continuous by \(goalDate.formatted(date: .abbreviated, time: .omitted))"
    }

    static func weekdayName(_ day: Int, short: Bool = false) -> String {
        let symbols = short ? Calendar.current.shortWeekdaySymbols : Calendar.current.weekdaySymbols
        guard (1...7).contains(day) else { return "?" }
        return symbols[day - 1]
    }

    static func weekdayList(_ days: [Int]) -> String {
        days.isEmpty ? "none" : days.sorted().map { weekdayName($0) }.joined(separator: ", ")
    }
}

/// Week maths shared by the plan, the endurance charts and the coach. Weeks start on Sunday.
enum SeasonCalendar {
    /// Current calendar and time zone (re-read each time, so travelling doesn't shift week boundaries).
    static var calendar: Calendar {
        var cal = Calendar.current
        cal.firstWeekday = 1
        return cal
    }

    static func weekStart(for date: Date) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    /// 0-based week number of `date` counted from the week containing `seasonStart`.
    static func weekNumber(of date: Date, seasonStart: Date) -> Int {
        let start = weekStart(for: seasonStart)
        let target = weekStart(for: date)
        let days = calendar.dateComponents([.day], from: start, to: target).day ?? 0
        return Int((Double(days) / 7.0).rounded(.down))
    }

    static func startOfWeek(number: Int, seasonStart: Date) -> Date {
        calendar.date(byAdding: .day, value: number * 7, to: weekStart(for: seasonStart)) ?? seasonStart
    }

    static func days(from a: Date, to b: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? 0
    }
}

extension AthleteProfile {
    /// The athlete's own facts (editable in Settings → About You).
    static let defaultAthleteNotes = """
    Swam about 350 yd continuous in July 2026 and around 500 m in September 2026; best ever 2,000 yd continuous in May 2026. \
    Mixes freestyle and breaststroke. Swims in a 25 yd pool in California. \
    Does strength training 3-4 times a week, including heavy leg days, and wants to keep it. \
    The August 2026 attempt lapsed through boredom and fatigue. \
    Lives near Berkeley/Oakland and is open to a masters group or lessons if the time commitment is reasonable.
    """

    /// Earlier default text; replaced on upgrade only if the athlete never edited it.
    static let previousDefaultAthleteNotes = """
    Restarting after a long break: last swam around September 2026 at about 500 m continuous. \
    The previous attempt lapsed because of boredom with swimming and some fatigue. \
    Does strength training 3-4 times a week and wants to keep it. \
    Lives near Berkeley/Oakland and is open to a masters group or lessons if the time commitment is reasonable.
    """
}

/// Observable, persisted holder for the profile. Use `ProfileStore.shared` from the main thread.
@Observable
final class ProfileStore {
    static let shared = ProfileStore()
    static let storageKey = "athleteProfile.v1"
    /// Set when the user picks a model themselves, so default changes never override their choice.
    static let modelChosenKey = "athleteProfile.modelChosen"

    private let defaults: UserDefaults

    var profile: AthleteProfile {
        didSet {
            guard profile != oldValue else { return }
            if profile.poolLength != oldValue.poolLength || profile.poolUnit != oldValue.poolUnit {
                profile.poolLengthChangedAt = .now
            }
            save()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey) {
            if var decoded = try? JSONDecoder().decode(AthleteProfile.self, from: data) {
                if decoded.aiModel == AthleteProfile.previousDefaultModel && !defaults.bool(forKey: Self.modelChosenKey) {
                    decoded.aiModel = AthleteProfile.defaultModel
                }
                if decoded.athleteNotes == AthleteProfile.previousDefaultAthleteNotes || decoded.athleteNotes.isEmpty {
                    decoded.athleteNotes = AthleteProfile.defaultAthleteNotes
                }
                profile = decoded
            } else {
                // Unreadable (e.g. written by a newer version): keep a copy instead of losing it, use defaults.
                defaults.set(data, forKey: Self.storageKey + ".unreadable")
                profile = .default
            }
        } else {
            profile = .default
            if let data = try? JSONEncoder().encode(profile) {
                defaults.set(data, forKey: Self.storageKey)
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profile) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
