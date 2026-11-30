import SwiftUI

/// "Did I keep the week?" card: swims this week, planned vs done, streak and recent weeks.
struct ConsistencyCard: View {
    let metrics: TrainingMetrics
    let profile: AthleteProfile
    var phaseName: String?
    var weekWorkouts: [Workout] = []
    var weekSessions: [SwimSession] = []
    var onAskCoach: ((String) -> Void)?

    private var week: WeekRecord? { metrics.currentWeek }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label("This Week", systemImage: "calendar")
                    .font(.headline)
                Spacer()
                if let phaseName {
                    Text(phaseName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            WeekStrip(workouts: weekWorkouts, sessions: weekSessions, profile: profile)
            HStack {
                Spacer()
                Text("\(week?.swims ?? 0) of \(profile.swimDaysPerWeek) swims")
                    .font(.subheadline.weight(.semibold))
            }

            Text(keptMessage)
                .font(.subheadline)
                .foregroundStyle(isKept ? .green : .secondary)

            Divider()

            HStack(alignment: .top, spacing: 0) {
                stat(title: "Streak", value: "\(metrics.keptStreak)", unit: metrics.keptStreak == 1 ? "week" : "weeks", systemImage: "flame.fill", tint: .orange)
                stat(title: "Kept", value: "\(metrics.keptWeeksTotal)", unit: "of \(max(metrics.completeWeeks + 1, 1))", systemImage: "checkmark.seal.fill", tint: .green)
                stat(title: "Planned", value: "\(week?.completedWorkouts ?? 0)/\(week?.plannedWorkouts ?? 0)", unit: "done", systemImage: "list.bullet.clipboard", tint: .blue)
            }

            if !metrics.recentWeeks.isEmpty {
                recentWeeksStrip
            }

            if metrics.advice != .onTrack {
                adviceBanner
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var isKept: Bool { week?.kept ?? false }

    private var keptMessage: String {
        guard let week else { return "Your season hasn't started yet." }
        if week.kept { return "Week kept. Anything more is a bonus." }
        let needed = max(profile.minimumWeekSwims - week.qualifyingSwims, 0)
        return needed == 1
            ? "1 more swim of \(profile.minimumSwimMinutes)+ minutes keeps this week."
            : "\(needed) more swims of \(profile.minimumSwimMinutes)+ minutes keep this week."
    }

    private var swimDots: some View {
        let done = week?.swims ?? 0
        let target = max(profile.swimDaysPerWeek, done)
        return HStack(spacing: 10) {
            ForEach(0..<target, id: \.self) { i in
                Image(systemName: i < done ? "drop.fill" : "drop")
                    .font(.title2)
                    .foregroundStyle(i < done ? Color.accentColor : Color.secondary.opacity(0.6))
            }
            Spacer()
            Text("\(done) of \(profile.swimDaysPerWeek) swims")
                .font(.subheadline.weight(.semibold))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(done) of \(profile.swimDaysPerWeek) swims this week")
    }

    private func stat(title: String, value: String, unit: String, systemImage: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
            Text("\(title) · \(unit)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value) \(unit)")
    }

    private var recentWeeksStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Last \(metrics.recentWeeks.count) weeks")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(metrics.recentWeeks, id: \.weekNumber) { w in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(w.kept ? Color.green : Color(.tertiarySystemFill))
                        .frame(height: 22)
                        .overlay {
                            Text("\(w.swims)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(w.kept ? .white : .secondary)
                        }
                        .accessibilityLabel("Week of \(w.weekStart.formatted(.dateTime.month().day())): \(w.swims) swims, \(w.kept ? "kept" : "not kept")")
                }
            }
        }
    }

    private var adviceBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(metrics.advice.summary, systemImage: "arrow.uturn.backward.circle.fill")
                .font(.subheadline)
            if let suggested = metrics.suggestedLongSwim {
                Text("Suggested long swim: about \(Int(suggested)) yd.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let onAskCoach {
                Button("Re-plan with the Coach") {
                    onAskCoach("I've missed some training. Please re-plan my next week using the missed-week rules.")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
