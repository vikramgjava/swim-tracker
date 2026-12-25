import SwiftUI
import SwiftData

// MARK: - Coach home

/// The Coach tab: glanceable cards first (verdict, next swim, focus, last swim, adjustments), questions second.
struct CoachHomeView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]
    @Query(sort: \Workout.scheduledDate) private var allWorkouts: [Workout]
    @Query(sort: \SeasonPhase.order) private var phases: [SeasonPhase]

    @State private var showChat = false
    @State private var showKnows = false
    @State private var showSettings = false
    @State private var adjustment: CoachAdjustment?

    private var profile: AthleteProfile { ProfileStore.shared.profile }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(sessions, workouts: allWorkouts), workouts: allWorkouts.map(WorkoutPoint.init),
                                                         profile: profile, phases: phases.map(\.snapshot))
                    let next = WeekPlanner.next(in: allWorkouts)

                    verdictCard(snapshot)
                    NextSwimCard(workout: next, isOptional: next.map { WeekPlanner.optionalSwims(in: allWorkouts, currentWeek: snapshot.metrics.currentWeek, profile: profile).contains($0.id) } ?? false) {
                        try? PlanActions.generateWeek(in: modelContext, sessions: Array(sessions), workouts: allWorkouts, phases: phases)
                    }
                    focusCard(next: next, snapshot: snapshot)
                    if let warning = LoadWarning.message(strength: StrengthStore.shared.sessions, next: next) {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    if let last = sessions.first, last.date >= (Calendar.current.date(byAdding: .day, value: -21, to: .now) ?? .now) {
                        LastSwimReviewCard(session: last, previous: sessions.dropFirst().first, next: next)
                    }
                    if let recap = weeklyRecap(snapshot), recap.swims > 0 || snapshot.metrics.completeWeeks > 0 {
                        WeeklyRecapCard(recap: recap)
                    }
                    adjustCard
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Coach")
            .safeAreaInset(edge: .bottom) { askBar }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showKnows = true } label: { Label("What your coach knows", systemImage: "brain.head.profile") }
                }
            }
            .sheet(isPresented: $showChat) { ChatView() }
            .sheet(isPresented: $showKnows) { CoachKnowsView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(item: $adjustment) { adj in
                AdjustmentSheet(adjustment: adj)
                    .presentationDetents([.medium, .large])
            }
            .onAppear(perform: openChatIfPrompted)
            .onChange(of: AppRouter.shared.pendingCoachPrompt) { openChatIfPrompted() }
        }
    }

    private func weeklyRecap(_ snap: ProgressSnapshot) -> WeeklyRecap? {
        let excluded = PaceFilter.excludedKeys(Array(sessions))
        let records = PersonalRecords.compute(swims: sessions.filter { !excluded.contains($0.recordKey) }.map { s in
            PersonalRecords.Swim(date: s.date, distance: s.distance, minutes: s.duration, longest: s.longestContinuousDistance,
                                 setPaces: (s.detailedData?.sets ?? []).map { (distance: $0.totalDistance, seconds: $0.totalDuration) },
                                 laps: RecordsComparison.Swim(s).sets)
        }, weeks: snap.metrics.seasonWeeks)
        let nextWeekStart = Calendar.current.date(byAdding: .day, value: 7, to: SeasonCalendar.weekStart(for: .now)) ?? .now
        let nextWeekEnd = Calendar.current.date(byAdding: .day, value: 7, to: nextWeekStart) ?? nextWeekStart
        let thisWeekLeft = allWorkouts.filter { !$0.isCompleted && $0.scheduledDate >= SeasonCalendar.weekStart(for: .now) && $0.scheduledDate < nextWeekStart }.count
        let nextWeek = allWorkouts.filter { $0.scheduledDate >= nextWeekStart && $0.scheduledDate < nextWeekEnd }.count
        let planned = nextWeek > 0 ? nextWeek : thisWeekLeft
        return WeeklyRecap.make(swims: sessions.map(MilestoneSwim.init), weeks: snap.metrics.seasonWeeks, records: records, plannedNextWeek: planned)
    }

    private func openChatIfPrompted() {
        if AppRouter.shared.pendingCoachPrompt != nil { showChat = true }
    }

    // MARK: Cards

    private func verdictCard(_ snap: ProgressSnapshot) -> some View {
        let v = CoachVerdict.make(snapshot: snap, sessions: Array(sessions), profile: profile)
        return VStack(alignment: .leading, spacing: 4) {
            Text(v.headline)
                .font(.title3.weight(.bold))
            Text(v.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(v.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func focusCard(next: Workout?, snapshot: ProgressSnapshot) -> some View {
        let week = SeasonCalendar.weekNumber(of: .now, seasonStart: profile.seasonStart)
        let fromWorkout = next?.notes?.components(separatedBy: "\n").first { $0.hasPrefix("Skill goal:") }?
            .replacingOccurrences(of: "Skill goal: ", with: "")
            .components(separatedBy: ". ").first
        let focus = fromWorkout ?? WeekPlanner.skills[((week % WeekPlanner.skills.count) + WeekPlanner.skills.count) % WeekPlanner.skills.count]
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "scope")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("This week's focus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(focus)
                    .font(.headline)
            }
            Spacer(minLength: 0)
        }
        .cardStyle()
        .accessibilityElement(children: .combine)
    }

    private var adjustCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Life happens")
                .font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                ForEach(CoachAdjustment.allCases) { adj in
                    Button {
                        adjustment = adj
                    } label: {
                        Label(adj.label, systemImage: adj.systemImage)
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .cardStyle()
    }

    private var askBar: some View {
        Button {
            showChat = true
        } label: {
            HStack {
                Image(systemName: "bubble.left.and.text.bubble.right")
                Text("Ask your coach…")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title3)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemBackground), in: Capsule())
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .background(.bar)
        .accessibilityLabel("Ask your coach a question")
    }
}

// MARK: - Verdict (local, instant)

struct CoachVerdict {
    var headline: String
    var detail: String
    var tint: Color

    static func make(snapshot: ProgressSnapshot, sessions: [SwimSession], profile: AthleteProfile) -> CoachVerdict {
        let p = snapshot.projection
        let m = snapshot.metrics
        // Compare like with like: the same weighted level, as it stood 4 weeks ago.
        let fourWeeksAgo = Calendar.current.date(byAdding: .day, value: -28, to: .now) ?? .now
        let earlierBests = snapshot.weeklyBests.filter { $0.week < SeasonCalendar.weekStart(for: fourWeeksAgo).addingTimeInterval(7 * 86_400) }
        let earlier = EnduranceProjection.compute(weeklyBests: earlierBests, plan: snapshot.plan, profile: profile, today: fourWeeksAgo).currentLevel
        let change: String = {
            guard let level = p.currentLevel, let earlier else { return "" }
            let d = Int(level - earlier)
            return d == 0 ? " Same as 4 weeks ago." : " \(d > 0 ? "Up" : "Down") \(abs(d)) yd in 4 weeks."
        }()
        if !profile.hasStarted() {
            let start = profile.trainingStartDate
            let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .now), to: Calendar.current.startOfDay(for: start)).day ?? 0
            return CoachVerdict(headline: "Training starts \(days <= 6 ? start.formatted(.dateTime.weekday(.wide)) : start.formatted(.dateTime.month(.abbreviated).day())).",
                                detail: "Rest up. Week one: \(profile.swimDaysPerWeek) easy swims, the longest about \(Int(profile.currentLongestOverride ?? 350)) yd.",
                                tint: .accentColor)
        }
        if let trip = profile.trip(on: .now), trip.mode.interruptsTraining {
            return CoachVerdict(headline: "Travelling until \(trip.end.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())).",
                                detail: trip.mode == .noSwim ? "No swims planned. 15 minutes of bands and core most days keeps shoulders ready; strength sessions count."
                                                             : "Short easy hotel-pool swims if the day allows. Nothing is marked missed.",
                                tint: .secondary)
        }
        if m.travelWeeksJustEnded > 0, case .onTrack = m.advice {} else if m.travelWeeksJustEnded > 0 {
            return CoachVerdict(headline: "Welcome back.",
                                detail: "Re-entry week: \(m.advice == .repeatLastWeek ? "repeat your last full week" : "about 15% easier than before the trip"), then progress again. The plan budgets for this.",
                                tint: .accentColor)
        }
        switch p.status {
        case .noData:
            return CoachVerdict(headline: "Fresh start.",
                                detail: "Week \(max(m.completeWeeks + 1, 1)) of your season. Swim twice this week to keep it.",
                                tint: .blue)
        case .goalReached:
            return CoachVerdict(headline: "Goal distance done.", detail: "Now it's about open water, pace and staying healthy.", tint: .green)
        case .ahead:
            return CoachVerdict(headline: "Ahead of plan.", detail: "Current level \(Int(p.currentLevel ?? 0)) yd.\(change)", tint: .green)
        case .onTrack:
            return CoachVerdict(headline: "On track.", detail: "Current level \(Int(p.currentLevel ?? 0)) yd.\(change)", tint: .blue)
        case .behind where (p.currentLevel ?? 0) >= p.expectedNow * 0.9:
            // Close to the plan today, but the trend reaches the goal late.
            let weeks = abs(p.weeksVersusGoalDate ?? 0)
            return CoachVerdict(headline: "Behind pace.",
                                detail: "Current level \(Int(p.currentLevel ?? 0)) yd. At this rate the goal comes \(weeks) week\(weeks == 1 ? "" : "s") late.\(change)",
                                tint: .orange)
        case .behind:
            let gap = Int(p.expectedNow - (p.currentLevel ?? 0))
            return CoachVerdict(headline: "Behind by \(gap) yd.", detail: "Current level \(Int(p.currentLevel ?? 0)) yd; plan expects \(Int(p.expectedNow)).\(change)", tint: .orange)
        }
    }
}

