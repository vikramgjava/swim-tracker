import SwiftUI
import Charts

// MARK: - Weekly series for trend tiles

struct WeeklySeries {
    var weekStarts: [Date]
    var longest: [Double?]
    var easyPace: [Double?]      // min per 100 yd, swims rated 6/10 or easier
    var yards: [Double?]
    var swims: [Double?]
    var mile: [Double?]          // projected mile minutes

    static func make(sessions: [SwimSession], weeks: Int = 12, today: Date = .now) -> WeeklySeries {
        let cal = SeasonCalendar.calendar
        let thisWeek = SeasonCalendar.weekStart(for: today)
        let starts = (0..<weeks).reversed().compactMap { cal.date(byAdding: .day, value: -7 * $0, to: thisWeek) }
        var s = WeeklySeries(weekStarts: starts, longest: [], easyPace: [], yards: [], swims: [], mile: [])
        for start in starts {
            let end = cal.date(byAdding: .day, value: 7, to: start) ?? start
            let wk = sessions.filter { $0.date >= start && $0.date < end }
            guard !wk.isEmpty else {
                s.longest.append(nil); s.easyPace.append(nil); s.yards.append(nil); s.swims.append(nil); s.mile.append(nil)
                continue
            }
            s.longest.append(wk.map(\.longestContinuousDistance).max())
            let easy = wk.filter { $0.difficulty <= 6 && $0.distance > 0 && $0.duration > 0 }
            let paces = easy.map { $0.detailedData?.averagePace ?? ($0.duration / ($0.distance / 100)) }
            s.easyPace.append(paces.isEmpty ? nil : paces.reduce(0, +) / Double(paces.count))
            s.yards.append(wk.reduce(0) { $0 + $1.distance })
            s.swims.append(Double(wk.count))
            let bestLongPace = wk.compactMap { session -> Double? in
                guard let set = session.detailedData?.longestContinuousSet, set.totalDistance >= 200, set.totalDuration > 0 else { return nil }
                return (set.totalDuration / 60) / (set.totalDistance / 100)
            }.min()
            s.mile.append(bestLongPace.map { MileProjectionChart.projectedMileMinutes(pacePer100: $0) })
        }
        return s
    }
}

// MARK: - On track card

struct OnTrackCard: View {
    let projection: EnduranceProjection
    let profile: AthleteProfile
    var bestEver: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("On Track?", systemImage: "scope")
                    .font(.headline)
                Spacer()
                Text(statusText)
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(statusColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(statusColor)
            }
            if let level = projection.currentLevel {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(Int(level).formatted()) yd")
                        .font(.largeTitle.weight(.bold).monospacedDigit())
                        .fontDesign(.rounded)
                    Text("current level")
                        .foregroundStyle(.secondary)
                }
                if let bestEver, bestEver > level + 1 {
                    Text("Weighted from your last 3 weeks with swims; season best \(Int(bestEver).formatted()) yd.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(comparisonText(level: level))
                    .font(.subheadline)
                ProgressView(value: min(level / max(profile.goalDistance, 1), 1)) {
                    EmptyView()
                } currentValueLabel: {
                    Text("\(Int(level / max(profile.goalDistance, 1) * 100))% of \(Int(profile.goalDistance).formatted()) yd goal")
                        .font(.caption)
                }
                .tint(statusColor)
            } else {
                Text("Plan says about \(Int(projection.expectedNow).formatted()) yd continuous this week.")
                    .font(.subheadline)
            }
            Text(projection.summary(goal: profile.goalDistance))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                let days = max(Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .now),
                                                               to: Calendar.current.startOfDay(for: profile.eventDate)).day ?? 0, 0)
                miniStat("To the event", "\(days.formatted()) days", sub: profile.eventDate.formatted(.dateTime.month(.abbreviated).day().year()))
                if projection.status != .noData,
                   let need = Self.neededWeeklyGain(level: projection.currentLevel ?? profile.currentLongestOverride ?? 0, profile: profile) {
                    let gain = projection.weeklyGain ?? 0
                    miniStat("Gaining per week", "\(Int(gain.rounded()).formatted()) yd",
                             sub: "need \(Int(need.rounded()).formatted()) yd/wk", tint: gain >= need ? Color.good : Color.behind)
                }
            }
        }
        .cardStyle()
        .accessibilityElement(children: .combine)
    }

    /// Continuous yards to add per week to reach the goal distance by the goal date.
    static func neededWeeklyGain(level: Double, profile: AthleteProfile, now: Date = .now) -> Double? {
        let weeks = profile.goalDate.timeIntervalSince(now) / (7 * 86_400)
        guard weeks >= 1, profile.goalDistance > level else { return nil }
        return (profile.goalDistance - level) / weeks
    }

    private func miniStat(_ title: String, _ value: String, sub: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
                .fontDesign(.rounded)
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(sub).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .insetStyle()
    }

    private func comparisonText(level: Double) -> String {
        let expected = Int(projection.expectedNow)
        let diff = Int(level) - expected
        if diff == 0 { return "Exactly where the plan expects this week (\(expected.formatted()) yd)." }
        return diff > 0
            ? "\(diff.formatted()) yd ahead of the plan's \(expected.formatted()) yd for this week."
            : "\((-diff).formatted()) yd behind the plan's \(expected.formatted()) yd for this week."
    }

    private var statusText: String {
        switch projection.status {
        case .noData: return "No swims yet"
        case .ahead: return "Ahead"
        case .onTrack: return "On track"
        case .behind: return "Behind"
        case .goalReached: return "Goal reached"
        }
    }

    private var statusColor: Color {
        switch projection.status {
        case .noData: return .secondary
        case .ahead, .goalReached: return .good
        case .onTrack: return .accentColor
        case .behind: return .behind
        }
    }
}

