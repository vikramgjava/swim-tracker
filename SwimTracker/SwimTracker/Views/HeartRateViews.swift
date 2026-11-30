import SwiftUI
import Charts

private let zoneColors: [String: Color] = ["Recovery": .blue, "Aerobic": .green, "Threshold": .orange, "Max Effort": .red]

/// "Heart Rate" section of a swim: average, max, time in zones, and a note when the wrist reading was patchy.
struct HeartRateSection: View {
    let summary: HeartRateSummary

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                stat("Average", "\(summary.average)", hrZoneLabel(summary.average))
                if let max = summary.maximum { stat("Max", "\(max)", hrZoneLabel(max)) }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)

            if summary.isReliable {
                let total = summary.zoneMinutes.values.reduce(0, +)
                if total >= 1 {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Time in zones")
                            .font(.subheadline.weight(.semibold))
                        Chart(HeartRateSummary.zoneOrder, id: \.self) { z in
                            BarMark(x: .value("Minutes", summary.zoneMinutes[z] ?? 0), y: .value("Zone", z))
                                .foregroundStyle(zoneColors[z] ?? .gray)
                                .annotation(position: .trailing, alignment: .leading) {
                                    let m = summary.zoneMinutes[z] ?? 0
                                    if m > 0 {
                                        Text("\(Int(m.rounded())) min")
                                            .font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                        }
                        .chartXAxis(.hidden)
                        .frame(height: 120)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .accessibilityLabel(HeartRateSummary.zoneOrder.map { "\($0) \(Int((summary.zoneMinutes[$0] ?? 0).rounded())) minutes" }.joined(separator: ", "))
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            Text("Heart Rate")
        } footer: {
            if let caveat = summary.caveat {
                Label(caveat, systemImage: "exclamationmark.triangle")
            } else {
                Text("From \(summary.lapsWithReading) of \(summary.laps) lengths with a wrist reading. Zones: under 120 recovery, 120–149 aerobic, 150–169 threshold, 170+ max.")
            }
        }
    }

    private func stat(_ title: String, _ value: String, _ zone: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.title2.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(summary.isReliable ? .primary : .secondary)
                Text("bpm")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(zone)
                .font(.caption)
                .foregroundStyle(zoneColors[zone] ?? .secondary)
        }
    }
}

/// Small heart-rate trend card for "Am I getting fitter?".
struct HeartRateTrendCard: View {
    let trend: HeartRateInsights.Trend?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "heart.fill")
                .font(.title3)
                .foregroundStyle(.red)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Heart rate at your usual pace")
                    .font(.subheadline.weight(.semibold))
                Text(HeartRateInsights.takeaway(trend))
                    .font(.subheadline)
                    .foregroundStyle(trend == nil ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let t = trend {
                    Text(t.delta <= -2 ? "Lower heart rate for the same pace means your aerobic fitness is improving."
                         : t.delta >= 2 ? "Higher can mean fatigue, heat or a hard week. Check sleep and strength load."
                         : "From \(t.recentSets + t.priorSets) sets with a good wrist reading.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .cardStyle()
    }
}
