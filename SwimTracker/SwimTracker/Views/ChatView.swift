import SwiftUI
import SwiftData

struct ChatView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ChatMessage.timestamp) private var messages: [ChatMessage]
    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]
    @Query(
        filter: #Predicate<Workout> { !$0.isCompleted },
        sort: \Workout.scheduledDate
    ) private var openWorkouts: [Workout]
    /// Not-yet-done workouts from today on. Missed past workouts stay stored for planned-vs-done stats.
    private var upcomingWorkouts: [Workout] {
        let today = Calendar.current.startOfDay(for: .now)
        return openWorkouts.filter { $0.scheduledDate >= today }
    }
    @Query(sort: \EnduranceTarget.weekNumber) private var enduranceTargets: [EnduranceTarget]
    @Query(sort: \Workout.scheduledDate) private var allWorkouts: [Workout]
    @Query(sort: \SeasonPhase.order) private var phases: [SeasonPhase]
    @Query(sort: \CoachNote.createdAt) private var coachNotes: [CoachNote]
    private var profile: AthleteProfile { ProfileStore.shared.profile }

    @State private var service = AnthropicService()
    @State private var insightsService = CoachInsightsService()
    @State private var currentInsights: [CoachInsight] = []
    @State private var messageText = ""
    @State private var showSettings = false
    @State private var confirmClear = false
    @Environment(\.dismiss) private var dismiss
    @State private var showError = false
    @State private var showWorkoutBanner = false
    @State private var showWorkoutPreview = false
    @State private var showWorkoutsSheet = false
    @State private var showInsightsSheet = false
    @State private var pressedAction: String?
    @State private var workoutCardStatus: WorkoutCardStatus? = nil
    @State private var cardWorkouts: [Workout] = []
    @State private var selectedOptionIndices: [UUID: Int] = [:]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 12) {
                        if messages.isEmpty && !service.isLoading {
                            coachWelcome
                        }
                        ForEach(messages) { message in
                            MessageBubble(
                                message: message,
                                selectedOptionIndex: selectedOptionIndices[message.id],
                                onOptionSelected: { option in
                                    selectOption(option, for: message)
                                }
                            )
                            .id(message.id)
                        }

                        // Inline workout card
                        if let status = workoutCardStatus, !cardWorkouts.isEmpty {
                            WorkoutCardView(
                                workouts: cardWorkouts,
                                status: status,
                                onTap: {
                                    if status == .pending {
                                        showWorkoutPreview = true
                                    }
                                }
                            )
                            .id("workoutCard")
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }

                        if service.isLoading {
                            HStack(alignment: .top) {
                                if service.streamingPreview.isEmpty {
                                    ProgressView()
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 12)
                                        .background(Color(.systemGray5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        .accessibilityLabel("Coach is thinking")
                                } else {
                                    Text(service.streamingPreview)
                                        .font(.subheadline)
                                        .lineLimit(8)
                                        .padding(12)
                                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        .animation(.easeOut(duration: 0.15), value: service.streamingPreview)
                                }
                                Spacer(minLength: 40)
                            }
                            .padding(.horizontal)
                            .id("loading")
                        }
                    }
                    .padding(.vertical)
                }
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .top) {
                    quickActionsBar
                }
                .onAppear {
                    consumePendingPrompt()
                    refreshInsights()
                    scrollToBottom(proxy: proxy)
                }
                .onChange(of: messages.count) {
                    scrollToBottom(proxy: proxy)
                }
                .onChange(of: sessions.count) {
                    refreshInsights()
                }
                .onChange(of: service.isLoading) {
                    scrollToBottom(proxy: proxy)
                }
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 0) {
                        if showWorkoutBanner {
                            HStack {
                                Text("Workouts saved. See the Upcoming tab.")
                                    .font(.subheadline.bold())
                                Spacer()
                            }
                            .padding()
                            .background(.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.horizontal)
                            .padding(.top, 8)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        Divider()
                        HStack(spacing: 12) {
                            Button {
                                shareLastSwim()
                            } label: {
                                Image(systemName: "figure.open.water.swim")
                                    .font(.title3)
                            }
                            .accessibilityLabel("Share my last swim with the coach")
                            .disabled(sessions.isEmpty || service.isLoading)

                            TextField("Ask your coach...", text: $messageText, axis: .vertical)
                                .lineLimit(1...5)
                                .onSubmit { sendMessage() }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                            Button {
                                sendMessage()
                            } label: {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.title2)
                            }
                            .accessibilityLabel("Send")
                            .disabled(messageText.trimmingCharacters(in: .whitespaces).isEmpty || service.isLoading)
                        }
                        .padding()
                    }
                    .background(.bar)
                }
            }
            .navigationTitle("Coach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(role: .destructive) {
                            confirmClear = true
                        } label: {
                            Label("New Conversation", systemImage: "square.and.pencil")
                        }
                        Button {
                            showSettings = true
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
            .confirmationDialog("Start a new conversation?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear Chat", role: .destructive) { clearChat() }
            } message: {
                Text("Clears the messages. Your plan, swims and the coach's notes stay.")
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .alert("Error", isPresented: $showError) {
                Button("OK", role: .cancel) {
                    service.errorMessage = nil
                }
            } message: {
                Text(service.errorMessage ?? "An unknown error occurred.")
            }
            .onChange(of: AppRouter.shared.pendingCoachPrompt) {
                consumePendingPrompt()
            }
            .onChange(of: service.errorMessage) {
                if service.errorMessage != nil {
                    showError = true
                }
            }
            .onChange(of: service.workoutsUpdated) {
                if service.workoutsUpdated {
                    withAnimation {
                        showWorkoutBanner = true
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        withAnimation {
                            showWorkoutBanner = false
                        }
                    }
                }
            }
            .onChange(of: service.proposedWorkouts.map(\.id)) {
                if !service.proposedWorkouts.isEmpty {
                    withAnimation {
                        cardWorkouts = service.proposedWorkouts
                        workoutCardStatus = .pending
                    }
                }
            }
            .onChange(of: service.pendingEnduranceTargets.count) {
                if !service.pendingEnduranceTargets.isEmpty {
                    do {
                        try service.savePendingEnduranceTargets(modelContext: modelContext)
                    } catch {
                        service.errorMessage = "Couldn't save endurance targets: \(error.localizedDescription)"
                    }
                }
            }
            .sheet(isPresented: $showWorkoutPreview) {
                WorkoutPreviewModal(
                    workouts: cardWorkouts,
                    onAccept: {
                        do {
                            try service.acceptWorkouts(modelContext: modelContext)
                            Haptics.success()
                            withAnimation {
                                workoutCardStatus = .accepted
                            }
                        } catch {
                            service.errorMessage = "Couldn't save workouts: \(error.localizedDescription)"
                        }
                    },
                    onReject: {
                        service.declineWorkouts()
                        withAnimation {
                            workoutCardStatus = .rejected
                        }
                    }
                )
            }
            .sheet(isPresented: $showWorkoutsSheet) {
                WorkoutsSheetView(
                    onRegenerate: {
                        sendQuickAction("Regenerate my workouts for the coming week based on my recent progress")
                    },
                    onGenerate: {
                        sendQuickAction("Plan my workouts for the coming week based on my recent progress")
                    }
                )
                .presentationDetents([.large])
            }
            .sheet(isPresented: $showInsightsSheet) {
                InsightsSheetView { actionMessage in
                    sendQuickAction(actionMessage)
                }
                .presentationDetents([.large])
            }
        }
    }

    // MARK: - Welcome

    private var coachWelcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Your coach", systemImage: "figure.pool.swim")
                .font(.title3.weight(.semibold))
            Text("The coach knows your season plan, your swims and your strength days. Ask anything, or start with one of these:")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !APIKeyStore.hasKey {
                Button {
                    showSettings = true
                } label: {
                    Label("Add your Anthropic API key in Settings", systemImage: "key.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
            }
            ForEach(starterPrompts, id: \.self) { prompt in
                Button {
                    sendQuickAction(prompt)
                } label: {
                    HStack {
                        Text(prompt)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!APIKeyStore.hasKey)
            }
        }
        .padding()
    }

    private var starterPrompts: [String] {
        [
            "Plan my first week back in the pool",
            "Weekly check-in: plan next week around my strength days",
            "How do I keep swimming from getting boring?",
            "Walk me through my season plan",
            "Should I join a masters group?"
        ]
    }

    // MARK: - Quick Actions Bar

    private var quickActionsBar: some View {
        HStack(spacing: 8) {
            quickBarButton(
                id: "workouts",
                icon: "figure.pool.swim",
                label: "Workouts",
                count: upcomingWorkouts.count,
                color: .blue
            ) {
                showWorkoutsSheet = true
            }

            quickBarButton(
                id: "insights",
                icon: "sparkles",
                label: "Insights",
                count: currentInsights.count,
                color: .purple
            ) {
                showInsightsSheet = true
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func quickBarButton(id: String, icon: String, label: String, count: Int, color: Color, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(color)
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(label)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                }
                if count > 0 {
                    Text("(\(count))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 40)
            .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count > 0 ? "\(label), \(count)" : label)
        .scaleEffect(pressedAction == id ? 0.95 : 1.0)
        .animation(.easeInOut(duration: 0.1), value: pressedAction)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in pressedAction = id }
                .onEnded { _ in pressedAction = nil }
        )
    }

    private func sendQuickAction(_ text: String) {
        messageText = text
        sendMessage()
    }

    private func selectOption(_ option: CoachOption, for message: ChatMessage) {
        withAnimation {
            selectedOptionIndices[message.id] = option.number - 1
        }
        messageText = "I choose: \(option.title)"
        sendMessage()
    }

    private var swimContext: String {
        var parts: [String] = []

        // Recent swim sessions
        let recentSessions = sessions.prefix(5)
        if !recentSessions.isEmpty {
            var sessionLines = ["RECENT SWIM SESSIONS:"]
            for s in recentSessions {
                var line = "  \(s.date.formatted(date: .abbreviated, time: .omitted)): \(Int(s.distance))yd in \(Int(s.duration))min, difficulty \(s.difficulty)/10"
                if !s.notes.isEmpty { line += " — \(s.notes)" }
                line += ", longest continuous \(Int(s.longestContinuousDistance))yd"
                if let reason = StopReason.describe(s.stopReason) { line += ", stopped because of: \(reason)" }
                if s.isOpenWaterSwim { line += ", OPEN WATER" + (s.waterTemperatureF.map { " \(Int($0))°F" } ?? "") }
                if s.healthKitId != nil { line += " (from Apple Watch)" }

                // Include detailed data if available
                if let data = s.detailedData {
                    var details: [String] = []
                    details.append("Apple Watch data: \(data.sets.count) sets")
                    for (i, set) in data.sets.enumerated() {
                        var setDesc = "Set \(i + 1): \(Int(set.totalDistance))yd"
                        if let swolf = set.averageSWOLF {
                            setDesc += " (avg SWOLF \(Int(swolf)))"
                        }
                        details.append(setDesc)
                    }
                    if let hr = data.averageHeartRate {
                        var hrDesc = "HR avg \(hr) bpm (\(hrZoneLabel(hr)))"
                        if let maxHR = data.maxHeartRate {
                            hrDesc += ", max \(maxHR) bpm"
                        }
                        details.append(hrDesc)
                    }
                    if let swolf = data.averageSWOLF {
                        details.append("Overall SWOLF: \(Int(swolf)) (\(swolfLabel(Int(swolf))))")
                    }
                    if let pace = data.averagePace {
                        details.append("Avg pace: \(formatPace(pace))/100yd")
                    }
                    if let longestSet = data.longestContinuousSet {
                        details.append("Longest single set: \(Int(longestSet.totalDistance))yd")
                    }
                    // Stroke distribution
                    let strokeTypes = data.sets.map(\.strokeType)
                    let uniqueStrokes = Set(strokeTypes)
                    if uniqueStrokes.count > 1 || (uniqueStrokes.count == 1 && uniqueStrokes.first != "Unknown") {
                        details.append("Strokes: \(strokeTypes.joined(separator: ", "))")
                    }
                    line += "\n    " + details.joined(separator: "; ")
                }

                sessionLines.append(line)
            }
            parts.append(sessionLines.joined(separator: "\n"))
        }

        // Overall progress
        if !sessions.isEmpty {
            let totalSwims = sessions.count
            let totalDistance = sessions.reduce(0) { $0 + $1.distance }
            let totalDuration = sessions.reduce(0) { $0 + $1.duration }
            let avgPace = totalDuration > 0 ? totalDistance / totalDuration : 0

            // Find longest single set PR
            let prSession = sessions.filter { $0.longestSingleSet != nil }
                .max { ($0.longestSingleSet?.distance ?? 0) < ($1.longestSingleSet?.distance ?? 0) }
            let prDistance = prSession?.longestSingleSet?.distance
            let prDate = prSession?.date

            var summary = """
            PROGRESS SUMMARY:
              Total swims: \(totalSwims)
              Total distance: \(Int(totalDistance))yd
              Average pace: \(String(format: "%.0f", avgPace))yd/min
              Goal: \(profile.formattedGoal) (event: \(profile.eventName), \(profile.eventDate.formatted(date: .abbreviated, time: .omitted)))
            """
            if let pr = prDistance {
                summary += "\n  Longest single set (no rest >15s): \(Int(pr))yd"
                if let date = prDate {
                    summary += " (achieved \(date.formatted(date: .abbreviated, time: .omitted)))"
                }
            }
            parts.append(summary)
        }

        // Current endurance targets
        if !enduranceTargets.isEmpty {
            var targetLines = ["CURRENT ENDURANCE TARGETS (weekly longest continuous swim):"]
            for t in enduranceTargets {
                var line = "  Week \(t.weekNumber): \(Int(t.targetDistance))yd"
                if let notes = t.coachNotes { line += " — \(notes)" }
                targetLines.append(line)
            }
            parts.append(targetLines.joined(separator: "\n"))
        }

        // Existing upcoming workouts
        if !upcomingWorkouts.isEmpty {
            var workoutLines = ["CURRENT UPCOMING WORKOUTS:"]
            for w in upcomingWorkouts {
                workoutLines.append("  \(w.scheduledDate.formatted(date: .abbreviated, time: .omitted)): \(w.title) — \(w.totalDistance)yd, \(w.focus), effort \(w.effortLevel)")
            }
            parts.append(workoutLines.joined(separator: "\n"))
        }

        return parts.joined(separator: "\n\n")
    }

    private func sendMessage() {
        let text = messageText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        messageText = ""

        // Snapshot the history before inserting the new message so it isn't sent twice.
        let historyWithoutNew = Array(messages)
        let userMessage = ChatMessage(content: text, isUser: true)
        modelContext.insert(userMessage)

        let context = swimContext
        let coachContext = buildCoachContext()
        Task {
            do {
                let response = try await service.sendMessage(
                    userContent: text,
                    conversationHistory: historyWithoutNew,
                    swimContext: context,
                    coachContext: coachContext,
                    modelContext: modelContext
                )
                let assistantMessage = ChatMessage(content: response, isUser: false)
                modelContext.insert(assistantMessage)
            } catch {
                service.errorMessage = error.localizedDescription
            }
        }
    }

    private func shareLastSwim() {
        guard let lastSwim = sessions.first else { return }

        let metrics = TrainingMetrics.compute(swimSessions: Array(sessions), workouts: allWorkouts, profile: profile)
        let longest = metrics.currentLongestContinuous ?? 0
        let progress = profile.goalDistance > 0 ? min(longest / profile.goalDistance * 100, 100) : 0

        var text = """
        Here's my latest swim data:
        - Date: \(lastSwim.date.formatted(date: .abbreviated, time: .omitted))
        - Distance: \(Int(lastSwim.distance))yd
        - Duration: \(Int(lastSwim.duration)) min
        - Difficulty: \(lastSwim.difficulty)/10
        """

        if !lastSwim.notes.isEmpty {
            text += "\n- Notes: \(lastSwim.notes)"
        }

        // Include detailed data if available
        if let data = lastSwim.detailedData {
            text += "\n- Source: Apple Watch"
            if let swolf = data.averageSWOLF {
                text += "\n- SWOLF: \(Int(swolf))"
            }
            if let pace = data.averagePace {
                text += "\n- Pace: \(formatPace(pace))/100yd"
            }
            if let hr = data.averageHeartRate {
                text += "\n- Avg HR: \(hr) bpm"
            }
            text += "\n- Sets: \(data.sets.count)"
        }

        text += "\n- Longest continuous: \(Int(lastSwim.longestContinuousDistance))yd"
        if let reason = StopReason.describe(lastSwim.stopReason) {
            text += "\n- What made me stop or rest: \(reason)"
        }
        if lastSwim.isOpenWaterSwim {
            text += "\n- Open water" + (lastSwim.waterTemperatureF.map { ", water \(Int($0))°F" } ?? "")
        }
        text += "\n\nProgress toward the \(Int(profile.goalDistance).formatted()) yd continuous goal: \(String(format: "%.0f", progress))% (longest continuous this season: \(Int(longest))yd)"

        let recentSwims = sessions.prefix(3)
        if recentSwims.count > 1 {
            text += "\n\nLast \(recentSwims.count) swims:"
            for swim in recentSwims {
                text += "\n  \(swim.date.formatted(date: .abbreviated, time: .omitted)): \(Int(swim.distance))yd in \(Int(swim.duration))min (difficulty \(swim.difficulty)/10)"
            }
        }

        text += "\n\nPlease look at how this went and plan my workouts for the coming week."

        messageText = text
        sendMessage()
    }

    private func clearChat() {
        for m in messages { modelContext.delete(m) }
        try? modelContext.save()
        selectedOptionIndices = [:]
        cardWorkouts = []
        workoutCardStatus = nil
    }

    private func consumePendingPrompt() {
        if let prompt = AppRouter.shared.pendingCoachPrompt {
            messageText = prompt
            AppRouter.shared.pendingCoachPrompt = nil
        }
    }

    private func buildCoachContext() -> CoachContext {
        let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(sessions, workouts: allWorkouts), workouts: allWorkouts.map(WorkoutPoint.init),
                                             profile: profile, phases: phases.map(\.snapshot))
        return CoachContext(
            profile: profile,
            phases: phases.map(\.snapshot),
            notes: coachNotes.map { CoachNoteSnapshot(text: $0.text, category: $0.category, createdAt: $0.createdAt) },
            metrics: TrainingMetrics.compute(swimSessions: Array(sessions), workouts: allWorkouts, profile: profile),
            strengthSessions: StrengthStore.shared.sessions,
            timeTrials: sessions.filter { $0.isTimeTrial == true }.sorted { $0.date < $1.date }
                .map { (date: $0.date, distance: $0.distance, minutes: $0.duration) },
            projection: snapshot.projection,
            readiness: RaceReadiness.items(swims: sessions.map(MilestoneSwim.init), profile: profile, phases: phases.map(\.snapshot)),
            raceDay: RaceDayCheck.make(swims: sessions.map(MilestoneSwim.init), snapshot: snapshot, profile: profile, phases: phases.map(\.snapshot))
        )
    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        if service.isLoading {
            withAnimation { proxy.scrollTo("loading", anchor: .bottom) }
        } else if let lastMessage = messages.last {
            withAnimation { proxy.scrollTo(lastMessage.id, anchor: .bottom) }
        }
    }

    private func refreshInsights() {
        insightsService.generateInsights(sessions: Array(sessions)) { actionMessage in
            messageText = actionMessage
            sendMessage()
        }
        withAnimation {
            currentInsights = insightsService.insights
        }
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    var selectedOptionIndex: Int? = nil
    var onOptionSelected: ((CoachOption) -> Void)? = nil

    var body: some View {
        if !message.isUser, let reply = CoachReply.decode(message.content) {
            CoachReplyCard(reply: reply, selectedIndex: selectedOptionIndex) { index, title in
                onOptionSelected?(CoachOption(number: index + 1, title: title, description: ""))
            }
            .padding(.horizontal)
        } else if !message.isUser, let parsed = parseCoachOptions(from: message.content) {
            // Coach message with options
            VStack(alignment: .leading, spacing: 8) {
                if !parsed.textBefore.isEmpty {
                    HStack {
                        Text(parsed.textBefore)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color(.systemGray5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 60)
                    }
                    .padding(.horizontal)
                }

                CoachOptionCardsView(
                    options: parsed.options,
                    selectedIndex: selectedOptionIndex,
                    onSelect: { option in
                        onOptionSelected?(option)
                    }
                )

                if !parsed.textAfter.isEmpty {
                    HStack {
                        Text(parsed.textAfter)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color(.systemGray5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 60)
                    }
                    .padding(.horizontal)
                }
            }
        } else {
            // Regular message bubble
            HStack {
                if message.isUser { Spacer(minLength: 60) }

                CollapsibleText(text: message.content, collapse: !message.isUser)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        message.isUser ? Color.blue : Color(.systemGray5),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .foregroundStyle(message.isUser ? .white : .primary)

                if !message.isUser { Spacer(minLength: 60) }
            }
            .padding(.horizontal)
        }
    }
}

#Preview {
    ChatView()
        .modelContainer(for: [SwimSession.self, ChatMessage.self, Workout.self, EnduranceTarget.self, SeasonPhase.self, CoachNote.self], inMemory: true)
}
