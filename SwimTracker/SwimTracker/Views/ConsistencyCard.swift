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
            WeekGoals(week: week, profile: profile)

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
        .cardStyle()
    }

    private var isKept: Bool { week?.kept ?? false }

    private var keptMessage: String {
        guard let week else { return "Your season hasn't started yet." }
        if week.kept {
            let planned = WeekPlanner.swimsPerWeek(on: .now, profile: profile)
            return WeekPlanner.isFinalStretch(.now, profile: profile) && week.qualifyingSwims < planned
                ? "Week kept. This close to the event, aim for \(planned) swims."
                : "Week kept. Anything more is a bonus."
        }
        let needed = max(profile.minimumWeekSwims - week.qualifyingSwims, 0)
        if week.longSwimDone == false {
            return needed <= 1
                ? "The longer swim keeps this week. Do it on any day."
                : "\(needed) more swims on any days keep this week, one of them the longer swim."
        }
        return needed == 1
            ? "1 more planned swim, or any swim of \(profile.minimumSwimMinutes)+ minutes, keeps this week. Any day works."
            : "\(needed) more planned swims, or any swims of \(profile.minimumSwimMinutes)+ minutes, keep this week. Any days work."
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

/// The two things that make a week: enough swims, on any days, and one longer one.
struct WeekGoals: View {
    let week: WeekRecord?
    let profile: AthleteProfile
    var today: Date = .now

    var body: some View {
        let swims = week?.qualifyingSwims ?? 0
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { goals(swims) }
            VStack(alignment: .leading, spacing: 6) { goals(swims) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func goals(_ swims: Int) -> some View {
        let finalStretch = WeekPlanner.isFinalStretch(today, profile: profile)
        let target = finalStretch ? WeekPlanner.swimsPerWeek(on: today, profile: profile) : profile.minimumWeekSwims
        goal("\(swims) of \(target)\(finalStretch ? "" : "+") swims", done: swims >= target)
        if let long = week?.longSwimDone {
            goal(long ? "Longer swim done" : "Longer swim to do", done: long)
        }
        if finalStretch {
            let done = (week?.openWaterSwims ?? 0) > 0
            goal(done ? "Open water done" : "Open water to do", done: done)
        }
    }

    private func goal(_ text: String, done: Bool) -> some View {
        // Not a Label: a List lays labels out wider than ViewThatFits measures them, and three goals then wrap.
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? .green : .secondary)
            Text(text)
        }
        .font(.subheadline.weight(.semibold))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityValue(done ? "done" : "not yet")
    }
}
