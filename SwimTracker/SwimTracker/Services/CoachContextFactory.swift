import Foundation
import SwiftData

/// Builds everything the coach is sent with a question, from the store (not from a view), so a question can be
/// answered while the Coach screen is closed.
@MainActor
enum CoachContextFactory {
    static func make(_ ctx: ModelContext, now: Date = .now) -> (swimContext: String, coach: CoachContext) {
        let profile = ProfileStore.shared.profile
        let sessions = (try? ctx.fetch(FetchDescriptor<SwimSession>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        let workouts = (try? ctx.fetch(FetchDescriptor<Workout>(sortBy: [SortDescriptor(\.scheduledDate)]))) ?? []
        let phases = (try? ctx.fetch(FetchDescriptor<SeasonPhase>(sortBy: [SortDescriptor(\.order)]))) ?? []
        let notes = (try? ctx.fetch(FetchDescriptor<CoachNote>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let targets = (try? ctx.fetch(FetchDescriptor<EnduranceTarget>(sortBy: [SortDescriptor(\.weekNumber)]))) ?? []

        let specs = phases.map(\.snapshot)
        let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(sessions, workouts: workouts), workouts: workouts.map(WorkoutPoint.init),
                                             profile: profile, phases: specs)
        let coach = CoachContext(
            profile: profile,
            phases: phases.map(\.snapshot),
            notes: notes.map { CoachNoteSnapshot(text: $0.text, category: $0.category, createdAt: $0.createdAt) },
            metrics: TrainingMetrics.compute(swimSessions: sessions, workouts: workouts, profile: profile),
            strengthSessions: StrengthStore.shared.sessions,
            timeTrials: sessions.filter { $0.isTimeTrial == true }.sorted { $0.date < $1.date }
                .map { (date: $0.date, distance: $0.distance, minutes: $0.duration) },
            projection: snapshot.projection,
            readiness: RaceReadiness.items(swims: sessions.map(MilestoneSwim.init), profile: profile, phases: specs),
            raceDay: RaceDayCheck.make(swims: sessions.map(MilestoneSwim.init), snapshot: snapshot, profile: profile, phases: specs)
        )
        // From the start of the week: a swim whose suggested day has passed can still be done on any day this week.
        let upcoming = workouts.filter { !$0.isCompleted && $0.scheduledDate >= SeasonCalendar.weekStart(for: now) }
        return (swimContext(sessions: sessions, upcoming: upcoming, targets: targets, profile: profile, now: now), coach)
    }

    static func swimContext(sessions: [SwimSession], upcoming: [Workout], targets: [EnduranceTarget], profile: AthleteProfile, now: Date = .now) -> String {
        var parts: [String] = []
        parts.append(historyBlock(sessions: sessions, profile: profile, now: now))

        let recent = sessions.prefix(5)
        if !recent.isEmpty {
            var lines = ["RECENT SWIM SESSIONS:"]
            for s in recent {
                var line = "  \(CoachPromptBuilder.iso(s.date)): \(Int(s.distance)) yd in \(Int(s.duration)) min, felt \(s.difficulty)/10, longest continuous \(Int(s.longestContinuousDistance)) yd"
                if !s.notes.isEmpty { line += " — \(s.notes)" }
                if let reason = StopReason.describe(s.stopReason) { line += ", stopped because of: \(reason)" }
                if s.isOpenWaterSwim { line += ", OPEN WATER" + (s.waterTemperatureF.map { " \(Int($0))°F" } ?? "") }
                if let data = s.detailedData {
                    var details = ["\(data.sets.count) sets: " + data.sets.prefix(12).map { "\(Int($0.totalDistance))" }.joined(separator: "/") + " yd"]
                    if let hr = HeartRateSummary.from(data) {
                        details.append(hr.isReliable ? "HR avg \(hr.average), max \(hr.maximum ?? hr.average)" : "HR patchy (\(hr.lapsWithReading)/\(hr.laps) lengths), ignore")
                    }
                    if let pace = data.averagePace { details.append("avg pace \(formatPace(pace))/100 yd") }
                    let strokes = Set(data.sets.map(\.strokeType)).subtracting(["Unknown"])
                    if !strokes.isEmpty { details.append("strokes: \(strokes.sorted().joined(separator: ", "))") }
                    line += "\n    " + details.joined(separator: "; ")
                }
                lines.append(line)
            }
            parts.append(lines.joined(separator: "\n"))
        }

        if !targets.isEmpty {
            parts.append((["CURRENT ENDURANCE TARGETS (weekly longest continuous swim):"] + targets.suffix(8).map { t in
                "  Week \(t.weekNumber): \(Int(t.targetDistance)) yd" + (t.coachNotes.map { " — \($0)" } ?? "")
            }).joined(separator: "\n"))
        }
        if !upcoming.isEmpty {
            parts.append((["CURRENT UPCOMING WORKOUTS:"] + upcoming.prefix(10).map { w in
                "  \(CoachPromptBuilder.iso(w.scheduledDate)): \(w.title) — \(w.actualTotalDistance) yd, \(w.focus), effort \(w.effortLevel)"
                    + (w.sets.first { $0.type == "Main" }.map { ", main \($0.reps)×\($0.distance)" } ?? "")
            }).joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// Long-term history so the coach can judge the plan's level against what the athlete has done before.
    static func historyBlock(sessions: [SwimSession], profile: AthleteProfile, now: Date = .now) -> String {
        var lines = ["HISTORY (all logged swims):"]
        lines.append("  Swims logged: \(sessions.count), total \(Int(sessions.reduce(0) { $0 + $1.distance }).formatted()) yd")
        let excluded = PaceFilter.excludedKeys(sessions)
        if let best = sessions.filter({ !excluded.contains($0.recordKey) }).max(by: { $0.longestContinuousDistance < $1.longestContinuousDistance }), best.longestContinuousDistance > 0 {
            lines.append("  Best continuous swim ever: \(Int(best.longestContinuousDistance)) yd on \(CoachPromptBuilder.iso(best.date))")
        }
        if let last = sessions.first {
            let days = Calendar.current.dateComponents([.day], from: last.date, to: now).day ?? 0
            lines.append("  Last swim: \(CoachPromptBuilder.iso(last.date)) (\(days) days ago), longest continuous \(Int(last.longestContinuousDistance)) yd")
        }
        if let stated = profile.currentLongestOverride {
            lines.append("  Athlete's own estimate of today's continuous level: \(Int(stated)) yd (the plan starts here unless there is a swim in the last 8 weeks)")
        }
        let tests = ThresholdPace.series(sessions.filter { $0.isTimeTrial == true }.map { ThresholdPace.Test(date: $0.date, distance: $0.distance, minutes: $0.duration) })
        if let t = tests.last {
            let targets = ThresholdPace.targets(threshold: t.secondsPer100)
            lines.append("  Threshold pace from the \(t.distance) yd test on \(CoachPromptBuilder.iso(t.date)): \(formatPace(t.secondsPer100 / 60))/100 yd; set steady repeats near \(formatPace(targets.steady / 60)) and the long swim near \(formatPace(targets.long / 60))")
        }
        lines.append("  Use the best ever only to judge how fast they can rebuild (faster than a beginner), never to raise today's starting level.")
        return lines.joined(separator: "\n")
    }
}
