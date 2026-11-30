import Foundation
import SwiftData

enum PhaseKind: String, Codable, CaseIterable, Identifiable {
    case rebuild, base, build, openWater, taper

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rebuild: return "Rebuild"
        case .base: return "Base"
        case .build: return "Build"
        case .openWater: return "Open water"
        case .taper: return "Taper"
        }
    }

    var systemImage: String {
        switch self {
        case .rebuild: return "arrow.counterclockwise"
        case .base: return "square.stack.3d.up"
        case .build: return "chart.line.uptrend.xyaxis"
        case .openWater: return "water.waves"
        case .taper: return "flag.checkered"
        }
    }

    static func from(name: String) -> PhaseKind? {
        let n = name.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "")
        return PhaseKind.allCases.first { $0.rawValue.lowercased() == n || $0.displayName.lowercased().replacingOccurrences(of: " ", with: "") == n }
    }
}

/// One phase of the stored season plan.
@Model
final class SeasonPhase {
    var order: Int = 0
    var kindRaw: String = PhaseKind.rebuild.rawValue
    var name: String = ""
    var startDate: Date = Date.now
    var endDate: Date = Date.now
    var focus: String = ""
    var milestone: String = ""
    var milestoneMet: Bool = false
    var updatedAt: Date = Date.now

    var kind: PhaseKind { PhaseKind(rawValue: kindRaw) ?? .rebuild }

    init(spec: PhaseSpec) {
        self.order = spec.order
        self.kindRaw = spec.kind.rawValue
        self.name = spec.name
        self.startDate = spec.startDate
        self.endDate = spec.endDate
        self.focus = spec.focus
        self.milestone = spec.milestone
        self.updatedAt = .now
    }

    var snapshot: PhaseSpec {
        PhaseSpec(order: order, kind: kind, name: name, startDate: startDate, endDate: endDate,
                  focus: focus, milestone: milestone, milestoneMet: milestoneMet)
    }
}

/// A coach-saved fact about the athlete (injury, preference, what felt hard). Sent with every coach prompt.
@Model
final class CoachNote {
    var id: UUID = UUID()
    var text: String = ""
    var category: String = "general"
    var createdAt: Date = Date.now

    init(text: String, category: String = "general", createdAt: Date = .now) {
        self.id = UUID()
        self.text = text
        self.category = category
        self.createdAt = createdAt
    }
}
