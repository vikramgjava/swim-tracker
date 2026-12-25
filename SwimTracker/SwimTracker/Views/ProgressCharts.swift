import SwiftUI
import Charts

// MARK: - Plain chart inputs (built once per render)

struct ChartSwim: Identifiable {
    let id: Int
    let date: Date
    let distance: Double
    let minutes: Double
    let longest: Double
    let longestMinutes: Double?
    let longestPace: Double?        // min per 100 yd for the longest continuous set
    let setPacesWithHR: [(pace: Double, hr: Int)]
    let reasons: Set<StopReason>
    let isOpenWater: Bool
    let waterTempF: Double?
    var isTimeTrial: Bool = false
    var effort: Int = 5
    /// Average pace per 100 yd for the whole swim (lap data when available, else time / distance).
    var avgPace: Double? = nil
    var hasHeartRate: Bool = false

    @MainActor
    /// `excluded`: swims left out of pace statistics (wrong pool length, or the athlete said "this looks wrong").
    static func build(from sessions: [SwimSession], excluded: Set<String> = []) -> [ChartSwim] {
        sessions.enumerated().map { i, s in
            let paceOK = !excluded.contains(s.recordKey)
            let detail = s.detailedData
            let longestSet = detail?.longestContinuousSet
            let longestPace: Double? = {
                if let set = longestSet, set.totalDistance > 0, set.totalDuration > 0 {
                    return (set.totalDuration / 60) / (set.totalDistance / 100)
                }
                return nil
            }()
            let hrReliable = paceOK && (detail.flatMap(HeartRateSummary.from)?.isReliable ?? false)
            let paced: [(Double, Int)] = !hrReliable ? [] : (detail?.sets ?? []).compactMap { set in
                guard let hr = set.averageHeartRate, set.totalDistance >= 100, set.totalDuration > 0 else { return nil }
                return ((set.totalDuration / 60) / (set.totalDistance / 100), hr)
            }
            return ChartSwim(
                id: i, date: s.date, distance: s.distance, minutes: s.duration,
                longest: s.longestContinuousDistance,
                longestMinutes: longestSet.map { $0.totalDuration / 60 },
                longestPace: paceOK ? longestPace : nil,
                setPacesWithHR: paced,
                reasons: StopReason.parse(s.stopReason),
                isOpenWater: s.isOpenWaterSwim,
                waterTempF: s.waterTemperatureF,
                isTimeTrial: s.isTimeTrial ?? false,
                effort: s.difficulty,
                avgPace: !paceOK ? nil : detail?.averagePace ?? (s.distance > 0 && s.duration > 0 ? s.duration / (s.distance / 100) : nil),
                hasHeartRate: detail?.averageHeartRate != nil
            )
        }
    }
}

/// First "N yd" number in a milestone, e.g. "1,760 yd (1 mile) continuous" → 1760.
func milestoneYards(_ text: String) -> Double? {
    let pattern = #"([0-9][0-9,]*)\s*yd"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
          let range = Range(match.range(at: 1), in: text) else { return nil }
    return Double(text[range].replacingOccurrences(of: ",", with: ""))
}

private func emptyNote(_ text: String) -> some View {
    Text(text)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 80)
        .multilineTextAlignment(.center)
}

private func chartCaption(_ text: String) -> some View {
    Text(text)
        .font(.footnote)
        .foregroundStyle(.secondary)
}

// MARK: - 3. Longest continuous swim vs plan milestones

struct LongestSwimChart: View {
    let swims: [ChartSwim]
    let phases: [PhaseSpec]
    let profile: AthleteProfile
    /// Drawn from today as a purple dashed line: `RaceDayCheck.drawableProjection`, nil while it is too early to tell.
    var projection: EnduranceProjection? = nil

    /// The projected line to the event. Its last value is the verdict's `projectedYards`.
    func projectedLine(today: Date = .now) -> [(date: Date, yards: Double)] {
        projection?.adaptiveLine(from: today, to: profile.eventDate, goal: profile.projectionCap) ?? []
    }

    func legend(projected: Bool) -> [ChartLegend.Item] {
        var items: [ChartLegend.Item] = [
            .init(label: "Your longest", color: .accentColor),
            .init(label: "Plan", color: .gray, mark: .dashed)
        ]
        if projected { items.append(.init(label: "Projected", color: .purple, mark: .dashed)) }
        return items + [
            .init(label: "Milestone", color: .orange, mark: .symbol("flag.fill")),
            .init(label: "\(Int(profile.goalDistance).formatted()) yd goal", color: .green.opacity(0.6), mark: .dashed)
        ]
    }

