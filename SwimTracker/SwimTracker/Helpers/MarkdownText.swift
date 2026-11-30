import SwiftUI

/// Minimal block Markdown for coach text: headings, rules, bullet and numbered lists, paragraphs with inline
/// bold/italic/code/links. Used for old free-text messages and any plain-text answer.
enum MarkdownBlocks {
    enum Block: Equatable {
        case heading(String, level: Int)
        case rule
        case bullet(String)
        case numbered(Int, String)
        case paragraph(String)
    }

    static func parse(_ text: String) -> [Block] {
        var out: [Block] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }) && line.count >= 3 { flush(); out.append(.rule); continue }
            if line.hasPrefix("#") {
                let level = line.prefix { $0 == "#" }.count
                let title = String(line.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                if level <= 6, !title.isEmpty { flush(); out.append(.heading(stripLeadingEmoji(title), level: level)); continue }
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flush(); out.append(.bullet(String(line.dropFirst(2)))); continue
            }
            if let dot = line.firstIndex(of: "."), let n = Int(line[..<dot]), line[line.index(after: dot)...].hasPrefix(" ") {
                flush(); out.append(.numbered(n, String(line[line.index(dot, offsetBy: 2)...]))); continue
            }
            paragraph.append(line)
        }
        flush()
        return out
    }

    /// "🗺 New plan" → "New plan" (emoji headings read as noise in a native UI).
    static func stripLeadingEmoji(_ s: String) -> String {
        var t = Substring(s)
        while let c = t.first, c.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.properties.generalCategory == .otherSymbol }) {
            t = t.dropFirst()
            t = t.drop { $0 == " " || $0 == "\u{FE0F}" }
        }
        return t.isEmpty ? s : String(t)
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    /// Plain text without Markdown markers (for previews, notifications and copying).
    static func plain(_ text: String) -> String {
        parse(text).map { b -> String in
            switch b {
            case .heading(let t, _): return String(inline(t).characters)
            case .rule: return ""
            case .bullet(let t): return "• " + String(inline(t).characters)
            case .numbered(let n, let t): return "\(n). " + String(inline(t).characters)
            case .paragraph(let t): return String(inline(t).characters)
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct MarkdownText: View {
    let text: String
    var lineLimit: Int? = nil

    var body: some View {
        let blocks = MarkdownBlocks.parse(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array((lineLimit.map { Array(blocks.prefix($0)) } ?? blocks).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let t, let level):
                    Text(MarkdownBlocks.inline(t))
                        .font(level <= 2 ? .headline : .subheadline.weight(.semibold))
                        .padding(.top, 2)
                case .rule:
                    Divider()
                case .bullet(let t):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        Text(MarkdownBlocks.inline(t))
                    }
                case .numbered(let n, let t):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(n).").monospacedDigit().foregroundStyle(.secondary)
                        Text(MarkdownBlocks.inline(t))
                    }
                case .paragraph(let t):
                    Text(MarkdownBlocks.inline(t))
                }
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }
}
