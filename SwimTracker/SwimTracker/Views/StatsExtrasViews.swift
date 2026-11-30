import SwiftUI
import SwiftData
import Charts

// MARK: - Best pace by distance

struct PaceCurveChart: View {
    let points: [PaceCurve.Point]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Best pace by distance").font(.subheadline.weight(.semibold))
            if points.isEmpty {
                Text("Needs Apple Watch swims with lengths. Each distance needs one non-stop effort at least that long.")
                    .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            } else {
                Chart(points) { p in
                    LineMark(x: .value("Distance", "\(p.distance == 1760 ? "Mile" : p.distance.formatted())"),
                             y: .value("Pace", p.secondsPer100 / 60), series: .value("Window", p.window))
                        .foregroundStyle(by: .value("Window", p.window))
                    PointMark(x: .value("Distance", "\(p.distance == 1760 ? "Mile" : p.distance.formatted())"), y: .value("Pace", p.secondsPer100 / 60))
                        .foregroundStyle(by: .value("Window", p.window))
                        .annotation(position: .top) {
                            if p.window == "All time" { Text(formatPace(p.secondsPer100 / 60)).font(.caption2).monospacedDigit().foregroundStyle(.secondary) }
                        }
                }
                .chartForegroundStyleScale(["All time": Color.gray, "Last 4 weeks": Color.accentColor])
                .chartXScale(domain: ["100", "500", "1,000", "Mile"])
                .chartYScale(domain: .automatic(includesZero: false, reversed: true))
                .chartYAxis {
                    AxisMarks { v in
                        AxisGridLine()
                        AxisValueLabel { if let m = v.as(Double.self) { Text(formatPace(m)) } }
                    }
                }
                .frame(height: 170)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel(points.map { "\($0.window), \($0.distance) yards: \(formatPace($0.secondsPer100 / 60)) per 100" }.joined(separator: ". "))
                Text(PaceCurve.takeaway(points)).font(.footnote).foregroundStyle(.secondary)
                Text("Pace per 100 yd from non-stop stretches of Apple Watch lengths; higher is faster. A gap means no effort that long yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Threshold pace

struct ThresholdPaceChart: View {
    let series: [ThresholdPace.Point]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Threshold pace from test swims").font(.subheadline.weight(.semibold))
            if series.count >= 2 {
                Chart(series) { p in
                    LineMark(x: .value("Date", p.date), y: .value("Pace", p.secondsPer100 / 60)).foregroundStyle(.orange)
                    PointMark(x: .value("Date", p.date), y: .value("Pace", p.secondsPer100 / 60)).foregroundStyle(.orange)
                }
                .chartYScale(domain: .automatic(includesZero: false, reversed: true))
                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let m = v.as(Double.self) { Text(formatPace(m)) } } } }
                .frame(height: 140)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("Threshold pace over time")
            }
            Text(ThresholdPace.takeaway(series)).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            if series.count < 2 {
                Text("The plan schedules a test every fourth week. A trend line appears after the second test.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Race-pace readiness

struct RacePaceCard: View {
    let result: RacePaceReadiness.Result

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("At race pace").font(.subheadline.weight(.semibold))
                Spacer()
                Text("cut-off \(formatPace(result.cutoffSecondsPer100 / 60))/100").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(Int(result.yards).formatted()) yd")
                    .font(.title2.weight(.bold)).fontDesign(.rounded).monospacedDigit()
                Text("of \(Int(result.raceYards).formatted()) yd race").foregroundStyle(.secondary)
            }
            ProgressView(value: result.fraction)
                .tint(result.fraction >= 1 ? Color.good : .accentColor)
            Text(result.yards > 0
                 ? "Longest non-stop stretch at or faster than the cut-off pace\(result.date.map { ", \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? "")."
                 : "No non-stop stretch at the cut-off pace yet. Needs Apple Watch lengths or a timed test.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - When swims happen

struct SwimTimingCard: View {
    let grid: [Int: [Int]]
    let reliability: [SwimTiming.DayReliability]

    var body: some View {
        let maxCount = max(grid.values.flatMap { $0 }.max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 10) {
            Text("When you swim").font(.subheadline.weight(.semibold))
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Text("")
                    ForEach(1...7, id: \.self) { w in
                        Text(AthleteProfile.weekdayName(w, short: true)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                ForEach(0..<4, id: \.self) { slot in
                    GridRow {
                        Text(SwimTiming.slots[slot]).font(.caption2).foregroundStyle(.secondary).gridColumnAlignment(.leading)
                        ForEach(1...7, id: \.self) { w in
                            let n = grid[w]?[slot] ?? 0
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(n == 0 ? Color(.systemGray5) : Color.blue.opacity(0.25 + 0.75 * Double(n) / Double(maxCount)))
                                .frame(height: 26)
                                .overlay { if n > 0 { Text("\(n)").font(.caption2.weight(.semibold)).foregroundStyle(n * 2 > maxCount ? .white : .primary) } }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SwimTiming.takeaway(grid: grid, reliability: reliability))
            let rated = reliability.filter { $0.planned > 0 }
            if !rated.isEmpty {
                HStack(spacing: 4) {
                    Text("Done").font(.caption2).foregroundStyle(.secondary).frame(width: 58, alignment: .leading)
                    ForEach(1...7, id: \.self) { w in
                        let r = reliability.first { $0.weekday == w }
                        Text(r.map { $0.planned > 0 ? "\($0.done)/\($0.planned)" : "–" } ?? "–")
                            .font(.caption2).monospacedDigit()
                            .foregroundStyle((r?.planned ?? 0) >= 3 && (r?.rate ?? 1) < 0.6 ? Color.behind : .secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            Text(SwimTiming.takeaway(grid: grid, reliability: reliability)).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Compare with a similar swim

struct SwimComparisonView: View {
    let session: SwimSession
    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]
    @State private var otherIndex = 0

    private func candidate(_ s: SwimSession, _ i: Int) -> SwimComparison.Candidate {
        SwimComparison.Candidate(id: i, date: s.date, distance: s.distance, setCount: s.detailedData?.sets.count ?? 0, longest: s.longestContinuousDistance)
    }

    private func figures(_ s: SwimSession) -> [SwimComparison.SetFigures] {
        (s.detailedData?.sets ?? []).map { .init(yards: $0.totalDistance, seconds: $0.totalDuration, heartRate: $0.averageHeartRate) }
    }

    var body: some View {
        let all = Array(sessions)
        let me = candidate(session, -1)
        let similar = SwimComparison.similar(to: me, among: all.enumerated().map { candidate($1, $0) })
        List {
            if similar.isEmpty {
                ContentUnavailableView("No similar swim yet", systemImage: "arrow.left.arrow.right",
                                       description: Text("Comparisons need an earlier swim within 30% of this distance."))
            } else {
                Section {
                    Picker("Compare with", selection: $otherIndex) {
                        ForEach(Array(similar.enumerated()), id: \.offset) { i, c in
                            Text("\(c.date.formatted(.dateTime.month(.abbreviated).day().year())) · \(Int(c.distance).formatted()) yd").tag(i)
                        }
                    }
                }
                let other = all[similar[min(otherIndex, similar.count - 1)].id]
                Section {
                    totalsRow("Distance", "\(Int(session.distance).formatted()) yd", "\(Int(other.distance).formatted()) yd")
                    totalsRow("Time", "\(Int(session.duration)) min", "\(Int(other.duration)) min")
                    totalsRow("Longest non-stop", "\(Int(session.longestContinuousDistance).formatted()) yd", "\(Int(other.longestContinuousDistance).formatted()) yd")
                    if let a = session.detailedData?.averagePace, let b = other.detailedData?.averagePace {
                        totalsRow("Average pace", formatPace(a), formatPace(b))
                    }
                    totalsRow("Felt", "\(session.difficulty)/10", "\(other.difficulty)/10")
                } header: {
                    HStack { Text("Swim"); Spacer(); Text("This").frame(width: 80, alignment: .trailing); Text("Then").frame(width: 80, alignment: .trailing) }
                }
                let rows = SwimComparison.rows(figures(session), figures(other))
                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { r in
                            HStack(alignment: .firstTextBaseline) {
                                Text("Set \(r.id + 1)").font(.subheadline)
                                Spacer()
                                setCell(r.a).frame(width: 96, alignment: .trailing)
                                setCell(r.b).frame(width: 96, alignment: .trailing)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    } header: {
                        Text("Set by set (Apple Watch)")
                    } footer: {
                        Text("Sets are matched in order. Pace per 100 yd; heart rate where the wrist reading was good enough.")
                    }
                }
            }
        }
        .navigationTitle("Compare")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func totalsRow(_ title: String, _ a: String, _ b: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(a).monospacedDigit().frame(width: 80, alignment: .trailing)
            Text(b).monospacedDigit().foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private func setCell(_ f: SwimComparison.SetFigures?) -> some View {
        if let f {
            VStack(alignment: .trailing, spacing: 1) {
                Text("\(Int(f.yards).formatted()) yd").font(.subheadline.weight(.medium)).monospacedDigit()
                Text([f.pacePer100.map { formatPace($0 / 60) }, f.heartRate.map { "\($0) bpm" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
        } else {
            Text("–").foregroundStyle(.secondary)
        }
    }
}
