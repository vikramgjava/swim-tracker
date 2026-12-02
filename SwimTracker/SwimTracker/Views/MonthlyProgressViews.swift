import SwiftUI
import Charts

/// One colour per calendar month (kept from the original Monthly Progress card).
enum MonthPalette {
    static let colors: [Color] = [
        Color(red: 0.231, green: 0.510, blue: 0.965), // Jan blue
        Color(red: 0.659, green: 0.333, blue: 0.969), // Feb purple
        Color(red: 0.063, green: 0.725, blue: 0.506), // Mar green
        Color(red: 0.976, green: 0.451, blue: 0.086), // Apr orange
        Color(red: 0.902, green: 0.659, blue: 0.039), // May yellow
        Color(red: 0.925, green: 0.286, blue: 0.600), // Jun pink
        Color(red: 0.024, green: 0.714, blue: 0.831), // Jul cyan
        Color(red: 0.937, green: 0.267, blue: 0.267), // Aug red
        Color(red: 0.518, green: 0.388, blue: 0.867), // Sep indigo
        Color(red: 0.384, green: 0.647, blue: 0.196), // Oct lime
        Color(red: 0.827, green: 0.420, blue: 0.125), // Nov amber
        Color(red: 0.455, green: 0.565, blue: 0.604), // Dec slate
    ]
    static func color(for date: Date) -> Color { colors[(Calendar.current.component(.month, from: date) - 1) % 12] }
}

private func monthName(_ d: Date, year: Bool = false) -> String {
    year ? d.formatted(.dateTime.month(.abbreviated).year()) : d.formatted(.dateTime.month(.abbreviated))
}

// MARK: - Monthly Progress (cumulative yards per month)

struct MonthlyProgressCard: View {
    let months: [MonthlyProgress.Month]
    let swims: [MonthlyProgress.Swim]
    @State private var selected: Date?

