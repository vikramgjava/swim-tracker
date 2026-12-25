import SwiftUI
import SwiftData
import Charts

// MARK: - Timeline model

/// One row of the coach timeline: a question, an answer, or something the app noticed (a swim, a weekly recap, a badge).
enum CoachTimelineItem: Identifiable {
    case message(ChatMessage)
    case swim(SwimSession)
    case recap(WeeklyRecap, Date)
    case badge(Badge, Date)

    var id: String {
        switch self {
        case .message(let m): return "m-\(m.id)"
        case .swim(let s): return "s-\(s.persistentModelID.hashValue)"
        case .recap(_, let d): return "r-\(d.timeIntervalSince1970)"
        case .badge(let b, _): return "b-\(b.id)"
        }
    }

    var date: Date {
        switch self {
        case .message(let m): return m.timestamp
        case .swim(let s): return s.date
        case .recap(_, let d): return d
        case .badge(_, let d): return d
        }
    }
}

enum CoachTimeline {
    /// Interleaves the conversation with what the app noticed, oldest first, grouped by day.
    static func days(_ items: [CoachTimelineItem]) -> [(day: Date, items: [CoachTimelineItem])] {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: items) { cal.startOfDay(for: $0.date) }
        return grouped.keys.sorted().map { day in (day, grouped[day]!.sorted { $0.date < $1.date }) }
    }

    static func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: d, to: .now).day, days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    /// Next taps offered above the input: the coach's suggestions after an answer, otherwise sensible defaults.
    static func suggestions(lastReply: CoachReply?, hasSwims: Bool) -> [String] {
        if let f = lastReply?.followUps, !f.isEmpty { return Array(f.prefix(3)) }
        return hasSwims ? ["How did my last swim go?", "Is this week's long swim right for me?", "Plan my week"]
                        : ["How should my first week look?", "Plan my week"]
    }
}

// MARK: - Coach tab

