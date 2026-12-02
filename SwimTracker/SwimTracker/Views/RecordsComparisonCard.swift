import SwiftUI

/// Records and totals side by side: last 4 weeks, this season, all time.
struct RecordsComparisonCard: View {
    let comparison: RecordsComparison
    var sessions: [SwimSession] = []
    var suspects: [DataQuality.PoolSuspect] = []
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var openSwim: SwimSession?
    @State private var confirmExclude: (key: String, label: String)?
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if typeSize.isAccessibilitySize {
                ForEach(comparison.records + comparison.totals) { stackedRow($0) }
            } else {
                Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 12) {
                    header("Personal records")
                    ForEach(comparison.records) { gridRow($0) }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    header("Totals")
                    ForEach(comparison.totals) { gridRow($0) }
                }
            }
            if !suspects.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Left out of records and pace charts: pool length looks wrong", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.behind)
                    ForEach(suspects) { sus in
                        Button {
                            openSwim = sessions.first { $0.recordKey == sus.key }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(sus.date.formatted(.dateTime.month(.abbreviated).day().year())).font(.subheadline.weight(.medium))
                                    Text("\(formatPace(sus.pace / 60))/100 vs your usual \(formatPace(sus.usualPace / 60)); \(sus.lengthText)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("Review").font(.subheadline.weight(.semibold))
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .insetStyle()
            }
            Text("Tap a record to open the swim behind it, or to leave it out if it looks wrong. Paces are per 100 yd. Fastest 100/500/1,000 count only non-stop efforts of at least that distance from Apple Watch lengths, leave out lengths that look like a detection glitch, and must be within 25% of your usual pace in the surrounding 8 weeks (timed tests excepted). Best swim pace is a whole swim of 500 yd or more; average pace includes rests.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardStyle()
        .navigationDestination(item: $openSwim) { SessionDetailView(session: $0) }
        .confirmationDialog("Leave this swim out of records and pace statistics?", isPresented: Binding(get: { confirmExclude != nil }, set: { if !$0 { confirmExclude = nil } }),
                            titleVisibility: .visible) {
            Button("Leave It Out", role: .destructive) {
                if let c = confirmExclude { RecordExclusions.exclude(c.key, label: c.label); refresh += 1; Haptics.success() }
            }
        } message: {
            Text("Its yards still count in totals. You can bring it back in Settings → Swims Left Out of Records.")
        }
    }

    private func header(_ title: String) -> some View {
        GridRow {
            Text(title)
                .font(.subheadline.weight(.semibold))
            ForEach(RecordsComparison.Window.allCases) { w in
                Text(w.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private func gridRow(_ row: RecordsComparison.Row) -> some View {
        GridRow {
            Text(row.title)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                if let key = cell.swimKey, let swim = sessions.first(where: { $0.recordKey == key }) {
                    Menu {
                        Button("Open the Swim", systemImage: "arrow.up.right") { openSwim = swim }
                        Button("This Looks Wrong", systemImage: "hand.thumbsdown") {
                            confirmExclude = (key, "\(row.title) \(cell.text), \(swim.date.formatted(date: .abbreviated, time: .omitted))")
                        }
                    } label: {
                        cellView(cell).frame(maxWidth: .infinity, alignment: .trailing).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    cellView(cell)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText(row))
    }

    private func cellView(_ cell: RecordsComparison.Cell) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(cell.text)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(cell.value == nil ? .secondary : .primary)
            if let d = cell.date {
                Text(d.formatted(.dateTime.month(.abbreviated).day()))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let m = cell.marker {
                Text(m)
                    .font(.caption2.weight(cell.isBest ? .semibold : .regular))
                    .foregroundStyle(cell.isBest ? Color.green : .secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private func stackedRow(_ row: RecordsComparison.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.title).font(.headline)
            ForEach(RecordsComparison.Window.allCases) { w in
                let c = row.cells[w.rawValue]
                HStack(alignment: .firstTextBaseline) {
                    Text(w.title).foregroundStyle(.secondary)
                    Spacer()
                    Text([c.text, c.marker].compactMap { $0 }.joined(separator: " · "))
                        .monospacedDigit()
                        .foregroundStyle(c.isBest ? Color.green : .primary)
                        .multilineTextAlignment(.trailing)
                }
                .font(.subheadline)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func accessibilityText(_ row: RecordsComparison.Row) -> String {
        let parts = RecordsComparison.Window.allCases.map { w -> String in
            let c = row.cells[w.rawValue]
            var t = "\(w.title): \(c.value == nil ? "none" : c.text)"
            if let d = c.date { t += " on \(d.formatted(date: .abbreviated, time: .omitted))" }
            if let m = c.marker, c.value != nil { t += ", \(m)" }
            return t
        }
        return "\(row.title). " + parts.joined(separator: ". ")
    }
}
