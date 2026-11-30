import SwiftUI
import Charts

/// Statistics → Technique: takeaway cards instead of raw plots.
struct TechniqueSection: View {
    let sessions: [SwimSession]
    @State private var allTime = false

    private var profile: AthleteProfile { ProfileStore.shared.profile }
    private var poolYards: Double { profile.poolUnit == .yards ? Double(profile.poolLength) : Double(profile.poolLength) * 1.09361 }

    var body: some View {
        let start = allTime ? (sessions.map(\.date).min() ?? profile.seasonStart) : profile.seasonStart
        let swims = sessions.filter { $0.date >= start }.compactMap(TechniqueAnalytics.SwimData.init)
        let now = Date.now
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Technique")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Range", selection: $allTime) {
                    Text("Season").tag(false)
                    Text("All time").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 200)
            }
            Text("From Apple Watch laps. Only \(Int(profile.poolLength))-\(profile.poolUnit.shortLabel) pool laps are compared, so a pool change doesn't look like progress.")
                .font(.caption)
                .foregroundStyle(.secondary)

            let spl = TechniqueAnalytics.weekly(swims.compactMap { s in TechniqueAnalytics.strokesPerLength(s, poolYards: poolYards).map { (s.date, $0) } }, from: start, to: now)
            TakeawayCard(title: "Strokes per length", series: spl, lowerIsBetter: true, format: { String(format: "%.1f", $0) },
                         headline: { "\(String(format: "%.1f", $0)) freestyle strokes per length" },
                         action: "Fewer strokes at the same pace means a longer, easier stroke. Count one length per set.",
                         needed: 3, have: swims.filter { TechniqueAnalytics.strokesPerLength($0, poolYards: poolYards) != nil }.count)

            let fade = TechniqueAnalytics.weekly(swims.compactMap { s in TechniqueAnalytics.paceFade(s).map { (s.date, $0) } }, from: start, to: now)
            TakeawayCard(title: "Pace fade in your longest swim", series: fade, lowerIsBetter: true, format: { String(format: "%+.0f%%", $0) },
                         headline: { $0 > 0 ? "Last third \(Int($0.rounded()))% slower than the first" : "Even or faster finish (\(Int($0.rounded()))%)" },
                         action: "For a long crossing, start slower and finish even. Aim for under 5%.",
                         needed: 3, have: swims.filter { TechniqueAnalytics.paceFade($0) != nil }.count)

            let free = TechniqueAnalytics.weekly(swims.compactMap { s in TechniqueAnalytics.freestyleShare(s).map { (s.date, $0) } }, from: start, to: now)
            TakeawayCard(title: "Freestyle share", series: free, lowerIsBetter: false, format: { "\(Int($0.rounded()))%" },
                         headline: { "\(Int($0.rounded()))% of yards freestyle" },
                         action: "The crossing is freestyle. Raise this a little each week; breaststroke breaks are fine.",
                         needed: 3, have: swims.filter { TechniqueAnalytics.freestyleShare($0) != nil }.count)

            let swimShare = TechniqueAnalytics.weekly(swims.compactMap { s in TechniqueAnalytics.swimShare(s).map { (s.date, $0) } }, from: start, to: now)
            TakeawayCard(title: "Swimming vs resting", series: swimShare, lowerIsBetter: false, format: { "\(Int($0.rounded()))%" },
                         headline: { "Swimming \(Int($0.rounded()))% of the session" },
                         action: "Shorter rests build endurance. Trim 5 s off rests before adding distance.",
                         needed: 3, have: swims.filter { TechniqueAnalytics.swimShare($0) != nil }.count)

            ZoneCard(swims: swims.filter { $0.date >= (Calendar.current.date(byAdding: .day, value: -28, to: now) ?? now) })
        }
        .padding(.horizontal)
    }
}

struct TakeawayCard: View {
    let title: String
    let series: [TechniqueAnalytics.WeekValue]
    let lowerIsBetter: Bool
    let format: (Double) -> String
    let headline: (Double) -> String
    let action: String
    let needed: Int
    let have: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if have < needed {
                Text("Log \(needed - have) more Apple Watch swim\(needed - have == 1 ? "" : "s") with lap data to unlock this.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let c = TechniqueAnalytics.change(series) {
                Text(headline(c.current))
                    .font(.headline)
                if let d = c.delta, abs(d) > 0.05 {
                    let good = lowerIsBetter ? d < 0 : d > 0
                    Label("\(d > 0 ? "+" : "−")\(format(abs(d)).replacingOccurrences(of: "+", with: "")) vs previous 4 weeks",
                          systemImage: d > 0 ? "arrow.up.right" : "arrow.down.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(good ? .green : .orange)
                }
                let runs = TechniqueAnalytics.runs(series)
                Chart {
                    ForEach(Array(runs.enumerated()), id: \.offset) { i, run in
                        ForEach(run, id: \.week) { v in
                            LineMark(x: .value("Week", v.week), y: .value("Value", v.value ?? 0), series: .value("Run", i))
                                .interpolationMethod(.monotone)
                                .foregroundStyle(Color.accentColor)
                            PointMark(x: .value("Week", v.week), y: .value("Value", v.value ?? 0))
                                .symbolSize(14)
                                .foregroundStyle(Color.accentColor.opacity(0.5))
                        }
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false, reversed: false))
                .chartXAxis { AxisMarks(values: .stride(by: .month)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.month(.abbreviated)) } }
                .frame(height: 110)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("\(title) by week")
                Text(action)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("No data in this range yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct ZoneCard: View {
    let swims: [TechniqueAnalytics.SwimData]

    var body: some View {
        let zones = TechniqueAnalytics.zoneMinutes(swims)
        let order = ["Recovery", "Aerobic", "Threshold", "Max Effort"]
        let total = zones.values.reduce(0, +)
        VStack(alignment: .leading, spacing: 8) {
            Text("Heart-rate zones, last 4 weeks")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if total < 5 {
                Text("Needs Apple Watch swims with heart rate in the last 4 weeks.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                let aerobic = (zones["Recovery"] ?? 0) + (zones["Aerobic"] ?? 0)
                Text("\(Int((aerobic / total * 100).rounded()))% easy or aerobic")
                    .font(.headline)
                Chart(order, id: \.self) { z in
                    BarMark(x: .value("Minutes", zones[z] ?? 0), y: .value("Zone", z))
                        .foregroundStyle(by: .value("Zone", z))
                }
                .chartForegroundStyleScale(["Recovery": Color.blue, "Aerobic": Color.green, "Threshold": Color.orange, "Max Effort": Color.red])
                .chartLegend(.hidden)
                .chartXAxisLabel("minutes")
                .frame(height: 120)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel("Minutes in each heart rate zone")
                Text("Most endurance work should feel aerobic: you could speak a short sentence at the wall.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