struct CoachTimelineView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ChatMessage.timestamp) private var messages: [ChatMessage]
    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]
    @Query(sort: \Workout.scheduledDate) private var allWorkouts: [Workout]
    @Query(sort: \SeasonPhase.order) private var phases: [SeasonPhase]

    @State private var conversation = CoachConversation.shared
    @AppStorage("coachDraft") private var draft = ""
    @FocusState private var inputFocused: Bool
    @State private var showKnows = false
    @State private var showSettings = false
    @State private var showEarlier = false
    @State private var adjustment: CoachAdjustment?
    @State private var confirmFresh = false
    @State private var showTrip = false

    private var profile: AthleteProfile { ProfileStore.shared.profile }

    /// Debug walkthroughs: COACH_TOP=1 opens the timeline at the top.
    static var startAtTop: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["COACH_TOP"] != nil
        #else
        false
        #endif
    }

    var body: some View {
        NavigationStack {
            let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(sessions, workouts: allWorkouts), workouts: allWorkouts.map(WorkoutPoint.init),
                                                 profile: profile, phases: phases.map(\.snapshot))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        todayHeader(snapshot)
                        earlierConversations
                        ForEach(CoachTimeline.days(timelineItems(snapshot)), id: \.day) { group in
                            Text(CoachTimeline.dayTitle(group.day))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 6)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group.items) { item in
                                row(item).id(item.id)
                            }
                        }
                        if conversation.isBusy {
                            ThinkingBubble(preview: conversation.streamingPreview, inBackground: conversation.isContinuingInBackground)
                                .id("thinking")
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
                .defaultScrollAnchor(Self.startAtTop ? .top : .bottom)
                .scrollDismissesKeyboard(.interactively)
                .background(Color(.systemGroupedBackground))
                .onChange(of: messages.count) { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: conversation.isBusy) { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .navigationTitle("Coach")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { composer }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showKnows = true } label: { Label("What your coach knows", systemImage: "brain.head.profile") }
                    Menu {
                        Button("Start a Fresh Conversation", systemImage: "square.and.pencil") { confirmFresh = true }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                }
            }
            .sheet(isPresented: $showKnows) { CoachKnowsView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showTrip) { TripEditor() }
            .sheet(item: $adjustment) { adj in
                AdjustmentSheet(adjustment: adj).presentationDetents([.medium, .large])
            }
            .confirmationDialog("Start a fresh conversation?", isPresented: $confirmFresh, titleVisibility: .visible) {
                Button("Start Fresh") { startFresh() }
            } message: {
                Text("The current conversation moves to Earlier conversations. Nothing is deleted.")
            }
            .onAppear {
                conversation.isVisible = true
                consumePendingPrompt()
            }
            .onDisappear { conversation.isVisible = false }
            .onChange(of: AppRouter.shared.pendingCoachPrompt) { consumePendingPrompt() }
        }
    }

    // MARK: Timeline content

    private func timelineItems(_ snapshot: ProgressSnapshot) -> [CoachTimelineItem] {
        let live = messages.filter { $0.isArchived != true }
        let since = Calendar.current.date(byAdding: .day, value: -42, to: .now) ?? .now
        let firstMessage = live.first?.timestamp ?? .now
        let from = min(since, firstMessage)
        var items: [CoachTimelineItem] = live.map(CoachTimelineItem.message)
        items += sessions.filter { $0.date >= from }.prefix(30).map(CoachTimelineItem.swim)
        // Weekly recap for each complete week, posted on the Sunday it closed.
        for week in snapshot.metrics.seasonWeeks.suffix(6) where week.weekStart >= from {
            guard let end = Calendar.current.date(byAdding: .day, value: 7, to: week.weekStart), end <= .now else { continue }
            let recap = WeeklyRecap(weekStart: week.weekStart, kept: week.kept, swims: week.swims, yards: Int(week.totalDistance),
                                    longest: Int(week.longestContinuous), longestChange: nil, topStopReason: nil, newRecords: [], nextWeekSwims: 0)
            items.append(.recap(recap, end.addingTimeInterval(-60)))
        }
        for b in Badges.compute(swims: sessions.map(MilestoneSwim.init), weeks: snapshot.metrics.seasonWeeks, raceYards: profile.eventDistanceYards) {
            if let d = b.earnedOn, d >= from { items.append(.badge(b, d)) }
        }
        return items
    }

    @ViewBuilder
    private func row(_ item: CoachTimelineItem) -> some View {
        switch item {
        case .message(let m):
            if m.isUser {
                QuestionBubble(message: m) { conversation.retry(m) }
            } else {
                AnswerCard(message: m, onAsk: { ask($0) })
            }
        case .swim(let s):
            NavigationLink { SessionDetailView(session: s) } label: { SwimEntry(session: s) }
                .buttonStyle(.plain)
        case .recap(let r, _):
            TimelineNote(systemImage: "calendar.badge.checkmark", tint: r.kept ? .good : .secondary,
                         title: "Week of \(r.weekStart.formatted(.dateTime.month(.abbreviated).day()))",
                         text: r.headline)
        case .badge(let b, _):
            TimelineNote(systemImage: b.systemImage, tint: .accentColor, title: "Badge earned", text: b.title)
        }
    }

    @ViewBuilder
    private var earlierConversations: some View {
        let archived = messages.filter { $0.isArchived == true }
        if !archived.isEmpty {
            DisclosureGroup(isExpanded: $showEarlier) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(archived) { m in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(m.isUser ? "You" : "Coach") · \(m.timestamp.formatted(.dateTime.month(.abbreviated).day()))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            if let reply = CoachReply.decode(m.content) {
                                Text(reply.headline).font(.subheadline.weight(.semibold))
                                ForEach(reply.bullets, id: \.self) { Text("• \($0)").font(.subheadline) }
                            } else {
                                MarkdownText(text: ChatContent.stripChoices(m.content))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .insetStyle()
                        .contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = MarkdownBlocks.plain(m.content) } }
                    }
                }
                .padding(.top, 8)
            } label: {
                Label("Earlier conversations (\(archived.count))", systemImage: "archivebox")
                    .font(.subheadline.weight(.semibold))
            }
            .cardStyle()
        }
    }

    private func todayHeader(_ snap: ProgressSnapshot) -> some View {
        let v = CoachVerdict.make(snapshot: snap, sessions: Array(sessions), profile: profile, phases: phases.map(\.snapshot))
        let next = WeekPlanner.next(in: allWorkouts)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(v.tint).frame(width: 8, height: 8)
                Text(v.headline).font(.headline)
                Spacer()
            }
            Text(v.detail).font(.subheadline).foregroundStyle(.secondary)
            if let next {
                NavigationLink { WorkoutDetailView(workout: next) } label: {
                    HStack {
                        Image(systemName: "figure.pool.swim").foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Next: \(next.title)").font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text("\(WeekPlanner.isStillOpenThisWeek(next) ? "Any day this week" : CoachTimeline.dayTitle(next.scheduledDate)) · \(next.actualTotalDistance.formatted()) yd")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .insetStyle()
            }
        }
        .cardStyle()
        .accessibilityElement(children: .contain)
    }

    // MARK: Composer

    private var composer: some View {
        let lastReply = messages.last { !$0.isUser && $0.isArchived != true }.flatMap { CoachReply.decode($0.content) }
        return VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CoachTimeline.suggestions(lastReply: lastReply, hasSwims: !sessions.isEmpty), id: \.self) { s in
                        Button { ask(s) } label: {
                            Text(s).font(.subheadline).padding(.horizontal, 12).frame(minHeight: 34)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(conversation.isBusy)
                    }
                    Menu {
                        ForEach(CoachAdjustment.allCases) { adj in
                            Button(adj == .travelling ? "I'm travelling" : adj.label, systemImage: adj.systemImage) {
                                if adj == .travelling { showTrip = true } else { adjustment = adj }
                            }
                        }
                    } label: {
                        Label("Life happens", systemImage: "arrow.triangle.branch")
                            .font(.subheadline).padding(.horizontal, 12).frame(minHeight: 34)
                            .background(Color.insetBackground, in: Capsule())
                    }
                }
                .padding(.horizontal)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask your coach", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .submitLabel(.send)
                    .onSubmit { send() }
                Button(action: send) {
                    Image(systemName: conversation.isBusy ? "hourglass" : "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .frame(width: 44, height: 44)
                }
                .disabled(conversation.isBusy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel(conversation.isBusy ? "Coach is answering" : "Send")
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        if ask(draft) { draft = "" }
    }

    @discardableResult
    private func ask(_ text: String) -> Bool {
        conversation.ask(text)
    }

    private func consumePendingPrompt() {
        if let p = AppRouter.shared.pendingCoachPrompt {
            draft = p
            AppRouter.shared.pendingCoachPrompt = nil
            inputFocused = true
        }
    }

    private func startFresh() {
        for m in messages where m.isArchived != true && m.status != .sending { m.isArchived = true }
        try? modelContext.save()
    }
}

