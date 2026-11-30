import SwiftUI
import SwiftData

/// Compact current-phase summary for the Upcoming tab.
struct SeasonPlanSummary: View {
    let phases: [SeasonPhase]
    var today: Date = .now
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var profile: AthleteProfile { ProfileStore.shared.profile }

    var body: some View {
        if let current = SeasonPlanner.currentPhase(in: phases.map(\.snapshot), on: today) {
            let weeksLeft = SeasonPlanner.weeksRemaining(in: current, from: today)
            let daysToEvent = SeasonCalendar.days(from: today, to: profile.eventDate)
            VStack(alignment: .leading, spacing: 10) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(current.name, systemImage: current.kind.systemImage)
                            .font(.headline)
                        Text(weeksLeft == 1 ? "1 week left" : "\(weeksLeft) weeks left")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Label(current.name, systemImage: current.kind.systemImage)
                            .font(.headline)
                        Spacer(minLength: 8)
                        Text(weeksLeft == 1 ? "1 week left" : "\(weeksLeft) weeks left")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(current.focus)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Label {
                    Text(current.milestone)
                } icon: {
                    Image(systemName: current.milestoneMet ? "checkmark.seal.fill" : "flag")
                        .foregroundStyle(current.milestoneMet ? .green : .orange)
                }
                .font(.subheadline)
                PhaseTimeline(phases: phases.map(\.snapshot), current: current, today: today)
                    .frame(height: 8)
                    .padding(.top, 2)
                Text(daysToEvent >= 0
                     ? "\(daysToEvent) days to \(profile.eventName)"
                     : "\(profile.eventName) was \(-daysToEvent) days ago")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        } else {
            Text("No season plan yet.")
                .foregroundStyle(.secondary)
        }
    }
}

/// A thin bar showing every phase in proportion, with the current position marked.
struct PhaseTimeline: View {
    let phases: [PhaseSpec]
    let current: PhaseSpec?
    var today: Date = .now

    var body: some View {
        GeometryReader { geo in
            let sorted = phases.sorted { $0.order < $1.order }
            let total = max(sorted.reduce(0) { $0 + $1.lengthInDays }, 1)
            HStack(spacing: 2) {
                ForEach(sorted) { phase in
                    Capsule()
                        .fill(phase.order == current?.order ? Color.accentColor : phase.endDate < today ? Color.accentColor.opacity(0.45) : Color(.tertiarySystemFill))
                        .frame(width: max(geo.size.width * CGFloat(phase.lengthInDays) / CGFloat(total) - 2, 2))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Full list of phases.
struct SeasonPlanView: View {
    @Query(sort: \SeasonPhase.order) private var phases: [SeasonPhase]
    @State private var showSettings = false

    private var profile: AthleteProfile { ProfileStore.shared.profile }

    var body: some View {
        List {
            Section {
                LabeledContent("Event", value: profile.eventName)
                LabeledContent("Date", value: profile.eventDate.formatted(date: .long, time: .omitted))
                LabeledContent("Pool goal", value: profile.formattedGoal)
            }
            let current = SeasonPlanner.currentPhase(in: phases.map(\.snapshot))
            ForEach(phases) { phase in
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(phase.name, systemImage: phase.kind.systemImage)
                                .font(.headline)
                            Spacer()
                            if phase.order == current?.order {
                                Text("Now")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        Text("\(phase.startDate.formatted(.dateTime.month(.abbreviated).day())) – \(phase.endDate.formatted(.dateTime.month(.abbreviated).day().year())) · \(weeks(phase)) weeks")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(phase.focus)
                            .font(.subheadline)
                        Label(phase.milestone, systemImage: phase.milestoneMet ? "checkmark.seal.fill" : "flag")
                            .font(.subheadline)
                            .foregroundStyle(phase.milestoneMet ? .green : .primary)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            }
            Section {
                Button("Change Event Date or Goal") { showSettings = true }
            } footer: {
                Text("The coach can move phases when life gets in the way. Changing the event date rebuilds the plan.")
            }
        }
        .navigationTitle("Season Plan")
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    private func weeks(_ phase: SeasonPhase) -> Int {
        max(Int((Double(phase.snapshot.lengthInDays) / 7).rounded()), 1)
    }
}
