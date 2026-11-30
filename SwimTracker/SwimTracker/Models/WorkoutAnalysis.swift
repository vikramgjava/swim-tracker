import Foundation

struct WorkoutAnalysis: Codable {
    var performanceScore: Int           // 1-10, how well the swim matched the plan
    var insights: [String]              // 3-4 key observations from the AI
    var recommendation: String          // What to focus on next
    var swolfTrend: String             // "improving", "declining", or "stable"
    var paceTrend: String              // "faster", "slower", or "consistent"
    var effortVsPerformance: String    // "efficient", "hard_but_slow", or "easy_cruise"

    // Plan-based scoring (added later; optional so older saved analyses still decode)
    var planCompletion: String?        // "completed", "partial", "short_version", "unplanned"
    var planSummary: String?           // one sentence comparing the swim with the planned workout
    var continuousMinutes: Double?     // longest continuous swim in minutes, computed by the app
    var restMinutes: Double?           // total rest taken between sets, computed by the app

    var planCompletionLabel: String? {
        switch planCompletion {
        case "completed": return "Completed as planned"
        case "partial": return "Partly completed"
        case "short_version": return "Short version done"
        case "unplanned": return "Unplanned swim"
        default: return nil
        }
    }
}
