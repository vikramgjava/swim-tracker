import SwiftUI

/// Records and totals side by side: last 4 weeks, this season, all time.
struct RecordsComparisonCard: View {
    let comparison: RecordsComparison
    @Environment(\.dynamicTypeSize) private var typeSize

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
            Text("Paces are per 100 yd. Fastest 100/500/1,000 count only non-stop efforts of at least that distance from Apple Watch lengths, leaving out lengths that look like a detection glitch (a different length, under 1:00/100 yd, or far faster than the rest of the swim). Best swim pace is a whole swim of 500 yd or more; average pace includes rests.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardStyle()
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
                cellView(cell)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .accessibilityElement(children: .ignore)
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