    var body: some View {
        let shown = months.filter { $0.yards > 0 || $0.isCurrent }
        let sel = shown.first { $0.start == selected } ?? shown.last
        VStack(alignment: .leading, spacing: 14) {
            CardHeader("Monthly Progress", systemImage: "calendar.badge.clock")
            if shown.filter({ $0.yards > 0 }).count < 2 || sel == nil {
                Text("Needs swims in two different months to compare.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if let sel {
                monthChips(shown, selected: sel)
                chart(shown, selected: sel)
                let prev = months.last { $0.start < sel.start }
                comparison(MonthlyProgress.compare(sel, previous: prev, swims: swims), month: sel, previous: prev)
            }
        }
        .cardStyle()
        .animation(.easeInOut(duration: 0.2), value: selected)
    }

    private func monthChips(_ shown: [MonthlyProgress.Month], selected sel: MonthlyProgress.Month) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(shown.reversed()) { m in
                    let on = m.start == sel.start
                    Button {
                        selected = m.start
                        Haptics.selection()
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(MonthPalette.color(for: m.start)).frame(width: 8, height: 8)
                            Text(monthName(m.start, year: !Calendar.current.isDate(m.start, equalTo: .now, toGranularity: .year)))
                                .font(.subheadline.weight(on ? .semibold : .regular))
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(on ? MonthPalette.color(for: m.start).opacity(0.16) : Color.insetBackground, in: Capsule())
                        .foregroundStyle(on ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .defaultScrollAnchor(.leading)
    }

    private func chart(_ shown: [MonthlyProgress.Month], selected sel: MonthlyProgress.Month) -> some View {
        Chart {
            ForEach(shown) { m in
                let on = m.start == sel.start
                ForEach(m.days) { d in
                    LineMark(x: .value("Day", d.day), y: .value("Yards", d.cumulative), series: .value("Month", monthName(m.start, year: true)))
                        .foregroundStyle(MonthPalette.color(for: m.start).opacity(on ? 1 : 0.22))
                        .lineStyle(StrokeStyle(lineWidth: on ? 3 : 1.5, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
            }
            ForEach(sel.days) { d in
                AreaMark(x: .value("Day", d.day), y: .value("Yards", d.cumulative))
                    .foregroundStyle(LinearGradient(colors: [MonthPalette.color(for: sel.start).opacity(0.25), .clear],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
            }
            if let last = sel.days.last {
                PointMark(x: .value("Day", last.day), y: .value("Yards", last.cumulative))
                    .foregroundStyle(MonthPalette.color(for: sel.start))
                    .symbolSize(50)
                    .annotation(position: .top, alignment: .trailing) {
                        Text("\(Int(last.cumulative).formatted()) yd")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(MonthPalette.color(for: sel.start))
                    }
            }
        }
        .chartXScale(domain: 1...31)
        .chartXAxis {
            AxisMarks(values: [1, 8, 15, 22, 29]) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let y = v.as(Double.self) { Text(y >= 1000 ? "\(String(format: "%g", y / 1000))k" : "\(Int(y))") } }
            }
        }
        .chartXAxisLabel("Day of month")
        .frame(height: 190)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel("Yards so far in \(monthName(sel.start, year: true)): \(Int(sel.yards).formatted()) from \(sel.swims) swims")
    }

    private func comparison(_ c: MonthlyProgress.Comparison, month: MonthlyProgress.Month, previous: MonthlyProgress.Month?) -> some View {
        let prevName = previous.map { monthName($0.start) } ?? "previous month"
        let days = month.isCurrent ? "days 1–\(c.throughDay)" : "whole month"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                tile("Distance", value: "\(Int(c.yards).formatted()) yd", delta: previous == nil ? nil : c.yards - c.previousYards,
                     unit: "yd", sub: "\(month.swims) swims, \(days)")
                tile("Longest swim", value: c.longest.map { "\(Int($0).formatted()) yd" } ?? "–",
                     delta: (c.longest != nil && c.previousLongest != nil) ? c.longest! - c.previousLongest! : nil,
                     unit: "yd", sub: "vs \(prevName), same days")
            }
            if let toBeat = c.toBeat {
                Label("\(Int(toBeat).formatted()) yd to beat \(prevName) (\(Int(previous?.yards ?? 0).formatted()) yd), \(c.daysLeft) day\(c.daysLeft == 1 ? "" : "s") left",
                      systemImage: "flag.checkered")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if month.isCurrent, let previous, previous.yards > 0 {
                Label("Already past \(prevName)'s \(Int(previous.yards).formatted()) yd", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.good)
            }
        }
    }

    private func tile(_ title: String, value: String, delta: Double?, unit: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .fontDesign(.rounded)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let delta, Int(delta) != 0 {
                Label("\(delta > 0 ? "+" : "−")\(Int(abs(delta)).formatted()) \(unit)", systemImage: delta > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(delta > 0 ? Color.good : Color.behind)
            }
            Text(sub).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .insetStyle()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Monthly bars (yards and swims per month)

struct MonthlyBarsChart: View {
    let months: [MonthlyProgress.Month]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Yards per month")
                .font(.subheadline.weight(.semibold))
            Chart(months) { m in
                BarMark(x: .value("Month", m.start, unit: .month), y: .value("Yards", m.yards))
                    .foregroundStyle(MonthPalette.color(for: m.start).gradient)
                    .cornerRadius(4)
                    .annotation(position: .top) {
                        if m.swims > 0 {
                            Text("\(m.swims)")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month, count: 2)) { _ in
                    AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine()
                    AxisValueLabel { if let y = v.as(Double.self) { Text(y >= 1000 ? "\(String(format: "%g", y / 1000))k" : "\(Int(y))") } }
                }
            }
            .frame(height: 160)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .accessibilityLabel(months.map { "\(monthName($0.start, year: true)): \(Int($0.yards).formatted()) yards, \($0.swims) swims" }.joined(separator: ". "))
            Text("Number above each bar is swims that month.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Swim calendar grid (GitHub style)

struct SwimCalendarGrid: View {
    let weeks: [SwimGrid.Week]
    let sessions: [SwimSession]
    @State private var selectedDay: Date?
    @Environment(\.colorScheme) private var scheme

    private let cell: CGFloat = 13
    private let gap: CGFloat = 3

    static func color(level: Int) -> Color {
        switch level {
        case 0: return Color(.systemGray5)
        case 1: return Color.blue.opacity(0.3)
        case 2: return Color.blue.opacity(0.55)
        case 3: return Color.blue.opacity(0.8)
        default: return Color.blue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Swim calendar")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Last 12 months")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .trailing, spacing: gap) {
                    Color.clear.frame(width: 24, height: 14)
                    ForEach(0..<7, id: \.self) { d in
                        Text(d % 2 == 1 ? AthleteProfile.weekdayName(d + 1, short: true) : "")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: cell, alignment: .trailing)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(weeks) { week in column(week) }
                    }
                    .padding(.trailing, 12)
                }
                .defaultScrollAnchor(.trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SwimGrid.summary(weeks))
            legend
            if let day = selectedDay {
                selectedRow(day)
            } else {
                Text("Tap a day to see that swim. A green dot under a week means it was kept; a plane marks a travel week.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func column(_ week: SwimGrid.Week) -> some View {
        VStack(spacing: gap) {
            Text(week.monthLabel ?? "")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(width: cell, height: 14, alignment: .leading)
            ForEach(week.cells) { c in
                let isSelected = selectedDay.map { Calendar.current.isDate($0, inSameDayAs: c.date) } ?? false
                Group {
                    if c.isTrip && c.yards == 0 {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.purple.opacity(c.isFuture ? 0.15 : 0.35))
                    } else if c.isFuture {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(Color(.systemGray4), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    } else {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Self.color(level: c.level))
                    }
                }
                .frame(width: cell, height: cell)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.primary, lineWidth: 1.5)
                    }
                }
                .contentShape(Rectangle().inset(by: -1.5))
                .onTapGesture {
                    guard !c.isFuture else { return }
                    selectedDay = c.date
                    Haptics.selection()
                }
            }
            Group {
                if week.isTravel && !week.kept {
                    Image(systemName: "airplane").font(.system(size: 7)).foregroundStyle(.purple)
                } else {
                    Circle().fill(week.kept ? Color.good : Color.clear).frame(width: 5, height: 5)
                }
            }
            .frame(height: 8)
        }
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Text("Less").font(.caption2).foregroundStyle(.secondary)
            ForEach(0..<5, id: \.self) { l in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Self.color(level: l))
                    .frame(width: 11, height: 11)
            }
            Text("More").font(.caption2).foregroundStyle(.secondary)
            RoundedRectangle(cornerRadius: 3).fill(Color.purple.opacity(0.35)).frame(width: 11, height: 11).padding(.leading, 6)
            Text("Trip").font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Text("Bands: <1k · 1k · 1.5k · 2k+ yd")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Colour bands: " + SwimGrid.bandLabels.joined(separator: ", ") + " yards")
    }

    @ViewBuilder
    private func selectedRow(_ day: Date) -> some View {
        let daySwims = sessions.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
        if daySwims.isEmpty {
            Text("\(day.formatted(.dateTime.weekday(.wide).month().day())): no swim")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
        } else {
            ForEach(daySwims) { s in
                NavigationLink {
                    SessionDetailView(session: s)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.date.formatted(.dateTime.weekday(.wide).month().day()))
                                .font(.subheadline.weight(.semibold))
                            Text("\(Int(s.distance).formatted()) yd · \(Int(s.duration)) min · longest \(Int(s.longestContinuousDistance).formatted()) yd")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - This week vs last week

struct WeekVsWeekCard: View {
    let swims: [MonthlyProgress.Swim]
    var now: Date = .now

    var body: some View {
        let cal = Calendar.current
        let thisStart = SeasonCalendar.weekStart(for: now)
        let lastStart = cal.date(byAdding: .day, value: -7, to: thisStart) ?? thisStart
        let dayIndex = cal.dateComponents([.day], from: thisStart, to: cal.startOfDay(for: now)).day ?? 0
        let lastSameEnd = cal.date(byAdding: .day, value: dayIndex + 1, to: lastStart) ?? thisStart
        let this = swims.filter { $0.date >= thisStart }
        let last = swims.filter { $0.date >= lastStart && $0.date < thisStart }
        let lastSoFar = last.filter { $0.date < lastSameEnd }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("This week vs last week")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Sun–\(now.formatted(.dateTime.weekday(.abbreviated)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                tile("Yards", this.reduce(0) { $0 + $1.yards }, lastSoFar.reduce(0) { $0 + $1.yards },
                     sub: "last week in total \(Int(last.reduce(0) { $0 + $1.yards }).formatted())")
                tile("Longest swim", this.map(\.longest).max() ?? 0, lastSoFar.map(\.longest).max() ?? 0,
                     sub: "last week best \(Int(last.map(\.longest).max() ?? 0).formatted())")
            }
        }
    }

    private func tile(_ title: String, _ value: Double, _ previous: Double, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text("\(Int(value).formatted()) yd")
                .font(.title3.weight(.semibold))
                .fontDesign(.rounded)
                .monospacedDigit()
            let d = value - previous
            if Int(d) != 0 {
                Label("\(d > 0 ? "+" : "−")\(Int(abs(d)).formatted()) yd vs same days", systemImage: d > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(d > 0 ? Color.good : Color.behind)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else {
                Text("same as last week so far").font(.caption).foregroundStyle(.secondary)
            }
            Text(sub).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .insetStyle()
        .accessibilityElement(children: .combine)
    }
}