// MARK: - Rows

struct QuestionBubble: View {
    let message: ChatMessage
    var onRetry: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(message.content)
                .font(.body)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.content } }
            HStack(spacing: 6) {
                switch message.status {
                case .pending:
                    Label(message.errorText ?? "Waiting to send", systemImage: "clock").foregroundStyle(.secondary)
                    Button("Send Now", action: onRetry).font(.caption.weight(.semibold))
                case .background:
                    Label("Answering in the background", systemImage: "moon.zzz").foregroundStyle(.secondary)
                case .failed:
                    Label(message.errorText ?? "Couldn't get an answer", systemImage: "exclamationmark.circle").foregroundStyle(Color.warning)
                    Button("Retry", action: onRetry).font(.caption.weight(.semibold))
                default:
                    Text(message.timestamp.formatted(date: .omitted, time: .shortened)).foregroundStyle(.tertiary)
                }
            }
            .font(.caption)
            .multilineTextAlignment(.trailing)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
    }
}

struct ThinkingBubble: View {
    let preview: String
    var inBackground = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Coach is thinking…").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            if !preview.isEmpty {
                Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(6)
            }
            Text(inBackground ? "Finishing in the background. You'll get a notification when it's ready."
                              : "You can leave this screen or the app; the answer will wait here.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .cardStyle()
        .accessibilityElement(children: .combine)
    }
}

/// The coach's answer: headline, bullets, stat chips, an optional mini chart, plan proposal, Why, follow-ups.
struct AnswerCard: View {
    let message: ChatMessage
    var onAsk: (String) -> Void
    @State private var showWhy = false

    var body: some View {
        let reply = CoachReply.decode(message.content)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "figure.pool.swim.circle.fill").foregroundStyle(Color.accentColor)
                Text("Coach").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(message.timestamp.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.tertiary)
            }
            if let reply {
                Text(reply.headline).font(.headline).fixedSize(horizontal: false, vertical: true)
                if let stats = reply.stats, !stats.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(stats.prefix(3), id: \.label) { s in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.value).font(.headline).fontDesign(.rounded).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                                Text(s.label).font(.caption2).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .insetStyle()
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(reply.bullets, id: \.self) { b in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(Color.accentColor).frame(width: 5, height: 5).offset(y: -2)
                        Text(MarkdownBlocks.inline(b)).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let chart = reply.chart { CoachMiniChart(kind: chart) }
                if let done = reply.done, !done.isEmpty {
                    ForEach(done, id: \.self) { d in
                        Label(d, systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(Color.good)
                    }
                }
                if let choices = reply.choices, choices.count >= 2 {
                    VStack(spacing: 6) {
                        ForEach(choices, id: \.self) { c in
                            Button { onAsk("I choose: \(c)") } label: {
                                Text(c).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 40)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                if let detail = reply.detail, !detail.isEmpty {
                    DisclosureGroup(isExpanded: $showWhy) {
                        MarkdownText(text: detail).padding(.top, 4)
                    } label: {
                        Text("Why").font(.subheadline.weight(.semibold))
                    }
                }
            } else {
                MarkdownText(text: ChatContent.stripChoices(message.content))
            }
            if message.proposalJSON != nil {
                ProposalCard(message: message)
            }
        }
        .cardStyle()
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = reply?.plainText ?? MarkdownBlocks.plain(message.content)
            }
        }
        .padding(.trailing, 12)
    }
}