    private struct WeekBest: Identifiable { let id: Date; let yards: Double }
    private struct Milestone: Identifiable { let id: Int; let date: Date; let yards: Double; let name: String }

    var body: some View {
        let start = profile.seasonStart
        let end = max(profile.eventDate, start.addingTimeInterval(86_400 * 7))
        let bests: [WeekBest] = Dictionary(grouping: swims.filter { $0.date >= start }) { SeasonCalendar.weekStart(for: $0.date) }
            .map { WeekBest(id: $0.key, yards: $0.value.map(\.longest).max() ?? 0) }
            .sorted { $0.id < $1.id }
        let milestones: [Milestone] = phases.sorted { $0.order < $1.order }.compactMap { p in
            let yards = milestoneYards(p.milestone) ?? (p.kind == .taper ? nil : nil)
            return yards.map { Milestone(id: p.order, date: p.endDate, yards: $0, name: p.name) }
        }
        let startYards = profile.currentLongestOverride ?? bests.first?.yards ?? 0
        let planPoints = [(start, startYards)] + milestones.map { ($0.date, $0.yards) }
        let line = projectedLine()
        let top = max(profile.goalDistance, bests.map(\.yards).max() ?? 0, line.last?.yards ?? 0) * 1.1

        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(phases) { phase in
                    RectangleMark(
                        xStart: .value("Start", phase.startDate),
                        xEnd: .value("End", phase.endDate),
                        yStart: .value("Bottom", 0),
                        yEnd: .value("Top", top)
                    )
                    .foregroundStyle(phase.order % 2 == 0 ? Color.accentColor.opacity(0.06) : Color.clear)
                    .annotation(position: .overlay, alignment: .top) {
                        if phase.lengthInDays >= 28 {
                            Text(phase.name)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
                RuleMark(y: .value("Goal", profile.goalDistance))
                    .foregroundStyle(.green.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                ForEach(Array(planPoints.enumerated()), id: \.offset) { _, point in
                    LineMark(x: .value("Date", point.0), y: .value("Yards", point.1), series: .value("Series", "Plan"))
                        .foregroundStyle(.gray)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
                ForEach(milestones) { m in
                    PointMark(x: .value("Date", m.date), y: .value("Yards", m.yards))
                        .symbol { Image(systemName: "flag.fill").font(.caption2).foregroundStyle(.orange) }
                }
                ForEach(bests) { b in
                    LineMark(x: .value("Date", b.id), y: .value("Yards", b.yards), series: .value("Series", "Actual"))
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Date", b.id), y: .value("Yards", b.yards))
                        .foregroundStyle(Color.accentColor)
                        .symbolSize(20)
                }
                ForEach(Array(line.enumerated()), id: \.offset) { _, pt in
                    LineMark(x: .value("Date", pt.date), y: .value("Yards", pt.yards), series: .value("Series", "Projection"))
                        .foregroundStyle(.purple)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [3, 3]))
                }
                RuleMark(x: .value("Today", Date.now))
                    .foregroundStyle(.secondary.opacity(0.5))
            }
            .chartXScale(domain: start...end)
            .chartYScale(domain: 0...top)
            .chartXAxis { AxisMarks(values: .stride(by: .month)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.month(.narrow)) } }
            .frame(height: 220)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .accessibilityLabel("Longest continuous swim each week compared with the plan's milestones")
            .accessibilityValue(bests.last.map { "Latest weekly best \(Int($0.yards)) yards; goal \(Int(profile.goalDistance)) yards" } ?? "No swims yet this season")
            ChartLegend(items: legend(projected: !line.isEmpty))
        }
    }
}

// MARK: - 2. Consistency calendar

struct ConsistencyCalendar: View {
    let weeks: [WeekRecord]
    let swims: [ChartSwim]
    let profile: AthleteProfile
    var maxWeeks = 16

