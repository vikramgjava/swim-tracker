import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// "Export for Claude" and "Import plan": a JSON file bridge so Claude on a Mac (through the local MCP server in
/// tools/swim-mcp) can read your training data and write a plan back. Format documented in tools/swim-mcp/README.md.
enum ClaudeBridge {
    static let exportFormat = "swimtracker-export"
    static let planFormat = "swimtracker-plan"
    static let version = 1

    // MARK: Export

    @MainActor
    static func exportJSON(context: ModelContext, now: Date = .now) throws -> Data {
        let profile = ProfileStore.shared.profile
        let sessions = try context.fetch(FetchDescriptor<SwimSession>(sortBy: [SortDescriptor(\.date)]))
        let workouts = try context.fetch(FetchDescriptor<Workout>(sortBy: [SortDescriptor(\.scheduledDate)]))
        let phases = SeasonPlanStore.fetch(context)
        let notes = try context.fetch(FetchDescriptor<CoachNote>(sortBy: [SortDescriptor(\.createdAt)]))
        let iso = CoachPromptBuilder.iso
        let stamp = ISO8601DateFormatter()
        stamp.timeZone = .current // local times with offset, so a 6 pm swim stays on its own day
        let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(sessions, workouts: workouts), workouts: workouts.map(WorkoutPoint.init),
                                             profile: profile, phases: phases.map(\.snapshot), today: now)
        let raceDay = RaceDayCheck.make(swims: sessions.map(MilestoneSwim.init), snapshot: snapshot, profile: profile,
                                        phases: phases.map(\.snapshot), today: now)

        var root: [String: Any] = [
            "format": exportFormat,
            "version": version,
            "exportedAt": stamp.string(from: now),
            "units": "yards, minutes, seconds",
            "profile": [
                "eventName": profile.eventName,
                "eventDate": iso(profile.eventDate),
                "eventDistanceMiles": profile.eventDistanceMiles,
                "cutoffMinutesPerMile": profile.qualifyingMinutesPerMile,
                "goalDistanceYards": profile.goalDistance,
                "goalDate": iso(profile.goalDate),
                "seasonStart": iso(profile.seasonStart),
                "pool": "\(profile.poolLength) \(profile.poolUnit.rawValue)",
                "swimDaysPerWeek": profile.swimDaysPerWeek,
                "preferredSwimDays": profile.preferredSwimDays.map { AthleteProfile.weekdayName($0) },
                "strengthDays": profile.strengthDays.map { AthleteProfile.weekdayName($0) },
                "heavyLegDays": profile.heavyLegDays.map { AthleteProfile.weekdayName($0) },
                "keptWeekRule": "\(profile.minimumWeekSwims) swims of \(SwimCount.ruleText(profile)); one of them must be the week's longer swim",
                "swimDaysAreFlexible": true,
                "startingEstimateYards": profile.currentLongestOverride as Any? ?? NSNull(),
                "about": profile.athleteNotes
            ] as [String: Any],
            "seasonPlan": phases.map { p in
                ["phase": p.name, "start": iso(p.startDate), "end": iso(p.endDate), "focus": p.focus,
                 "milestone": p.milestone, "milestoneMet": p.milestoneMet] as [String: Any]
            },
            "workouts": workouts.map { w in
                [
                    "id": w.id.uuidString, "date": iso(w.scheduledDate), "title": w.title, "focus": w.focus,
                    "effort": w.effortLevel, "source": w.source ?? "coach", "completed": w.isCompleted,
                    "totalYards": w.actualTotalDistance, "shortVersion": w.shortVersion ?? "", "notes": w.notesWithoutShortVersion ?? "",
                    "sets": w.sets.map { ["type": $0.type, "reps": $0.reps, "distance": $0.distance, "rest": $0.rest, "instructions": $0.instructions] as [String: Any] }
                ] as [String: Any]
            },
            "sessions": zip(sessions, SessionPoint.points(sessions, workouts: workouts)).map { s, point in
                var d: [String: Any] = [
                    "date": stamp.string(from: s.date), "day": iso(s.date), "distanceYards": Int(s.distance), "minutes": Int(s.duration),
                    "effort": s.difficulty, "longestContinuousYards": Int(s.longestContinuousDistance),
                    "openWater": s.isOpenWaterSwim, "timedTest": s.isTimeTrial ?? false,
                    "stopReasons": StopReason.parse(s.stopReason).map(\.rawValue).sorted(), "notes": s.notes,
                    "fromAppleWatch": s.healthKitId != nil
                ]
                if let m = s.longestSingleSet { d["longestContinuousMinutes"] = (m.duration / 60 * 10).rounded() / 10 }
                if let planned = point.plannedYards { d["plannedYards"] = Int(planned) }
                if let long = point.isLongSwim { d["didLongerSwim"] = long }
                if let t = s.waterTemperatureF { d["waterTempF"] = Int(t) }
                if let data = s.detailedData {
                    d["sets"] = data.sets.map { set in
                        ["yards": Int(set.totalDistance), "seconds": Int(set.totalDuration), "restAfterSeconds": Int(set.restAfter),
                         "stroke": set.strokeType, "avgHeartRate": set.averageHeartRate as Any? ?? NSNull(),
                         "avgSwolf": set.averageSWOLF.map { Int($0) } as Any? ?? NSNull()] as [String: Any]
                    }
                }
                if let a = s.analysis {
                    d["coachReview"] = ["score": a.performanceScore, "summary": a.planSummary ?? "", "recommendation": a.recommendation]
                }
                return d
            },
            "strengthSessions": StrengthStore.shared.sessions.map { ["date": stamp.string(from: $0.date), "minutes": Int($0.minutes)] },
            "coachNotes": notes.map { ["date": iso($0.createdAt), "category": $0.category, "text": $0.text] },
            "stats": [
                "currentLevelYards": snapshot.projection.currentLevel.map { Int($0) } as Any? ?? NSNull(),
                "weeklyGainYards": snapshot.projection.weeklyGain.map { Int($0) } as Any? ?? NSNull(),
                "planExpectsNowYards": Int(snapshot.projection.expectedNow),
                "onTrackVerdict": "\(raceDay.verdict.label). \(raceDay.headline) \(raceDay.detail)",
                "status": "\(raceDay.verdict)",
                "projection": raceDay.verdict == .tooEarly ? raceDay.sentence : snapshot.projection.summary(goal: profile.goalDistance),
                "keptWeeks": snapshot.metrics.keptWeeksTotal,
                "keptStreak": snapshot.metrics.keptStreak,
                "daysSinceLastSwim": snapshot.metrics.daysSinceLastSwim as Any? ?? NSNull()
            ] as [String: Any]
        ]
        root["readme"] = "Exported from SwimTracker. Write a plan back with the swimtracker-plan format (see tools/swim-mcp/README.md)."
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    // MARK: Import

