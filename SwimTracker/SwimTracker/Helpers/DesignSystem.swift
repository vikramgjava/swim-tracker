import SwiftUI

/// One set of layout and colour rules shared by every screen.
enum Design {
    static let cardRadius: CGFloat = 16
    static let innerRadius: CGFloat = 12
    static let cardPadding: CGFloat = 16
    static let sectionSpacing: CGFloat = 24
    static let cardSpacing: CGFloat = 12
    static let minTapTarget: CGFloat = 44
}

/// Semantic colours, used the same way everywhere.
extension Color {
    static let cardBackground = Color(.secondarySystemGroupedBackground)
    static let insetBackground = Color(.tertiarySystemGroupedBackground)
}

extension ShapeStyle where Self == Color {
    /// On track, kept, improved.
    static var good: Color { .green }
    /// Behind, slower, needs attention (not dangerous).
    static var behind: Color { .orange }
    /// Warnings: pain, overload, safety.
    static var warning: Color { .red }
}

private struct CardStyle: ViewModifier {
    var padding: CGFloat
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous))
    }
}

private struct InsetStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(12)
            .background(Color.insetBackground, in: RoundedRectangle(cornerRadius: Design.innerRadius, style: .continuous))
    }
}

extension View {
    /// The standard card: full width, 16 pt padding, grouped background, 16 pt continuous corners.
    func cardStyle(padding: CGFloat = Design.cardPadding) -> some View { modifier(CardStyle(padding: padding)) }

    /// A smaller tile inside a card.
    func insetStyle() -> some View { modifier(InsetStyle()) }

    /// Card title: headline weight with an SF Symbol in the accent colour.
    func cardTitle() -> some View { font(.headline).accessibilityAddTraits(.isHeader) }
}

/// Standard card header: symbol + title, optional trailing accessory.
struct CardHeader<Accessory: View>: View {
    let title: String
    let systemImage: String
    var tint: Color = .accentColor
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
            }
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory
        }
    }
}

extension CardHeader where Accessory == EmptyView {
    init(_ title: String, systemImage: String, tint: Color = .accentColor) {
        self.init(title: title, systemImage: systemImage, tint: tint) { EmptyView() }
    }
}

/// App appearance (Settings → Appearance). Stored as "appearance"; the old "isDarkMode" switch is honoured once.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    static let key = "appearance"
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Writes the initial value on first launch of this version: the old switch if it was ever set, otherwise Dark.
    static func migrate(_ defaults: UserDefaults = .standard) {
        guard defaults.string(forKey: key) == nil else { return }
        let value: AppAppearance
        if defaults.object(forKey: "isDarkMode") != nil {
            value = defaults.bool(forKey: "isDarkMode") ? .dark : .light
        } else {
            value = .dark
        }
        defaults.set(value.rawValue, forKey: key)
    }
}

/// A compact chart legend: swatches that match the marks (solid, dashed, symbol).
struct ChartLegend: View {
    enum Mark { case line, dashed, dotted, symbol(String), area }
    struct Item: Identifiable {
        var id: String { label }
        var label: String
        var color: Color
        var mark: Mark = .line
    }
    let items: [Item]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { ForEach(items) { entry($0) } }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: 4) { ForEach(items) { entry($0) } }
        }
        .accessibilityElement(children: .combine)
    }

    private func entry(_ item: Item) -> some View {
        HStack(spacing: 5) {
            swatch(item)
                .frame(width: 18, height: 10)
            Text(item.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func swatch(_ item: Item) -> some View {
        switch item.mark {
        case .line:
            Capsule().fill(item.color).frame(height: 3)
        case .dashed:
            Line().stroke(item.color, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        case .dotted:
            Line().stroke(item.color, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.5, 4]))
        case .symbol(let name):
            Image(systemName: name).font(.caption2).foregroundStyle(item.color)
        case .area:
            RoundedRectangle(cornerRadius: 2).fill(item.color)
        }
    }

    private struct Line: Shape {
        func path(in r: CGRect) -> Path { Path { p in p.move(to: CGPoint(x: 0, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
    }
}