    var body: some View {
        let shown = Array(weeks.suffix(maxWeeks))
        let swimDays = Set(swims.map { Calendar.current.startOfDay(for: $0.date) })
        if shown.isEmpty {
            emptyNote("Your consistency calendar starts with your first week of the season.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 4) {
                    VStack(spacing: 4) {
                        ForEach(0..<7, id: \.self) { d in
                            Text(AthleteProfile.weekdayName(d + 1, short: true).prefix(1))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(height: 14)
                        }
                        Color.clear.frame(height: 10)
                    }
                    ForEach(shown, id: \.weekNumber) { week in
                        VStack(spacing: 4) {
                            ForEach(0..<7, id: \.self) { d in
                                let day = Calendar.current.date(byAdding: .day, value: d, to: week.weekStart) ?? week.weekStart
                                let swam = swimDays.contains(Calendar.current.startOfDay(for: day))
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(swam ? Color.accentColor : Color(.tertiarySystemFill))
                                    .frame(height: 14)
                            }
                            Group {
                                if week.isTravel && !week.kept {
                                    Image(systemName: "airplane").font(.system(size: 8)).foregroundStyle(.purple)
                                } else {
                                    Circle()
                                        .fill(week.kept ? Color.green : Color.clear)
                                        .overlay(Circle().stroke(week.kept ? Color.green : Color.secondary.opacity(0.4), lineWidth: 1))
                                        .frame(width: 8, height: 8)
                                }
                            }
                            .frame(height: 10)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Week of \(week.weekStart.formatted(.dateTime.month().day())): \(week.swims) swims, \(week.isTravel ? "travel week" : (week.kept ? "kept" : "not kept"))")
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.large)
                chartCaption("Each column is a week (oldest left). Filled squares are swim days; a green dot means the week was kept (\(profile.minimumWeekSwims)+ planned swims, or any swims of \(profile.minimumSwimMinutes)+ min, one of them the longer swim).")
            }
        }
    }
}

// MARK: - 1. Planned vs actual weekly yards

struct WeeklyYardsChart: View {
    let weeks: [WeekRecord]

    private struct Avg: Identifiable { let id: Date; let value: Double }

    var body: some View {
        let shown = Array(weeks.suffix(16))
        let avgs: [Avg] = shown.indices.map { i in
            let window = shown[max(0, i - 3)...i]
            return Avg(id: shown[i].weekStart, value: window.reduce(0) { $0 + $1.totalDistance } / Double(window.count))
        }
        if shown.isEmpty {
            emptyNote("Weekly yards appear after your first week of the season.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Chart {
                    ForEach(shown, id: \.weekNumber) { w in
                        BarMark(x: .value("Week", w.weekStart, unit: .weekOfYear), y: .value("Yards", w.totalDistance))
                            .foregroundStyle(Color.accentColor.gradient)
                            .cornerRadius(3)
                        if w.plannedYards > 0 {
                            PointMark(x: .value("Week", w.weekStart, unit: .weekOfYear), y: .value("Planned", w.plannedYards))
                                .symbol(.circle)
                                .symbolSize(30)
                                .foregroundStyle(.orange)
                        }
                    }
                    ForEach(avgs) { a in
                        LineMark(x: .value("Week", a.id, unit: .weekOfYear), y: .value("4-week average", a.value))
                            .foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartXAxis { AxisMarks(values: .stride(by: .weekOfYear, count: 2)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
                .frame(height: 180)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("Weekly yards with planned yards and four-week average")
                .accessibilityValue(shown.last.map { "This week \(Int($0.totalDistance)) yards, planned \($0.plannedYards)" } ?? "")
                chartCaption("Bars: yards swum. Orange dots: yards in the workouts planned that week. Dashed: 4-week average.")
            }
        }
    }
}

// MARK: - 4. Pace at similar heart rate

struct PaceAtHeartRateChart: View {
    let swims: [ChartSwim]

    private struct Point: Identifiable { let id: Int; let date: Date; let pace: Double }

    var body: some View {
        let allHR = swims.flatMap { $0.setPacesWithHR.map(\.hr) }.sorted()
        if allHR.count < 6 {
            emptyNote("Needs Apple Watch swims with heart rate. Pace at the same effort shows real fitness gains.")
        } else {
            let median = allHR[allHR.count / 2]
            let band = (median - 8)...(median + 8)
            let points: [Point] = swims.compactMap { s in
                let paces = s.setPacesWithHR.filter { band.contains($0.hr) }.map(\.pace)
                guard !paces.isEmpty else { return nil }
                return Point(id: s.id, date: s.date, pace: paces.reduce(0, +) / Double(paces.count))
            }
            VStack(alignment: .leading, spacing: 8) {
                Chart(points) { p in
                    PointMark(x: .value("Date", p.date), y: .value("Pace", p.pace))
                        .foregroundStyle(.teal)
                    LineMark(x: .value("Date", p.date), y: .value("Pace", p.pace))
                        .foregroundStyle(.teal.opacity(0.5))
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: .automatic(includesZero: false, reversed: true))
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel { if let v = value.as(Double.self) { Text(formatPace(v)) } }
                    }
                }
                .frame(height: 170)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("Pace per 100 yards for sets at \(band.lowerBound) to \(band.upperBound) beats per minute")
                chartCaption("Pace per 100 yd for sets at \(band.lowerBound)–\(band.upperBound) bpm (your usual effort). Higher on the chart is faster.")
            }
        }
    }
}

// MARK: - 5. Projected mile time vs cut-off

struct MileProjectionChart: View {
    let swims: [ChartSwim]
    let profile: AthleteProfile