    struct PlanPreview {
        var workouts: [Workout]
        var phaseNames: [String]
        var phaseSpecs: [PhaseSpec]?
        var replaceFuture: Bool
        var note: String?

        /// From the first planned day to the end of the last one.
        var dateRange: Range<Date>? {
            let cal = Calendar.current
            guard let first = workouts.map(\.scheduledDate).min(), let last = workouts.map(\.scheduledDate).max(),
                  let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: last)) else { return nil }
            return cal.startOfDay(for: first)..<end
        }
    }

    enum ImportError: LocalizedError {
        case notAPlan, wrongVersion(Int), planRejected(String)
        var errorDescription: String? {
            switch self {
            case .notAPlan: return "That file isn't a SwimTracker plan (format \"\(ClaudeBridge.planFormat)\")."
            case .wrongVersion(let v): return "This plan file is version \(v); this app reads version \(ClaudeBridge.version)."
            case .planRejected(let why): return "The season plan changes were rejected: \(why)"
            }
        }
    }

    /// Parses a plan file without changing anything.
    @MainActor
    static func preview(planData: Data, phases: [PhaseSpec], today: Date = .now) throws -> PlanPreview {
        guard let root = try JSONSerialization.jsonObject(with: planData) as? [String: Any],
              root["format"] as? String == planFormat else { throw ImportError.notAPlan }
        let v = (root["version"] as? Int) ?? 0
        guard v == version else { throw ImportError.wrongVersion(v) }
        let workouts = AnthropicService.parseWorkouts(input: ["workouts": root["workouts"] ?? []], today: today)
        workouts.forEach { $0.source = WorkoutSource.coach.rawValue }
        var specs: [PhaseSpec]?
        var names: [String] = []
        if let changes = root["seasonPlan"] as? [[String: Any]], !changes.isEmpty {
            switch AnthropicService.applyPlanChanges(changes, to: phases) {
            case .success(let (s, n)): specs = s; names = n
            case .failure(let why): throw ImportError.planRejected(why)
            }
        }
        return PlanPreview(workouts: workouts, phaseNames: names, phaseSpecs: specs,
                           replaceFuture: (root["replaceFutureWorkouts"] as? Bool) ?? true, note: (root["note"] as? String).map { String($0.prefix(500)) })
    }

    /// Applies a previewed plan: replaces future not-done workouts (if asked) and updates phases.
    @MainActor
    static func apply(_ preview: PlanPreview, context: ModelContext, today: Date = .now) throws {
        if preview.replaceFuture, let range = preview.dateRange {
            // Only the days the plan covers are replaced; workouts outside that range are kept.
            let start = range.lowerBound, end = range.upperBound
            for w in try context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { !$0.isCompleted && $0.scheduledDate >= start && $0.scheduledDate < end })) {
                context.delete(w)
            }
        }
        for w in preview.workouts { context.insert(w) }
        if let specs = preview.phaseSpecs {
            let phases = SeasonPlanStore.fetch(context)
            for spec in specs {
                guard let p = phases.first(where: { $0.order == spec.order }) else { continue }
                p.startDate = spec.startDate; p.endDate = spec.endDate; p.focus = spec.focus
                p.milestone = spec.milestone; p.milestoneMet = spec.milestoneMet; p.updatedAt = .now
            }
        }
        try context.save()
    }
}