/// Before → after for a workout proposal, with Apply and Undo.
struct ProposalCard: View {
    let message: ChatMessage
    @State private var conversation = CoachConversation.shared
    @Query(sort: \Workout.scheduledDate) private var workouts: [Workout]

    var body: some View {
        if let p = CoachProposal.decode(message.proposalJSON) {
            let cal = Calendar.current
            let before = p.appliedAt != nil ? p.replaced : p.replacedOnApply(workouts).map(CoachProposal.Draft.init)
            VStack(alignment: .leading, spacing: 8) {
                Label(p.addsOnly == true ? (p.appliedAt == nil ? "Extra swim, the rest of your plan stays" : "Added to your plan") : (p.appliedAt == nil ? "Proposed plan" : "Plan updated"),
                      systemImage: p.addsOnly == true ? "calendar.badge.plus" : "calendar.badge.clock")
                    .font(.subheadline.weight(.semibold))
                ForEach(Array(p.drafts.enumerated()), id: \.offset) { _, d in
                    let old = before.first { cal.isDate($0.date, inSameDayAs: d.date) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                            .font(.caption).foregroundStyle(.secondary)
                        if let old, old.title != d.title || old.total != d.total {
                            Text("\(old.title) · \(old.total.formatted()) yd").font(.caption).strikethrough().foregroundStyle(.secondary)
                        }
                        Text("\(d.title) · \(d.total.formatted()) yd").font(.subheadline.weight(.medium))
                    }
                }
                HStack {
                    if p.appliedAt == nil {
                        Button("Apply") { conversation.apply(proposalOn: message) }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Label("Applied \(p.appliedAt!.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.circle.fill")
                            .font(.footnote).foregroundStyle(Color.good)
                        Spacer()
                        Button("Undo") { conversation.undo(proposalOn: message) }
                            .buttonStyle(.bordered)
                    }
                }
                .frame(minHeight: 44)
            }
            .insetStyle()
        }
    }
}

struct SwimEntry: View {
    let session: SwimSession

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: session.isOpenWaterSwim ? "water.waves" : "figure.pool.swim")
                .font(.title3).foregroundStyle(Color.accentColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text("Swam \(Int(session.distance).formatted()) yd in \(Int(session.duration)) min")
                    .font(.subheadline.weight(.semibold))
                Text("Longest without stopping \(Int(session.longestContinuousDistance).formatted()) yd · felt \(session.difficulty)/10")
                    .font(.caption).foregroundStyle(.secondary)
                if let a = session.analysis {
                    Text(a.recommendation).font(.caption).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color.cardBackground.opacity(0.6), in: RoundedRectangle(cornerRadius: Design.innerRadius, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the swim")
    }
}

struct TimelineNote: View {
    let systemImage: String
    let tint: Color
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage).foregroundStyle(tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .accessibilityElement(children: .combine)
    }
}

/// A sparkline the coach can attach to an answer; drawn from the athlete's own data.
struct CoachMiniChart: View {
    let kind: String
    @Query(sort: \SwimSession.date) private var sessions: [SwimSession]

    var body: some View {
        let series = WeeklySeries.make(sessions: sessions.reversed())
        let (title, values, tint): (String, [Double?], Color) = {
            switch kind {
            case "weekly_yards": return ("Weekly yards, last 12 weeks", series.yards, .indigo)
            case "easy_pace": return ("Easy pace per 100 yd", series.easyPace, .teal)
            default: return ("Longest continuous swim, weekly", series.longest, .accentColor)
            }
        }()
        let points = values.enumerated().compactMap { i, v in v.map { (i, $0) } }
        if points.count >= 2 {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Chart(points, id: \.0) { p in
                    LineMark(x: .value("Week", p.0), y: .value("Value", p.1)).interpolationMethod(.monotone).foregroundStyle(tint)
                    PointMark(x: .value("Week", p.0), y: .value("Value", p.1)).foregroundStyle(tint).symbolSize(16)
                }
                .chartXAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false, reversed: kind == "easy_pace"))
                .frame(height: 70)
                .accessibilityLabel(title)
            }
            .insetStyle()
        }
    }
}

/// Helpers for old free-text messages.
enum ChatContent {
    /// Drops the old OPTIONS_START…OPTIONS_END block.
    static func stripChoices(_ s: String) -> String {
        guard let a = s.range(of: "OPTIONS_START") else { return s }
        let end = s.range(of: "OPTIONS_END")?.upperBound ?? s.endIndex
        return (String(s[..<a.lowerBound]) + String(s[end...])).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
