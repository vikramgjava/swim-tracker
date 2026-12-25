import SwiftUI
import SwiftData

/// First-run setup: confirm the event, the week shape and the starting point, then connect Health and the coach.
struct OnboardingView: View {
    static let doneKey = "didOnboard.v1"

    @Environment(\.modelContext) private var modelContext
    @Bindable private var store = ProfileStore.shared
    @AppStorage("healthKitEnabled") private var healthKitEnabled = false
    @AppStorage(OnboardingView.doneKey) private var didOnboard = false
    @State private var step = 0
    @State private var apiKey = APIKeyStore.apiKey
    @State private var healthKitManager = HealthKitManager()

    private let lastStep = 3

    var body: some View {
        NavigationStack {
            Form {
                switch step {
                case 0: eventStep
                case 1: weekStep
                case 2: startStep
                default: connectStep
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if step > 0 {
                        Button("Back") { withAnimation { step -= 1 } }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(step == lastStep ? "Start Training" : "Next") {
                        if step == lastStep { finish() } else { withAnimation { step += 1 } }
                    }
                    .bold()
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) {
                    ForEach(0...lastStep, id: \.self) { i in
                        Capsule()
                            .fill(i <= step ? Color.accentColor : Color(.tertiarySystemFill))
                            .frame(height: 4)
                    }
                }
                .padding()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(step + 1) of \(lastStep + 1)")
            }
        }
        .interactiveDismissDisabled()
    }

    private var title: String {
        switch step {
        case 0: return "Your Event"
        case 1: return "Your Week"
        case 2: return "Starting Point"
        default: return "Connect"
        }
    }

    private var eventStep: some View {
        Group {
            Section {
                Text("Let's set up your season. Everything here can be changed later in Settings.")
                    .foregroundStyle(.secondary)
            }
            Section {
                TextField("Event name", text: $store.profile.eventName)
                DatePicker("Event date", selection: $store.profile.eventDate, in: Date.now..., displayedComponents: .date)
                Stepper(value: $store.profile.eventDistanceMiles, in: 0.25...10, step: 0.25) {
                    LabeledContent("Distance", value: "\(store.profile.eventDistanceMiles.formatted()) mi")
                }
                Stepper(value: $store.profile.qualifyingMinutesPerMile, in: 20...90) {
                    LabeledContent("Cut-off pace", value: "\(Int(store.profile.qualifyingMinutesPerMile)) min/mile")
                }
            } footer: {
                Text("The date and cut-off are placeholders until the event publishes its rules. Please check them.")
            }
            Section {
                Stepper(value: $store.profile.goalDistance, in: 500...10_000, step: 100) {
                    LabeledContent("Pool goal", value: "\(Int(store.profile.goalDistance).formatted()) yd continuous")
                }
                DatePicker("Reach it by", selection: $store.profile.goalDate, displayedComponents: .date)
            } footer: {
                Text("A continuous pool swim longer than the event, about a month before it, gives you a margin for currents and cold.")
            }
        }
    }

    private var weekStep: some View {
        Group {
            Section {
                Stepper(value: $store.profile.swimDaysPerWeek, in: 1...7) {
                    LabeledContent("Swims per week", value: "\(store.profile.swimDaysPerWeek)")
                }
                WeekdayPicker(title: "Usual swim days", selection: $store.profile.preferredSwimDays)
            }
            Section {
                WeekdayPicker(title: "Usual strength days", selection: $store.profile.strengthDays)
                WeekdayPicker(title: "Heavy leg days", selection: $store.profile.heavyLegDays)
            } footer: {
                Text("These are only a starting point. Each week you can swim on any days and trade them with strength days.")
            }
            Section {
                Stepper(value: $store.profile.minimumWeekSwims, in: 1...7) {
                    LabeledContent("Kept week: swims", value: "\(store.profile.minimumWeekSwims)")
                }
                Stepper(value: $store.profile.minimumSwimMinutes, in: 5...90, step: 5) {
                    LabeledContent("Minutes each", value: "\(store.profile.minimumSwimMinutes)")
                }
            } header: {
                Text("Minimum Week")
            } footer: {
                Text("Busy weeks happen. Hitting this minimum, with one of the swims the longer one, keeps your streak alive. A planned swim counts even when it's shorter.")
            }
        }
    }

    private var startStep: some View {
        Group {
            Section {
                DatePicker("When do you start?", selection: $store.profile.trainingStartDate, in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date)
            } footer: {
                Text("Nothing is planned or counted before this day. Week one starts here.")
            }
            Section {
                Stepper(value: Binding(
                    get: { store.profile.currentLongestOverride ?? 0 },
                    set: { store.profile.currentLongestOverride = $0 > 0 ? $0 : nil }
                ), in: 0...10_000, step: 25) {
                    LabeledContent("Longest swim without stopping", value: store.profile.currentLongestOverride.map { "\(Int($0)) yd" } ?? "Not sure")
                }
            } footer: {
                Text("Your honest guess today. It's fine to start small; the first phase is about the habit.")
            }
            Section("Pool") {
                Stepper(value: $store.profile.poolLength, in: 10...100, step: 5) {
                    LabeledContent("Pool length", value: "\(store.profile.poolLength) \(store.profile.poolUnit.shortLabel)")
                }
                Picker("Unit", selection: $store.profile.poolUnit) {
                    ForEach(PoolUnit.allCases) { Text($0.label).tag($0) }
                }
            }
            Section {
                TextField("About you", text: $store.profile.athleteNotes, axis: .vertical)
                    .lineLimit(3...8)
            } header: {
                Text("Anything the Coach Should Know")
            }
        }
    }

    private var connectStep: some View {
        Group {
            Section {
                Toggle("Import swims from Apple Health", isOn: $healthKitEnabled)
                    .onChange(of: healthKitEnabled) { _, on in
                        if on { Task { await healthKitManager.requestAuthorization() } }
                    }
            } footer: {
                Text("New Apple Watch swims are added automatically when you open the app, and you'll get a quick \"how did it go?\" question.")
            }
            Section {
                Toggle("Workout reminders", isOn: $store.profile.workoutRemindersEnabled)
                Toggle("Sunday check-in", isOn: $store.profile.weeklyCheckInEnabled)
            } footer: {
                Text("Optional nudges on planned swim days, and a Sunday prompt to plan the week with the coach.")
            }
            .onChange(of: store.profile.workoutRemindersEnabled) { _, on in if on { requestNotifications() } }
            .onChange(of: store.profile.weeklyCheckInEnabled) { _, on in if on { requestNotifications() } }
            Section {
                SecureField("Anthropic API key (sk-ant-…)", text: $apiKey)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } header: {
                Text("Coach")
            } footer: {
                Text("Stored in the Keychain on this phone. You can add it later in Settings.")
            }
        }
    }

    private func requestNotifications() {
        Task { _ = await NotificationService.shared.requestAuthorization() }
    }

    private func finish() {
        if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            APIKeyStore.apiKey = apiKey
        }
        store.profile.trainingStartDate = Calendar.current.startOfDay(for: max(store.profile.trainingStartDate, Calendar.current.startOfDay(for: .now)))
        SeasonPlanStore.regenerate(modelContext, profile: store.profile)
        PlanActions.ensureWeekPlanned(in: modelContext)
        Haptics.success()
        didOnboard = true
    }
}