// MARK: - Last swim review (≤ 3 short lines)

struct LastSwimReviewCard: View {
    let session: SwimSession
    let previous: SwimSession?
    let next: Workout?

    var body: some View {
        let lines = Self.lines(session: session, previous: previous, next: next)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Last swim")
                    .font(.headline)
                Spacer()
                Text(session.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            row("checkmark.circle.fill", .green, lines.good)
            row("wrench.adjustable", .orange, lines.fix)
            row("arrow.right.circle.fill", .accentColor, lines.next)
        }
        .cardStyle()
    }

    private func row(_ icon: String, _ tint: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint).accessibilityHidden(true)
            Text(text).font(.subheadline).lineLimit(2)
        }
    }

    static func lines(session: SwimSession, previous: SwimSession?, next: Workout?) -> (good: String, fix: String, next: String) {
        let nextLine = next.map { "Next: \($0.title), \($0.scheduledDate.formatted(.dateTime.weekday(.wide)))." } ?? "Next: plan this week from the Plan tab."
        if let a = session.analysis {
            let good = a.planSummary ?? a.insights.first ?? "Swim logged."
            let fix = a.insights.dropFirst().first ?? a.recommendation
            return (good, fix, a.recommendation.isEmpty ? nextLine : a.recommendation)
        }
        let longest = Int(session.longestContinuousDistance)
        var good = "\(Int(session.distance).formatted()) yd, longest \(longest) yd without stopping."
        if let previous {
            let d = longest - Int(previous.longestContinuousDistance)
            if d > 0 { good = "Longest swim \(longest) yd, \(d) yd more than last time." }
        }
        let reasons = StopReason.parse(session.stopReason)
        let fix: String
        if reasons.contains(.breath) { fix = "Breath: exhale fully underwater; breathe every 2 if needed." }
        else if reasons.contains(.arms) { fix = "Arms: shorter repeats and a relaxed recovery." }
        else if reasons.contains(.legs) { fix = "Legs: kick less and let the pull carry you." }
        else if reasons.contains(.boredom) { fix = "Boredom: try a ladder or a broken swim next time." }
        else if reasons.contains(.time) { fix = "Short on time? The 25-minute version still counts." }
        else { fix = "Keep the same easy pace; it's working." }
        return (good, fix, nextLine)
    }
}

