import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Bindable private var store = ProfileStore.shared
    @Query(sort: \CoachNote.createdAt, order: .reverse) private var notes: [CoachNote]

    @AppStorage("healthKitEnabled") private var healthKitEnabled = false
    @State private var healthKitManager = HealthKitManager()
    @State private var apiKey = APIKeyStore.apiKey
    @State private var showRegenerateConfirm = false
    @State private var saveError: String?
    @State private var initialEventDay: Date?
    @State private var initialSeasonStart: Date?

    var body: some View {
        NavigationStack {
            Form {
                appearanceSection
                eventSection
                goalSection
                weekSection
                strengthSection
                fitnessSection
                poolSection
                aboutSection
                coachSection
                notesSection
                healthSection
                remindersSection
                Section {
                    Toggle("Send this week's swims to Apple Watch", isOn: $store.profile.autoSendToWatch)
                } header: {
                    Text("Apple Watch")
                } footer: {
                    Text("Planned swims appear in the Watch's Workout app on their day, set by set with rests. You can also send one from any workout.")
                }

                Section {
                    Picker("Water temperature", selection: $store.profile.waterTempStation) {
                        ForEach(NOAA.temperatureStations) { Text($0.name).tag($0.id) }
                    }
                    Picker("Tides", selection: $store.profile.tideStation) {
                        ForEach(NOAA.tideStations) { Text($0.name).tag($0.id) }
                    }
                } header: {
                    Text("Bay Conditions (NOAA)")
                } footer: {
                    Text("Shown on open water days and in the open water phases. Only the station id is sent to NOAA.")
                }
                TripsSection()
                planSection
                RecordExclusionsSection()
                ClaudeBridgeSection()
                aboutAppSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                initialEventDay = Calendar.current.startOfDay(for: store.profile.eventDate)
                initialSeasonStart = store.profile.seasonStart
            }
            .onDisappear { regenerateIfDatesChanged() }
            .onChange(of: apiKey) { _, newValue in APIKeyStore.apiKey = newValue }
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .confirmationDialog("Reset the season plan to default dates?", isPresented: $showRegenerateConfirm, titleVisibility: .visible) {
                Button("Reset Plan", role: .destructive) { regeneratePlan() }
            } message: {
                Text("Any changes the coach made to phase dates or milestones will be replaced.")
            }
        }
    }

    // MARK: - Sections

    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.dark.rawValue

    private var appearanceSection: some View {
        Section("Appearance") {
            Picker("Appearance", selection: $appearance) {
                ForEach(AppAppearance.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
    }

    private var eventSection: some View {
        Section {
            TextField("Event name", text: $store.profile.eventName)
            DatePicker("Event date", selection: $store.profile.eventDate, displayedComponents: .date)
            Stepper(value: $store.profile.eventDistanceMiles, in: 0.25...10, step: 0.25) {
                LabeledContent("Distance", value: "\(store.profile.eventDistanceMiles.formatted()) mi")
            }
            Stepper(value: $store.profile.qualifyingMinutesPerMile, in: 20...90, step: 1) {
                LabeledContent("Cut-off pace", value: "\(Int(store.profile.qualifyingMinutesPerMile)) min/mile")
            }
        } header: {
            Text("Event")
        } footer: {
            Text("Check the date and cut-off pace against the event's official rules; the defaults are placeholders. Changing the event date rebuilds the season plan when you close Settings, replacing coach edits to it.")
        }
    }

    private var goalSection: some View {
        Section("Pool Goal") {
            Stepper(value: $store.profile.goalDistance, in: 500...10_000, step: 100) {
                LabeledContent("Continuous", value: "\(Int(store.profile.goalDistance).formatted()) yd")
            }
            DatePicker("Reach it by", selection: $store.profile.goalDate, displayedComponents: .date)
            DatePicker("Training starts", selection: $store.profile.trainingStartDate, displayedComponents: .date)
        }
    }

    private var weekSection: some View {
        Section {
            Stepper(value: $store.profile.swimDaysPerWeek, in: 1...7) {
                LabeledContent("Swims per week", value: "\(store.profile.swimDaysPerWeek)")
            }
            WeekdayPicker(title: "Usual swim days", selection: $store.profile.preferredSwimDays)
            Stepper(value: $store.profile.minimumWeekSwims, in: 1...7) {
                LabeledContent("Kept week: swims", value: "\(store.profile.minimumWeekSwims)")
            }
            Stepper(value: $store.profile.minimumSwimMinutes, in: 5...90, step: 5) {
                LabeledContent("Kept week: minutes each", value: "\(store.profile.minimumSwimMinutes)")
            }
        } header: {
            Text("Swim Week")
        } footer: {
            Text("Swim on any days you like; your usual days are only where swims are suggested. A week is kept when you swim at least \(store.profile.minimumWeekSwims) times and one of them is the longer swim; swims beyond that are optional. The last \(WeekPlanner.finalStretchWeeks) weeks before the event plan at least \(WeekPlanner.finalStretchSwims) a week, one of them in open water. A swim counts when it lasts \(store.profile.minimumSwimMinutes) minutes or covers at least \(Int(SwimCount.planShare * 100))% of the yards planned for it.")
        }
    }

    private var strengthSection: some View {
        Section {
            WeekdayPicker(title: "Usual strength days", selection: $store.profile.strengthDays)
            WeekdayPicker(title: "Heavy leg days", selection: $store.profile.heavyLegDays)
        } header: {
            Text("Strength Training")
        } footer: {
            Text("Trade strength and swim days freely. The plan avoids suggesting the longer swim the day after heavy legs.")
        }
    }

    private var fitnessSection: some View {
        Section {
            Stepper(value: Binding(
                get: { store.profile.currentLongestOverride ?? 0 },
                set: { store.profile.currentLongestOverride = $0 > 0 ? $0 : nil }
            ), in: 0...10_000, step: 25) {
                LabeledContent("Longest continuous", value: store.profile.currentLongestOverride.map { "\(Int($0)) yd" } ?? "Not set")
            }
        } header: {
            Text("Starting Point")
        } footer: {
            Text("Your estimate, used until you log a swim this season. After that the app uses your logged swims.")
        }
    }

    private var poolSection: some View {
        Section {
            Stepper(value: $store.profile.poolLength, in: 10...100, step: 5) {
                LabeledContent("Pool length", value: "\(store.profile.poolLength) \(store.profile.poolUnit.shortLabel)")
            }
            Picker("Unit", selection: $store.profile.poolUnit) {
                ForEach(PoolUnit.allCases) { Text($0.label).tag($0) }
            }
        } header: {
            Text("Pool")
        } footer: {
            Text("The app shows distances in yards. The pool setting tells the coach how to write sets.")
        }
    }

    private var aboutSection: some View {
        Section {
            TextField("About you", text: $store.profile.athleteNotes, axis: .vertical)
                .lineLimit(3...10)
        } header: {
            Text("About You")
        } footer: {
            Text("Background the coach should know. Sent with every coach message.")
        }
    }

    @AppStorage(CoachConversation.notifyKey) private var notifyReplies = true

    private var coachSection: some View {
        Section {
            SecureField("sk-ant-…", text: $apiKey)
                .textContentType(.password)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Picker("Model", selection: Binding(
                get: { AthleteProfile.modelChoices.contains { $0.id == store.profile.aiModel } ? store.profile.aiModel : "custom" },
                set: { new in
                    UserDefaults.standard.set(true, forKey: ProfileStore.modelChosenKey)
                    if new != "custom" { store.profile.aiModel = new }
                }
            )) {
                ForEach(AthleteProfile.modelChoices, id: \.id) { choice in
                    VStack(alignment: .leading) {
                        Text(choice.label)
                        Text(choice.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(choice.id)
                }
                Text("Custom…").tag("custom")
            }
            .pickerStyle(.navigationLink)
            if !AthleteProfile.modelChoices.contains(where: { $0.id == store.profile.aiModel }) {
                TextField("Model id", text: Binding(
                    get: { store.profile.aiModel },
                    set: { store.profile.aiModel = $0; UserDefaults.standard.set(true, forKey: ProfileStore.modelChosenKey) }
                ))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.body.monospaced())
            }
            Toggle("Notify me when the coach replies", isOn: $notifyReplies)
        } header: {
            Text("Coach")
        } footer: {
            Text("Your Anthropic API key is stored in the iOS Keychain on this device and only sent to the Anthropic API. If you leave the app while the coach is answering, you get a notification when the answer is ready.")
        }
    }

    @ViewBuilder
    private var notesSection: some View {
        Section {
            if notes.isEmpty {
                Text("The coach saves notes here when you mention injuries, preferences or what felt hard.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(notes) { note in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(note.text)
                        Text("\(note.category.capitalized) · \(note.createdAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete(perform: deleteNotes)
            }
        } header: {
            Text("Coach Notes")
        }
    }

    private var healthSection: some View {
        Section {
            Toggle("Import from Apple Health", isOn: $healthKitEnabled)
                .onChange(of: healthKitEnabled) { _, newValue in
                    if newValue {
                        Task { await healthKitManager.requestAuthorization() }
                    }
                }
        } header: {
            Text("Apple Health")
        } footer: {
            Text("Import swim workouts recorded on Apple Watch.")
        }
    }

    private var remindersSection: some View {
        Section {
            Toggle("Workout reminders", isOn: $store.profile.workoutRemindersEnabled)
            if store.profile.workoutRemindersEnabled {
                Picker("Remind me at", selection: $store.profile.workoutReminderHour) {
                    ForEach(5..<22) { hour in
                        Text(hourLabel(hour)).tag(hour)
                    }
                }
            }
            Toggle("Sunday check-in", isOn: $store.profile.weeklyCheckInEnabled)
        } header: {
            Text("Reminders")
        } footer: {
            Text("Reminders arrive on days with a planned workout. The Sunday check-in (6 PM) opens the coach to plan next week.")
        }
        .onChange(of: store.profile.workoutRemindersEnabled) { _, on in if on { requestNotifications() } }
        .onChange(of: store.profile.weeklyCheckInEnabled) { _, on in if on { requestNotifications() } }
    }

    private func hourLabel(_ hour: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(hour: hour)) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    private func requestNotifications() {
        Task {
            let allowed = await NotificationService.shared.requestAuthorization()
            if !allowed {
                saveError = "Notifications are turned off for this app. Turn them on in the Settings app to get reminders."
            }
        }
    }

    private var planSection: some View {
        Section {
            Button("Reset Season Plan to Defaults", role: .destructive) {
                showRegenerateConfirm = true
            }
        }
    }

    private var aboutAppSection: some View {
        Section {
            LabeledContent("Version", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
        }
    }

    // MARK: - Actions

    /// Rebuilds the plan once, when Settings closes, and only if the event day or season week really changed.
    private func regenerateIfDatesChanged() {
        guard let initialEventDay, let initialSeasonStart else { return }
        let eventChanged = Calendar.current.startOfDay(for: store.profile.eventDate) != initialEventDay
        let startChanged = store.profile.seasonStart != initialSeasonStart
        if eventChanged || startChanged {
            regeneratePlan()
            self.initialEventDay = Calendar.current.startOfDay(for: store.profile.eventDate)
            self.initialSeasonStart = store.profile.seasonStart
        }
    }

    private func regeneratePlan() {
        SeasonPlanStore.regenerate(modelContext, profile: store.profile)
    }

    private func deleteNotes(at offsets: IndexSet) {
        for index in offsets { modelContext.delete(notes[index]) }
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// Multi-select of weekdays as a row of toggle buttons.
struct WeekdayPicker: View {
    let title: String
    @Binding var selection: [Int]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            HStack(spacing: 6) {
                ForEach(orderedDays, id: \.self) { day in
                    let isOn = selection.contains(day)
                    Button {
                        if isOn {
                            selection.removeAll { $0 == day }
                        } else {
                            selection.append(day)
                            selection.sort()
                        }
                    } label: {
                        Text(AthleteProfile.weekdayName(day, short: true).prefix(2))
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(isOn ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(isOn ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(AthleteProfile.weekdayName(day))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var orderedDays: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }
}


/// Settings → Swims left out of records: the athlete's exclusions and swims that look wrongly recorded.
struct RecordExclusionsSection: View {
    @Query(sort: \SwimSession.date, order: .reverse) private var sessions: [SwimSession]
    @State private var refresh = 0

    var body: some View {
        let _ = refresh
        let excluded = RecordExclusions.excluded()
        let suspects = PaceFilter.suspects(Array(sessions))
        let fixed = sessions.filter { $0.poolFixFactor != nil }
        if !excluded.isEmpty || !suspects.isEmpty || !fixed.isEmpty {
            Section {
                ForEach(suspects) { sus in
                    if let swim = sessions.first(where: { $0.recordKey == sus.key }) {
                        NavigationLink {
                            SessionDetailView(session: swim)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(sus.date.formatted(date: .abbreviated, time: .omitted)) · pool length looks wrong")
                                Text("\(formatPace(sus.pace / 60))/100 vs usual \(formatPace(sus.usualPace / 60)); \(sus.lengthText)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                ForEach(excluded.sorted(by: { $0.value < $1.value }), id: \.key) { key, label in
                    HStack {
                        Text(label)
                        Spacer()
                        Button("Restore") { RecordExclusions.restore(key); refresh += 1 }
                            .buttonStyle(.borderless)
                    }
                }
                ForEach(fixed) { swim in
                    HStack {
                        Text("\(swim.date.formatted(date: .abbreviated, time: .omitted)) · pool length fixed")
                        Spacer()
                        Button("Undo") { swim.undoPoolFix(); try? swim.modelContext?.save(); refresh += 1 }
                            .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Swims Left Out of Records")
            } footer: {
                Text("Left-out swims still count in your totals. Swims whose pool length looks wrong are left out of records and pace charts until you fix or confirm them.")
            }
        }
    }
}
