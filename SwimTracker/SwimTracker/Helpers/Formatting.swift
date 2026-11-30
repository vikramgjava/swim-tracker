import SwiftUI

// MARK: - Helper Functions

func hrZoneColor(_ bpm: Int) -> Color {
    switch bpm {
    case ..<120: return .blue
    case 120..<150: return .green
    case 150..<170: return .orange
    default: return .red
    }
}

func hrZoneLabel(_ bpm: Int) -> String {
    switch bpm {
    case ..<120: return "Recovery"
    case 120..<150: return "Aerobic"
    case 150..<170: return "Threshold"
    default: return "Max Effort"
    }
}

func swolfColor(_ swolf: Int) -> Color {
    switch swolf {
    case ..<35: return .blue
    case 35...45: return .green
    default: return .orange
    }
}

func swolfLabel(_ swolf: Int) -> String {
    switch swolf {
    case ..<35: return "Excellent"
    case 35...45: return "Good"
    default: return "Needs Work"
    }
}

func formatPace(_ minutesPer100m: Double) -> String {
    let totalSeconds = Int(minutesPer100m * 60)
    let minutes = totalSeconds / 60
    let seconds = totalSeconds % 60
    return String(format: "%d:%02d", minutes, seconds)
}