// MARK: - Trend tiles

struct TrendTileView: View {
    let title: String
    let tile: TrendTile
    let format: (Double) -> String
    /// True when a lower number is better (pace, mile time).
    var lowerIsBetter = false
    var tint: Color = .accentColor
    /// Shown after the change, e.g. "vs 4 wks" or "vs Oct 1–30".
    var comparison = "vs 4 wks"
    var comparisonSpoken = "compared with the previous four weeks"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(tile.current.map(format) ?? "—")
                .font(.title2.weight(.bold).monospacedDigit())
                .fontDesign(.rounded)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let delta = tile.delta, abs(delta) > 0.0001 {
                let good = lowerIsBetter ? delta < 0 : delta > 0
                Label(deltaText(delta), systemImage: delta > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(good ? Color.good : Color.behind)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else {
                Text(tile.current == nil ? "No data yet" : "\(comparison): —")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if tile.history.count >= 2 {
                Chart(Array(tile.history.enumerated()), id: \.offset) { i, v in
                    LineMark(x: .value("i", i), y: .value("v", v))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(tint)
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false, reversed: lowerIsBetter))
                .frame(height: 28)
                .accessibilityHidden(true)
            } else {
                Spacer(minLength: 28)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: Design.innerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private func deltaText(_ d: Double) -> String {
        let sign = d > 0 ? "+" : "−"
        return "\(sign)\(format(abs(d))) \(comparison)"
    }

    private var accessibilityText: String {
        var s = "\(title): \(tile.current.map(format) ?? "no data")"
        if let d = tile.delta { s += ", \(d > 0 ? "up" : "down") \(format(abs(d))) \(comparisonSpoken)" }
        return s
    }
}

// MARK: - Last swim and records

struct LastSwimCard: View {
    let last: SwimSession
    let previous: SwimSession?
    let records: [PersonalRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Last Swim", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Spacer()
                Text(last.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 0) {
                metric("Distance", "\(Int(last.distance).formatted()) yd", delta: previous.map { last.distance - $0.distance }, unit: "yd")
                metric("Longest", "\(Int(last.longestContinuousDistance).formatted()) yd",
                       delta: previous.map { last.longestContinuousDistance - $0.longestContinuousDistance }, unit: "yd")
                metric("Time", "\(Int(last.duration)) min", delta: nil, unit: "")
            }
            if let previous {
                Text("Compared with \(previous.date.formatted(.dateTime.month(.abbreviated).day())).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            let fresh = records.filter { Calendar.current.isDate($0.date, inSameDayAs: last.date) }
            if !fresh.isEmpty {
                Label("New record: \(fresh.map(\.title).joined(separator: ", "))!", systemImage: "trophy.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.yellow)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .cardStyle()
    }

    private func metric(_ title: String, _ value: String, delta: Double?, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
            if let delta, abs(delta) >= 1 {
                Text("\(delta > 0 ? "+" : "−")\(Int(abs(delta)).formatted()) \(unit)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(delta > 0 ? .green : .orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct RecordsCard: View {
    let records: [PersonalRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Personal Records", systemImage: "trophy")
                .font(.headline)
            ForEach(records) { r in
                HStack {
                    Text(r.title)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(r.value).font(.subheadline.weight(.semibold).monospacedDigit())
                        Text(r.date.formatted(.dateTime.month(.abbreviated).day().year()))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .cardStyle()
    }
}


struct BadgesCard: View {
    let badges: [Badge]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Badges", systemImage: "rosette")
                .font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], spacing: 10) {
                ForEach(badges) { b in
                    VStack(spacing: 4) {
                        Image(systemName: b.systemImage)
                            .font(.title2)
                            .foregroundStyle(b.earnedOn != nil ? Color.accentColor : Color.secondary.opacity(0.35))
                        Text(b.title)
                            .font(.caption2.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(b.earnedOn != nil ? .primary : .secondary)
                        if let d = b.earnedOn {
                            Text(d.formatted(.dateTime.month(.abbreviated).day()))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(b.earnedOn.map { "\(b.title), earned \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "\(b.title), not earned yet")
                }
            }
        }
        .cardStyle()
    }
}
