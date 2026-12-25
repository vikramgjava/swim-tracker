import SwiftUI
import Charts

// MARK: - Data Model

struct EnduranceChartPoint: Identifiable {
    let id: Int // week number 0...N
    let weekStart: Date
    let weekEnd: Date
    let fixedPlan: Double
    /// Longest swim up to the end of this week; nil for weeks to come.
    let bestSoFar: Double?
    /// The live projection, from this week on; nil while it is too early to tell.
    let projected: Double?
    let actual: Double?
    var coachTarget: Double? = nil

    /// What the week is measured against: your best so far, then the projection.
    var target: Double? { bestSoFar ?? projected }
}

// MARK: - Endurance Progression Section

struct EnduranceProgressionSection: View {
    let sessions: [SwimSession]
    /// The Dashboard card's answer: its words, and the projection it allows to be drawn.
    let raceDay: RaceDayCheck
    var enduranceTargets: [EnduranceTarget] = []
    var phases: [PhaseSpec] = []

    @State private var showAllWeeks = false

    private var profile: AthleteProfile { ProfileStore.shared.profile }

    private var coachService: WeeklyEnduranceService {
        WeeklyEnduranceService(enduranceTargets: enduranceTargets, profile: profile)
    }

    private var hasCoachTargets: Bool {
        coachService.hasCoachTargets
    }

    // Season values (yards), all from the profile
    private var startingEndurance: Double {
        sessions.filter { $0.date >= trainingStart }.min { $0.date < $1.date }?.longestContinuousDistance
            ?? profile.currentLongestOverride ?? 0
    }
    private var goalDistance: Double { profile.goalDistance }

    private static var sundayCalendar: Calendar { SeasonCalendar.calendar }

    /// Week 0 is the week containing the training start date.
    private var trainingStart: Date { profile.seasonStart }
    private var goalDate: Date { profile.goalDate }

    private var totalWeeks: Int {
        max(SeasonCalendar.weekNumber(of: goalDate, seasonStart: trainingStart), 1)
    }

    private var fixedWeeklyIncrease: Double {
        (goalDistance - startingEndurance) / Double(totalWeeks)
    }

    private var currentBest: Double {
        sessions
            .filter { $0.date >= trainingStart }
            .map(\.longestContinuousDistance)
            .max() ?? startingEndurance
    }

    private var currentWeekNumber: Int {
        let weeks = SeasonCalendar.weekNumber(of: Date(), seasonStart: trainingStart)
        return min(max(weeks, 0), totalWeeks)
    }

    // MARK: - Chart Data

    /// Best achieved up to a given date (only sessions from training start onwards)
    private func bestUpToDate(_ date: Date) -> Double {
        let best = sessions
            .filter { $0.date >= trainingStart && $0.date <= date }
            .map(\.longestContinuousDistance)
            .max()
        return best ?? startingEndurance
    }

    var chartData: [EnduranceChartPoint] {
        let calendar = Self.sundayCalendar
        let curWeek = currentWeekNumber
        let plan = PlanCurve(profile: profile, phases: phases)
        let now = Date.now
        var points: [EnduranceChartPoint] = []

        for week in 0...totalWeeks {
            let weekStart = calendar.date(byAdding: .weekOfYear, value: week, to: trainingStart)!
            let weekEnd = calendar.date(byAdding: .day, value: 6, to: weekStart)!

            // Plan line: the season plan's milestones (same curve as the Dashboard "On track?").
            let fixedTarget = plan.value(at: weekStart)

            // The same projection as the verdict and the chart above, starting at today's level.
            let projected = week < curWeek ? nil
                : raceDay.drawableProjection?.yards(on: max(weekStart, now), from: now, cap: profile.projectionCap)

            let actual: Double? = {
                guard weekStart <= Date() else { return nil }
                let nextWeek = calendar.date(byAdding: .day, value: 7, to: weekStart)!
                let weekSessions = sessions.filter { $0.date >= weekStart && $0.date < nextWeek }
                guard !weekSessions.isEmpty else { return nil }
                return weekSessions.map(\.longestContinuousDistance).max()
            }()

            points.append(EnduranceChartPoint(
                id: week, weekStart: weekStart, weekEnd: weekEnd,
                fixedPlan: fixedTarget,
                bestSoFar: week <= curWeek ? bestUpToDate(weekEnd) : nil, projected: projected, actual: actual,
                coachTarget: coachService.coachTarget(forWeek: week)
            ))
        }
        return points
    }

    // MARK: - Body

