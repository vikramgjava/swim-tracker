import Foundation

/// Month-by-month and day-by-day distance (the "Monthly Progress" view and the swim calendar grid).
enum MonthlyProgress {
    struct Swim { var date: Date; var yards: Double; var longest: Double; var minutes: Double = 0; var plannedYards: Double? = nil; var isLongSwim: Bool? = nil }

    struct Day: Identifiable, Equatable {
        var id: Int { day }
        var day: Int
        var yards: Double
        var cumulative: Double
    }

    struct Month: Identifiable, Equatable {
        var id: Date { start }
        var start: Date
        var daysInMonth: Int
        var daysElapsed: Int
        var isCurrent: Bool
        var days: [Day]
        var swims: Int
        var yards: Double
        var longest: Double?

        /// Yards in days 1...day.
        func yards(through day: Int) -> Double { days.prefix(min(day, days.count)).last?.cumulative ?? 0 }
    }

    /// Months from `from` (or 11 months back) to now; each with daily cumulative yards up to today.
    static func months(_ swims: [Swim], monthsBack: Int = 11, now: Date = .now) -> [Month] {
        let cal = Calendar.current
        guard let current = cal.dateInterval(of: .month, for: now)?.start,
              let first = cal.date(byAdding: .month, value: -monthsBack, to: current) else { return [] }
        var out: [Month] = []
        var m = first
        while m <= current {
            guard let interval = cal.dateInterval(of: .month, for: m) else { break }
            let inMonth = swims.filter { interval.contains($0.date) && $0.date < interval.end }
            let total = cal.range(of: .day, in: .month, for: m)?.count ?? 30
            let isCurrent = m == current
            let elapsed = isCurrent ? cal.component(.day, from: now) : total
            var cum = 0.0
            let days: [Day] = (1...elapsed).map { d in
                let y = inMonth.filter { cal.component(.day, from: $0.date) == d }.reduce(0) { $0 + $1.yards }
                cum += y
                return Day(day: d, yards: y, cumulative: cum)
            }
            out.append(Month(start: m, daysInMonth: total, daysElapsed: elapsed, isCurrent: isCurrent, days: days,
                             swims: inMonth.count, yards: cum, longest: inMonth.map(\.longest).filter { $0 > 0 }.max()))
            guard let next = cal.date(byAdding: .month, value: 1, to: m) else { break }
            m = next
        }
        return out
    }

    struct Comparison: Equatable {
        var throughDay: Int
        var yards: Double
        var previousYards: Double
        var longest: Double?
        var previousLongest: Double?
        /// Yards still needed to pass last month's full total (current month only; nil once passed).
        var toBeat: Double?
        var daysLeft: Int
    }

    /// Selected month against the month before over the same days (1...days elapsed), plus "to beat" for the current month.
    static func compare(_ month: Month, previous: Month?, swims: [Swim]) -> Comparison {
        let cal = Calendar.current
        let through = month.daysElapsed
        let prevYards = previous?.yards(through: through) ?? 0
        func longest(_ m: Month?, through day: Int) -> Double? {
            guard let m, let end = cal.date(byAdding: .day, value: day, to: m.start) else { return nil }
            return swims.filter { $0.date >= m.start && $0.date < end }.map(\.longest).filter { $0 > 0 }.max()
        }
        var toBeat: Double?
        if month.isCurrent, let previous, previous.yards > month.yards { toBeat = previous.yards - month.yards }
        return Comparison(throughDay: through, yards: month.yards(through: through), previousYards: prevYards,
                          longest: longest(month, through: through), previousLongest: longest(previous, through: through),
                          toBeat: toBeat, daysLeft: month.daysInMonth - month.daysElapsed)
    }
}

/// GitHub-style grid: one column per week (Sunday first), one cell per day, coloured by yards swum.
enum SwimGrid {
    struct Cell: Identifiable, Equatable {
        var id: Date { date }
        var date: Date
        var yards: Double
        var isFuture: Bool
        var isTrip: Bool = false
        var level: Int { SwimGrid.level(yards) }
    }
    struct Week: Identifiable, Equatable {
        var id: Date { start }
        var start: Date
        var cells: [Cell]
        var kept: Bool
        var isTravel: Bool = false
        /// Short month name when this column starts a new month, for the label row.
        var monthLabel: String?
    }

    /// Colour band in yards: 0 none, 1 under 1,000, 2 1,000–1,499, 3 1,500–1,999, 4 2,000+.
    static func level(_ yards: Double) -> Int {
        switch yards {
        case ..<1: return 0
        case ..<1000: return 1
        case ..<1500: return 2
        case ..<2000: return 3
        default: return 4
        }
    }
    static let bandLabels = ["Rest", "Under 1,000", "1,000–1,499", "1,500–1,999", "2,000+"]

    static func weeks(_ swims: [MonthlyProgress.Swim], weeks count: Int = 53,
                      keptRule: ([MonthlyProgress.Swim]) -> Bool, tripDay: (Date) -> Bool = { _ in false },
                      now: Date = .now) -> [Week] {
        let cal = Calendar.current
        let thisWeek = SeasonCalendar.weekStart(for: now)
        let today = cal.startOfDay(for: now)
        var byDay: [Date: Double] = [:]
        for s in swims { byDay[cal.startOfDay(for: s.date), default: 0] += s.yards }
        var out: [Week] = []
        var lastMonth: Int?
        for i in stride(from: count - 1, through: 0, by: -1) {
            guard let start = cal.date(byAdding: .day, value: -7 * i, to: thisWeek) else { continue }
            let cells: [Cell] = (0..<7).compactMap { d in
                guard let day = cal.date(byAdding: .day, value: d, to: start) else { return nil }
                return Cell(date: day, yards: byDay[cal.startOfDay(for: day)] ?? 0, isFuture: day > today, isTrip: tripDay(day))
            }
            let end = cal.date(byAdding: .day, value: 7, to: start) ?? start
            let weekSwims = swims.filter { $0.date >= start && $0.date < end }
            let month = cal.component(.month, from: cells.last?.date ?? start)
            var label: String?
            if month != lastMonth {
                label = (cells.last?.date ?? start).formatted(.dateTime.month(.abbreviated))
                lastMonth = month
            }
            out.append(Week(start: start, cells: cells, kept: keptRule(weekSwims), isTravel: cells.filter(\.isTrip).count >= 4, monthLabel: label))
        }
        // The first column's label is usually a partial month; drop it if the next label is within 2 columns.
        if out.count > 2, out[0].monthLabel != nil, out[1].monthLabel != nil || out[2].monthLabel != nil { out[0].monthLabel = nil }
        return out
    }

    static func summary(_ weeks: [Week]) -> String {
        let days = weeks.flatMap(\.cells).filter { !$0.isFuture }
        let swum = days.filter { $0.yards > 0 }
        let yards = Int(swum.reduce(0) { $0 + $1.yards })
        let kept = weeks.filter(\.kept).count
        return "Last 12 months: swam on \(swum.count) days, \(yards.formatted()) yd, \(kept) of \(weeks.count) weeks kept."
    }
}