    private struct Point: Identifiable { let id: Date; let minutes: Double }

    /// Mile time from the pace of a continuous swim, with a 6% fade for the longer distance (rough).
    static func projectedMileMinutes(pacePer100: Double) -> Double { pacePer100 * 17.6 * 1.06 }

    var body: some View {
        let weekly: [Point] = Dictionary(grouping: swims.filter { $0.longestPace != nil && $0.longest >= 200 }) { SeasonCalendar.weekStart(for: $0.date) }
            .compactMap { week, list in
                guard let best = list.compactMap(\.longestPace).min() else { return nil }
                return Point(id: week, minutes: Self.projectedMileMinutes(pacePer100: best))
            }
            .sorted { $0.id < $1.id }
            .suffix(26)
        let trials: [Point] = swims.filter { $0.isTimeTrial && $0.distance > 0 && $0.minutes > 0 }
            .map { Point(id: $0.date, minutes: Self.projectedMileMinutes(pacePer100: $0.minutes / ($0.distance / 100))) }
        let cutoff = profile.qualifyingMinutesPerMile
        if weekly.isEmpty && trials.isEmpty {
            emptyNote("Needs Apple Watch swims with a continuous set of 200 yd or more.")
        } else {
            let latest = (trials.last ?? weekly.last)!.minutes
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(formatMinutes(latest))
                        .font(.title2.weight(.bold).monospacedDigit())
                        .fontDesign(.rounded)
                    Text("projected mile")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Label(latest <= cutoff ? "Under cut-off" : "\(formatMinutes(latest - cutoff)) over", systemImage: latest <= cutoff ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(latest <= cutoff ? .green : .orange)
                }
                Chart {
                    ForEach(Array(weekly)) { p in
                        LineMark(x: .value("Week", p.id), y: .value("Minutes", p.minutes))
                            .foregroundStyle(.indigo)
                            .interpolationMethod(.monotone)
                        PointMark(x: .value("Week", p.id), y: .value("Minutes", p.minutes))
                            .foregroundStyle(.indigo)
                            .symbolSize(20)
                    }
                    ForEach(trials) { p in
                        PointMark(x: .value("Week", p.id), y: .value("Minutes", p.minutes))
                            .symbol(.diamond)
                            .symbolSize(80)
                            .foregroundStyle(.orange)
                    }
                    RuleMark(y: .value("Cut-off", cutoff))
                        .foregroundStyle(.red.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("Cut-off \(Int(cutoff)) min")
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                }
                .chartYScale(domain: .automatic(includesZero: false, reversed: true))
                .frame(height: 170)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("Projected mile time each week against the \(Int(cutoff)) minute cut-off")
                .accessibilityValue("Latest \(formatMinutes(latest))")
                chartCaption("Estimated from the pace of your longest continuous swim each week (orange diamonds: timed test swims), plus 6% for the longer distance. Currents in the bay change this a lot; treat it as a trend. Cut-off is a setting — confirm it with the event.")
            }
        }
    }
}

func formatMinutes(_ minutes: Double) -> String {
    let total = Int((minutes * 60).rounded())
    return String(format: "%d:%02d", total / 60, abs(total % 60))
}

// MARK: - 6. Swims and strength per week

struct SwimStrengthChart: View {
    let weeks: [WeekRecord]
    let strength: [StrengthSession]

    private struct Bar: Identifiable { let id: String; let week: Date; let kind: String; let count: Int }