    var body: some View {
        let data = chartData
        let curWeek = currentWeekNumber

        // Most recent actual (latest week with data)
        let mostRecentActual: Double = data
            .filter { $0.actual != nil }
            .last?.actual ?? 0

        // Last week's actual (for momentum comparison)
        let weeksWithActual = data.filter { $0.actual != nil }
        let lastWeekActual: Double? = weeksWithActual.count >= 2
            ? weeksWithActual[weeksWithActual.count - 2].actual
            : nil

        let thisWeekTarget: Double = data.indices.contains(curWeek) ? data[curWeek].target ?? 0 : 0

        // Next week at the current rate; nil while it is too early to tell
        let nextWeekTarget: Double? = data.indices.contains(curWeek + 1) ? data[curWeek + 1].projected : nil
        let projectedPoints = data.filter { $0.projected != nil }

        SectionCard(title: "Endurance Progression", icon: "chart.line.uptrend.xyaxis") {
            VStack(alignment: .leading, spacing: 16) {
                // Legend
                HStack(spacing: 14) {
                    legendItem(color: .gray, label: "Plan", dashed: true)
                    if !projectedPoints.isEmpty {
                        legendItem(color: .purple, label: "At current rate", dashed: true)
                    }
                    legendItem(color: .purple, label: "Actual", dashed: false)
                    if hasCoachTargets {
                        legendItem(color: .orange, label: "Coach", dashed: false)
                    }
                }

                // Chart
                Chart {
                    // Fixed plan (gray dashed)
                    ForEach(data) { point in
                        LineMark(
                            x: .value("Week", point.id),
                            y: .value("Distance", point.fixedPlan),
                            series: .value("Series", "Fixed Plan")
                        )
                        .foregroundStyle(.gray.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    }

                    // Projection from this week on (purple dashed)
                    ForEach(projectedPoints) { point in
                        LineMark(
                            x: .value("Week", point.id),
                            y: .value("Distance", point.projected!),
                            series: .value("Series", "Adaptive")
                        )
                        .foregroundStyle(.purple.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    }

                    // Actual performance (purple solid + points)
                    ForEach(data.filter { $0.actual != nil }) { point in
                        LineMark(
                            x: .value("Week", point.id),
                            y: .value("Distance", point.actual!),
                            series: .value("Series", "Actual")
                        )
                        .foregroundStyle(.purple)
                        .lineStyle(StrokeStyle(lineWidth: 3))
                        .interpolationMethod(.monotone)

                        PointMark(
                            x: .value("Week", point.id),
                            y: .value("Distance", point.actual!)
                        )
                        .foregroundStyle(.purple)
                        .symbolSize(40)
                    }

                    // Coach weekly targets, shown separately (they no longer replace the live projection)
                    ForEach(data.filter { $0.coachTarget != nil }) { point in
                        PointMark(x: .value("Week", point.id), y: .value("Distance", point.coachTarget!))
                            .symbol(.square)
                            .symbolSize(18)
                            .foregroundStyle(.orange)
                    }

                    // Current week marker
                    RuleMark(x: .value("Week", curWeek))
                        .foregroundStyle(.blue.opacity(0.3))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, alignment: .center) {
                            Text("Now")
                                .font(.system(.caption2, weight: .bold))
                                .foregroundStyle(.blue)
                        }
                }
                .chartYScale(domain: 0...max(goalDistance, projectedPoints.last?.projected ?? 0, 100))
                .chartXScale(domain: 0...totalWeeks)
                .chartXAxis {
                    AxisMarks(values: .stride(by: 5)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(Color(.systemGray4))
                        AxisValueLabel {
                            if let week = value.as(Int.self) {
                                let weekDate = Self.sundayCalendar.date(
                                    byAdding: .weekOfYear, value: week, to: trainingStart
                                )!
                                let fmt = DateFormatter()
                                let _ = (fmt.dateFormat = "MM/dd")
                                VStack(spacing: 1) {
                                    Text("W\(week)")
                                        .font(.caption2)
                                    Text(fmt.string(from: weekDate))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .stride(by: 500)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(Color(.systemGray4))
                        AxisValueLabel {
                            if let m = value.as(Double.self) {
                                Text("\(Int(m))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(height: 200)
                .accessibilityLabel("Endurance progression chart: planned and actual longest continuous swim per week")
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)

                Text(raceDay.sentence)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Current status summary
                HStack(spacing: 0) {
                    VStack(spacing: 2) {
                        Text("Most Recent")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        let recentColor: Color = lastWeekActual.map({ mostRecentActual >= $0 }) ?? true ? .green : .orange
                        Text("\(Int(mostRecentActual))yd")
                            .font(.subheadline.bold())
                            .foregroundStyle(recentColor)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 2) {
                        Text("This Week")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(Int(thisWeekTarget))yd")
                            .font(.subheadline.bold())
                            .foregroundStyle(.purple.opacity(0.7))
                    }
                    .frame(maxWidth: .infinity)

                    if let nextWeekTarget {
                        VStack(spacing: 2) {
                            Text("Next (at rate)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("\(Int(nextWeekTarget))yd")
                                .font(.subheadline.bold())
                                .foregroundStyle(.purple.opacity(0.7))
                        }
                        .frame(maxWidth: .infinity)
                    }

                    VStack(spacing: 2) {
                        Text("Week")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(curWeek)/\(totalWeeks)")
                            .font(.subheadline.bold().monospacedDigit())
                    }
                    .frame(maxWidth: .infinity)
                }

                Divider()

                // Week details toggle
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showAllWeeks.toggle()
                    }
                } label: {
                    HStack {
                        Text("Week Details")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: showAllWeeks ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)

                if showAllWeeks {
                    weekListView(data: data)
                }
            }
        }
    }

    // MARK: - Week List

    private func weekListView(data: [EnduranceChartPoint]) -> some View {
        VStack(spacing: 8) {
            ForEach(data) { point in
                let nextTarget: Double? = point.id < totalWeeks ? data[point.id + 1].target : nil
                weekCard(point: point, nextTarget: nextTarget)
            }
        }
    }

    private func weekCard(point: EnduranceChartPoint, nextTarget: Double?) -> some View {
        let isCurrent = point.id == currentWeekNumber
        let isPast = point.weekEnd < Date()
        let isFuture = !isPast && !isCurrent

        return VStack(alignment: .leading, spacing: 6) {
            weekCardHeader(point: point, isCurrent: isCurrent, isPast: isPast)

            if !isFuture {
                weekCardActual(point: point, isCurrent: isCurrent)
            }

            // Weeks to come show the plan until there is a projection.
            weekDetailRow(
                label: point.target == nil ? "Plan" : "Week Target",
                value: "\(Int(point.target ?? point.fixedPlan))yd",
                valueColor: .primary
            )

            weekCardGap(point: point, isCurrent: isCurrent, isFuture: isFuture)

            if let next = nextTarget {
                weekDetailRow(
                    label: "Next Week Target",
                    value: "\(Int(next))yd",
                    valueColor: .secondary
                )
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isCurrent ? Color.purple.opacity(0.06) : Color(.systemGray6).opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isCurrent ? Color.purple.opacity(0.3) : .clear, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func weekCardHeader(point: EnduranceChartPoint, isCurrent: Bool, isPast: Bool) -> some View {
        HStack {
            Text("W\(point.id)  \(formatWeekRange(point.weekStart, point.weekEnd))")
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(isCurrent ? .purple : .primary)
            Spacer()
            weekStatusIcon(point: point, isCurrent: isCurrent, isPast: isPast)
        }
    }

    @ViewBuilder
    private func weekStatusIcon(point: EnduranceChartPoint, isCurrent: Bool, isPast: Bool) -> some View {
        if isCurrent {
            Text("\u{1F3CA}")
                .font(.caption)
        } else if isPast {
            if let actual = point.actual, actual >= point.target ?? 0 {
                Text("\u{2705}")
                    .font(.caption)
            } else if point.actual != nil {
                Text("\u{26A0}\u{FE0F}")
                    .font(.caption)
            } else {
                Text("\u{2014}")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        } else {
            Text("\u{1F4C5}")
                .font(.caption)
        }
    }

    private func weekCardActual(point: EnduranceChartPoint, isCurrent: Bool) -> some View {
        let actualText: String
        let color: Color
        if let actual = point.actual {
            actualText = "\(Int(actual))yd\(isCurrent ? " (so far)" : "")"
            color = .purple
        } else {
            actualText = "No swims"
            color = .secondary
        }
        return weekDetailRow(label: "Week Actual", value: actualText, valueColor: color)
    }

    @ViewBuilder
    private func weekCardGap(point: EnduranceChartPoint, isCurrent: Bool, isFuture: Bool) -> some View {
        if !isFuture, let actual = point.actual {
            let gap = actual - (point.target ?? 0)
            let sign = gap >= 0 ? "+" : ""
            let suffix = isCurrent ? daysLeftSuffix(point.weekEnd) : ""
            weekDetailRow(
                label: "Gap",
                value: "\(sign)\(Int(gap))yd\(suffix)",
                valueColor: gap >= 0 ? .green : .orange
            )
        } else if isCurrent && point.actual == nil {
            weekDetailRow(
                label: "Gap",
                value: "No swims yet\(daysLeftSuffix(point.weekEnd))",
                valueColor: .orange
            )
        }
    }

    private func weekDetailRow(label: String, value: String, valueColor: Color) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(.caption, weight: .semibold).monospacedDigit())
                .foregroundStyle(valueColor)
        }
    }

    private func daysLeftSuffix(_ weekEnd: Date) -> String {
        let days = max(Calendar.current.dateComponents(
            [.day], from: Calendar.current.startOfDay(for: .now), to: weekEnd
        ).day ?? 0, 0)
        return " (\(days) day\(days == 1 ? "" : "s") left)"
    }

    private func formatWeekRange(_ start: Date, _ end: Date) -> String {
        let fmt = DateFormatter()
        let cal = Calendar.current
        let sm = cal.component(.month, from: start)
        let em = cal.component(.month, from: end)
        if sm == em {
            fmt.dateFormat = "MMM d"
            let endDay = cal.component(.day, from: end)
            return "\(fmt.string(from: start))-\(endDay)"
        } else {
            fmt.dateFormat = "MMM d"
            return "\(fmt.string(from: start))-\(fmt.string(from: end))"
        }
    }

    // MARK: - Legend

    private func legendItem(color: Color, label: String, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            if dashed {
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(color.opacity(0.6))
                            .frame(width: 4, height: 2)
                    }
                }
                .frame(width: 16)
            } else {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color)
                    .frame(width: 16, height: 3)
            }
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