// MARK: - Structured reply card (chat)

struct CoachReplyCard: View {
    let reply: CoachReply
    var selectedIndex: Int?
    var onChoice: (Int, String) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(reply.headline)
                .font(.headline)
            ForEach(Array(reply.bullets.prefix(3).enumerated()), id: \.offset) { _, b in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(markdown(b)).font(.subheadline)
                }
            }
            if let detail = reply.detail, !detail.isEmpty {
                if expanded {
                    Text(markdown(detail)).font(.subheadline).foregroundStyle(.secondary)
                }
                Button(expanded ? "Less" : "More") { withAnimation { expanded.toggle() } }
                    .font(.subheadline.weight(.semibold))
            }
            if let done = reply.done, !done.isEmpty {
                ForEach(done, id: \.self) { d in
                    Label(d, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .lineLimit(2)
                }
            }
            if let choices = reply.choices, !choices.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(choices.enumerated()), id: \.offset) { i, c in
                        Button {
                            onChoice(i, c)
                        } label: {
                            HStack {
                                Text(c)
                                Spacer()
                                if selectedIndex == i { Image(systemName: "checkmark") }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(selectedIndex != nil)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// Plain text that collapses after a few lines with a More button (for older free-text coach replies).
struct CollapsibleText: View {
    let text: String
    var collapse = true
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                .lineLimit(collapse && !expanded ? 6 : nil)
            if collapse && text.count > 280 {
                Button(expanded ? "Less" : "More") { withAnimation { expanded.toggle() } }
                    .font(.subheadline.weight(.semibold))
            }
        }
    }
}

// MARK: - Adjustment preview

struct AdjustmentSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let adjustment: CoachAdjustment
    @Query(filter: #Predicate<Workout> { !$0.isCompleted }, sort: \Workout.scheduledDate) private var open: [Workout]
    @State private var saveError: String?

    private var candidates: [Workout] {
        let today = Calendar.current.startOfDay(for: .now)
        let weekStart = SeasonCalendar.weekStart(for: .now)
        return open.filter { $0.scheduledDate >= today || (adjustment == .missedSwim && $0.scheduledDate >= weekStart) }
    }

    var body: some View {
        let before = candidates.map(WorkoutDraft.init)
        let after = CoachAdjuster.apply(adjustment, to: before, pool: ProfileStore.shared.profile.poolLength)
        NavigationStack {
            List {
                Section {
                    Text(adjustment.explanation)
                }
                if before.isEmpty {
                    Section { Text("Nothing planned to adjust. Plan your week first in the Plan tab.") }
                } else {
                    Section("Before → After") {
                        ForEach(Array(zip(before, after)), id: \.0.id) { b, a in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(a.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack {
                                    Text("\(b.title) · \(b.total) yd")
                                        .strikethrough(a != b)
                                        .foregroundStyle(a != b ? .secondary : .primary)
                                    Spacer()
                                }
                                if a != b {
                                    Text(a.skipped ? "Skipped" : "\(a.title) · \(a.total) yd · \(a.effort)")
                                        .font(.headline)
                                        .foregroundStyle(a.skipped ? .orange : Color.accentColor)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .navigationTitle(adjustment.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { apply(after) }
                        .disabled(before == after)
                }
            }
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(saveError ?? "") }
        }
    }

    private func apply(_ drafts: [WorkoutDraft]) {
        for d in drafts {
            guard let w = candidates.first(where: { $0.id == d.id }) else { continue }
            if d.skipped {
                modelContext.delete(w)
            } else {
                w.scheduledDate = d.date
                w.title = d.title
                w.focus = d.focus
                w.effortLevel = d.effort
                w.sets = d.sets
                w.totalDistance = d.total
            }
        }
        if adjustment == .travelling {
            WeekPlanner.pausedUntil = Calendar.current.date(byAdding: .day, value: 3, to: Calendar.current.startOfDay(for: .now))
        }
        do {
            try modelContext.save()
            Haptics.success()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - What your coach knows

struct CoachKnowsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CoachNote.createdAt, order: .reverse) private var notes: [CoachNote]
    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]
    @Query(sort: \Workout.scheduledDate) private var workouts: [Workout]
    @Query(sort: \SeasonPhase.order) private var phases: [SeasonPhase]
    @State private var newNote = ""

    var body: some View {
        let profile = ProfileStore.shared.profile
        let snap = ProgressSnapshot.make(sessions: sessions.map(SessionPoint.init), workouts: workouts.map(WorkoutPoint.init),
                                         profile: profile, phases: phases.map(\.snapshot))
        NavigationStack {
            List {
                Section("Goal") {
                    LabeledContent("Event", value: "\(profile.eventName), \(profile.eventDate.formatted(date: .abbreviated, time: .omitted))")
                    LabeledContent("Pool goal", value: profile.formattedGoal)
                    LabeledContent("Phase", value: SeasonPlanner.currentPhase(in: phases.map(\.snapshot))?.name ?? "—")
                }
                Section("Your numbers") {
                    LabeledContent("Longest continuous", value: snap.projection.currentLevel.map { "\(Int($0)) yd" } ?? (profile.currentLongestOverride.map { "\(Int($0)) yd (estimate)" } ?? "—"))
                    LabeledContent("Kept weeks", value: "\(snap.metrics.keptWeeksTotal) · streak \(snap.metrics.keptStreak)")
                    LabeledContent("Days since last swim", value: snap.metrics.daysSinceLastSwim.map(String.init) ?? "—")
                    LabeledContent("Strength (last 4 wks)", value: "\(StrengthStore.shared.sessions.filter { $0.date > Calendar.current.date(byAdding: .day, value: -28, to: .now)! }.count)")
                    Text(snap.projection.summary(goal: profile.goalDistance))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    ForEach(notes) { note in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.text)
                            Text(note.category.capitalized).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { idx in
                        for i in idx { modelContext.delete(notes[i]) }
                        try? modelContext.save()
                    }
                    HStack {
                        TextField("Add a note (injury, preference…)", text: $newNote)
                        Button("Add") {
                            let t = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !t.isEmpty else { return }
                            modelContext.insert(CoachNote(text: t, category: "you"))
                            try? modelContext.save()
                            newNote = ""
                        }
                        .disabled(newNote.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("Notes the coach keeps")
                } footer: {
                    Text("Sent with every question. Swipe to delete. Your profile and background are in Settings.")
                }
            }
            .navigationTitle("What Your Coach Knows")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}


struct WeeklyRecapCard: View {
    let recap: WeeklyRecap

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Last week")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: recap.kept ? "checkmark.seal.fill" : "exclamationmark.circle")
                    .foregroundStyle(recap.kept ? .green : .orange)
                    .accessibilityHidden(true)
            }
            Text(recap.headline)
                .font(.headline)
            ForEach(recap.lines.prefix(3), id: \.self) { line in
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .cardStyle()
        .accessibilityElement(children: .combine)
    }
}


/// Simple swim + strength load check from Apple Health strength workouts.
enum LoadWarning {
    static func message(strength: [StrengthSession], next: Workout?, today: Date = .now) -> String? {
        let cal = Calendar.current
        let weekAgo = cal.date(byAdding: .day, value: -7, to: today) ?? today
        let recent = strength.filter { $0.date >= weekAgo }
        if recent.count >= 5 {
            return "\(recent.count) strength sessions in 7 days. Keep the next swim easy."
        }
        if let next, next.focus.lowercased().contains("long"),
           let yesterday = cal.date(byAdding: .day, value: -1, to: next.scheduledDate),
           strength.contains(where: { cal.isDate($0.date, inSameDayAs: yesterday) && $0.minutes >= 45 }) {
            return "Long swim the day after a long strength session. Start easy, or swap days."
        }
        return nil
    }
}