    var body: some View {
        let shown = Array(weeks.suffix(12))
        let bars: [Bar] = shown.flatMap { w -> [Bar] in
            let end = Calendar.current.date(byAdding: .day, value: 7, to: w.weekStart) ?? w.weekStart
            let s = strength.filter { $0.date >= w.weekStart && $0.date < end }.count
            return [Bar(id: "s\(w.weekNumber)", week: w.weekStart, kind: "Swims", count: w.swims),
                    Bar(id: "g\(w.weekNumber)", week: w.weekStart, kind: "Strength", count: s)]
        }
        if shown.isEmpty {
            emptyNote("Starts with your first week of the season.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Chart(bars) { b in
                    BarMark(x: .value("Week", b.week, unit: .weekOfYear), y: .value("Sessions", b.count))
                        .foregroundStyle(by: .value("Type", b.kind))
                        .position(by: .value("Type", b.kind))
                        .cornerRadius(2)
                }
                .chartForegroundStyleScale(["Swims": Color.accentColor, "Strength": Color.orange])
                .chartXAxis { AxisMarks(values: .stride(by: .weekOfYear, count: 2)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
                .frame(height: 170)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("Swim and strength sessions per week")
                chartCaption(strength.isEmpty
                             ? "Strength sessions come from Apple Health (Traditional or Functional Strength Training workouts). None found yet."
                             : "Strength sessions from Apple Health next to your swims. Big strength weeks often explain tired swims.")
            }
        }
    }
}

// MARK: - What made you stop

struct StopReasonsChart: View {
    let swims: [ChartSwim]

    private struct Bar: Identifiable { let id: String; let month: Date; let reason: String; let count: Int }

    var body: some View {
        let cal = Calendar.current
        let withReasons = swims.filter { !$0.reasons.isEmpty }
        let grouped = Dictionary(grouping: withReasons) { cal.dateInterval(of: .month, for: $0.date)?.start ?? $0.date }
        let bars: [Bar] = grouped.flatMap { month, list in
            StopReason.allCases.compactMap { r in
                let c = list.filter { $0.reasons.contains(r) }.count
                return c > 0 ? Bar(id: "\(month.timeIntervalSince1970)\(r.rawValue)", month: month, reason: r.label, count: c) : nil
            }
        }.sorted { $0.month < $1.month }
        if bars.isEmpty {
            emptyNote("After each swim, tell the app what made you stop. Patterns show up here.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Chart(bars) { b in
                    BarMark(x: .value("Month", b.month, unit: .month), y: .value("Swims", b.count))
                        .foregroundStyle(by: .value("Reason", b.reason))
                }
                // Neutral categorical colours (green and orange mean good and behind elsewhere in the app).
                .chartForegroundStyleScale(domain: StopReason.allCases.map(\.label),
                                           range: [Color.blue, Color.cyan, Color.indigo, Color.purple, Color.teal, Color.gray])
                .frame(height: 170)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("What made you stop, by month")
                chartCaption("Breath limits early on are normal; boredom showing up often is a cue to change the workouts.")
            }
        }
    }
}

// MARK: - Long swim minutes

struct LongSwimMinutesChart: View {
    let swims: [ChartSwim]
    let since: Date

    var body: some View {
        let points = swims.filter { $0.date >= since }.compactMap { s in s.longestMinutes.map { (s.date, $0) } }
        if points.isEmpty {
            emptyNote("Minutes of continuous swimming appear with Apple Watch swims.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Chart(Array(points.enumerated()), id: \.offset) { _, p in
                    BarMark(x: .value("Date", p.0, unit: .day), y: .value("Minutes", p.1))
                        .foregroundStyle(.mint.gradient)
                }
                .chartYAxisLabel("min")
                .frame(height: 150)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("Minutes of continuous swimming in each swim's longest set")
                chartCaption("The Alcatraz swim is about time in the water: build toward 60–80 minutes without stopping.")
            }
        }
    }
}

// MARK: - 7. Open water

struct OpenWaterChart: View {
    let swims: [ChartSwim]

    var body: some View {
        let ow = swims.filter(\.isOpenWater)
        if ow.isEmpty {
            emptyNote("No open water swims yet. They start in the Build phase, always with a group or supervision.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    LabeledContent("Open water swims", value: "\(ow.count)")
                }
                Chart {
                    ForEach(ow) { s in
                        BarMark(x: .value("Date", s.date, unit: .day), y: .value("Minutes", s.minutes))
                            .foregroundStyle(.teal.gradient)
                        if let t = s.waterTempF {
                            PointMark(x: .value("Date", s.date, unit: .day), y: .value("Minutes", s.minutes))
                                .annotation(position: .top) {
                                    Text("\(Int(t))°")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .opacity(0)
                        }
                    }
                }
                .chartYAxisLabel("min")
                .chartXAxis { AxisMarks { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
                .frame(height: 150)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("Minutes in open water per swim, with water temperature")
                chartCaption("Minutes per open water swim, labelled with water temperature (°F) when recorded.")
            }
        }
    }
}