/// A file for the share sheet.
struct ExportFile: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.data }
            .suggestedFileName { _ in "swimtracker-export.json" }
    }
}

// MARK: - Settings section and import preview

struct ClaudeBridgeSection: View {
    @Environment(\.modelContext) private var modelContext
    @State private var exportFile: ExportFile?
    @State private var showImporter = false
    @State private var preview: ClaudeBridge.PlanPreview?
    @State private var error: String?

    var body: some View {
        Section {
            if let exportFile {
                ShareLink(item: exportFile, preview: SharePreview("SwimTracker export")) {
                    Label("Share Export File", systemImage: "square.and.arrow.up")
                }
            } else {
                Button {
                    do { exportFile = ExportFile(data: try ClaudeBridge.exportJSON(context: modelContext)) }
                    catch { self.error = error.localizedDescription }
                } label: {
                    Label("Export for Claude", systemImage: "doc.badge.arrow.up")
                }
            }
            Button {
                showImporter = true
            } label: {
                Label("Import Plan from File", systemImage: "square.and.arrow.down")
            }
        } header: {
            Text("Claude on Your Mac")
        } footer: {
            Text("Export your plan, swims, check-ins and notes as one file (no API key inside). Save it to iCloud Drive or AirDrop it, and use it with the SwimTracker MCP server. Import a plan file Claude writes; you see a preview before anything changes.")
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                preview = try ClaudeBridge.preview(planData: data, phases: SeasonPlanStore.fetch(modelContext).map(\.snapshot))
            } catch {
                self.error = error.localizedDescription
            }
        }
        .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            if let preview {
                PlanImportPreview(preview: preview) {
                    // Clear first so a second tap during the dismiss animation can't apply twice.
                    guard let toApply = self.preview else { return }
                    self.preview = nil
                    do {
                        try ClaudeBridge.apply(toApply, context: modelContext)
                        Haptics.success()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
        }
        .alert("Couldn't Use That File", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }
}

struct PlanImportPreview: View {
    @Environment(\.dismiss) private var dismiss
    let preview: ClaudeBridge.PlanPreview
    var onApply: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if let note = preview.note, !note.isEmpty {
                    Section { Text(note) }
                }
                Section {
                    ForEach(preview.workouts, id: \.id) { w in
                        WorkoutRow(workout: w)
                    }
                } header: {
                    Text("\(preview.workouts.count) workout\(preview.workouts.count == 1 ? "" : "s")")
                } footer: {
                    if preview.replaceFuture, let r = preview.dateRange {
                        Text("These replace your not-yet-done workouts from \(r.lowerBound.formatted(.dateTime.month(.abbreviated).day())) to \(r.upperBound.addingTimeInterval(-1).formatted(.dateTime.month(.abbreviated).day())). Other days are kept.")
                    } else {
                        Text("These are added alongside your current plan.")
                    }
                }
                if !preview.phaseNames.isEmpty {
                    Section("Season plan changes") {
                        ForEach(preview.phaseSpecs ?? []) { p in
                            LabeledContent(p.name, value: "\(p.startDate.formatted(.dateTime.month(.abbreviated).day())) – \(p.endDate.formatted(.dateTime.month(.abbreviated).day()))")
                        }
                    }
                }
            }
            .navigationTitle("Import Plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply", action: onApply) }
            }
        }
    }
}
