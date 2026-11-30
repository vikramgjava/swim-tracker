import Foundation

/// Why the swimmer stopped or rested. Stored on `SwimSession.stopReason` as comma-separated raw values.
enum StopReason: String, CaseIterable, Identifiable {
    case breath, arms, legs, boredom, time, other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .breath: return "Breath"
        case .arms: return "Arms"
        case .legs: return "Legs"
        case .boredom: return "Boredom"
        case .time: return "Time"
        case .other: return "Other"
        }
    }

    var systemImage: String {
        switch self {
        case .breath: return "wind"
        case .arms: return "figure.arms.open"
        case .legs: return "figure.walk"
        case .boredom: return "zzz"
        case .time: return "clock"
        case .other: return "ellipsis.circle"
        }
    }

    static func parse(_ stored: String?) -> Set<StopReason> {
        guard let stored, !stored.isEmpty else { return [] }
        return Set(stored.split(separator: ",").compactMap { StopReason(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
    }

    static func encode(_ reasons: Set<StopReason>) -> String? {
        guard !reasons.isEmpty else { return nil }
        return allCases.filter { reasons.contains($0) }.map(\.rawValue).joined(separator: ",")
    }

    /// Human-readable list for prompts and UI, e.g. "Breath, Boredom".
    static func describe(_ stored: String?) -> String? {
        let set = parse(stored)
        guard !set.isEmpty else { return nil }
        return allCases.filter { set.contains($0) }.map(\.label).joined(separator: ", ")
    }
}
