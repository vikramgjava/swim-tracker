import SwiftUI
import SwiftData
import Charts

// MARK: - StatisticsView

/// Statistics is depth (the Dashboard is "now and next"). Organised around five questions, each with a computed
/// one-line takeaway, one primary chart and secondary charts behind "More".
struct StatisticsView: View {
    @Query(sort: \SwimSession.date) private var allSessions: [SwimSession]
    @Query(sort: \EnduranceTarget.weekNumber) private var enduranceTargets: [EnduranceTarget]
    @Query(sort: \Workout.scheduledDate) private var allWorkouts: [Workout]
    @Query(sort: \SeasonPhase.order) private var phases: [SeasonPhase]
    @AppStorage("statsRange") private var rangeRaw = StatsRange.season.rawValue
    @Bindable private var router = AppRouter.shared

    private var range: StatsRange { StatsRange(rawValue: rangeRaw) ?? .season }
    private var profile: AthleteProfile { ProfileStore.shared.profile }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    if allSessions.isEmpty {
                        ContentUnavailableView("No Swims Yet", systemImage: "chart.xyaxis.line",
                                               description: Text("Log or import a swim. Charts fill in as you train."))
                            .padding(.top, 60)
                    } else {
                        content
                            .padding(.vertical)
                    }
                }
                .background(Color(.systemGroupedBackground))
                .navigationTitle("Statistics")
                .onAppear { scroll(proxy) }
                .onChange(of: router.statsAnchor) { scroll(proxy) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let anchor = router.statsAnchor else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            withAnimation { proxy.scrollTo(anchor, anchor: .top) }
            router.statsAnchor = nil
        }
    }

    @ViewBuilder
    private var content: some View {
        let phaseSpecs = phases.map(\.snapshot)
        let excluded = PaceFilter.excludedKeys(allSessions)
        let allSwims = ChartSwim.build(from: allSessions, excluded: excluded)
        let seasonSwimCount = allSessions.filter { $0.date >= profile.seasonStart }.count
        // A new season with almost no swims would empty every chart: fall back to the last 12 months and say so.
        let seasonFallback = range == .season && seasonSwimCount < 3 && allSessions.count > seasonSwimCount
        let start = seasonFallback
            ? (Calendar.current.date(byAdding: .month, value: -12, to: .now) ?? profile.seasonStart)
            : range.start(profile: profile, earliest: allSessions.first?.date)
        let swims = allSwims.filter { $0.date >= start }
        let rangeSessions = allSessions.filter { $0.date >= start }
        let snapshot = ProgressSnapshot.make(sessions: SessionPoint.points(allSessions, workouts: allWorkouts), workouts: allWorkouts.map(WorkoutPoint.init),
                                             profile: profile, phases: phaseSpecs)
        let plannedYards = SwimCount.plannedYards(for: allSessions, workouts: allWorkouts)
        let longMarks = LongSwim.marks(for: allSessions, workouts: allWorkouts)
        let comparisonSwims = allSessions.indices.map { i in
            var swim = RecordsComparison.Swim(allSessions[i])
            swim.plannedYards = plannedYards[i]
            swim.isLongSwim = longMarks[i]
            return swim
        }
        let technique = rangeSessions.compactMap(TechniqueAnalytics.SwimData.init)
        let poolYards = profile.poolUnit == .yards ? Double(profile.poolLength) : Double(profile.poolLength) * 1.09361
        let now = Date.now
        let weekly: ([(date: Date, value: Double)]) -> [TechniqueAnalytics.WeekValue] = { TechniqueAnalytics.weekly($0, from: start, to: now) }
        let strokes = weekly(technique.compactMap { s in TechniqueAnalytics.strokesPerLength(s, poolYards: poolYards).map { (s.date, $0) } })
        let recordSwims = allSessions.filter { !excluded.contains($0.recordKey) }.map(RecordsComparison.Swim.init)
        let tests = allSessions.filter { $0.isTimeTrial == true }.map { ThresholdPace.Test(date: $0.date, distance: $0.distance, minutes: $0.duration) }
        let weeksInRange = snapshot.metrics.seasonWeeks.filter { $0.weekStart >= SeasonCalendar.weekStart(for: start) }

        LazyVStack(alignment: .leading, spacing: 28) {
            // 0. Range and what changed
            VStack(alignment: .leading, spacing: 10) {
                Picker("Range", selection: $rangeRaw) {
                    ForEach(StatsRange.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                if seasonFallback {
                    Label("This season (from \(profile.seasonStart.formatted(.dateTime.month(.abbreviated).day()))) has \(seasonSwimCount) swim\(seasonSwimCount == 1 ? "" : "s"), so these sections show the last 12 months. Change the season start in Settings → Pool Goal.",
                          systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                WhatChangedStrip(movers: StatsInsights.movers(swims: allSwims))
            }
            .padding(.horizontal)

            // 1. On track: the Dashboard card's own answer, always for this season
            let raceDay = RaceDayCheck.make(swims: allSessions.map(MilestoneSwim.init), snapshot: snapshot, profile: profile, phases: phaseSpecs)
            StatQuestion(id: "ontrack", title: "Am I on track?", takeaway: raceDay.sentence) {
                ChartCard { LongestSwimChart(swims: allSwims, phases: phaseSpecs, profile: profile, projection: raceDay.drawableProjection) }
                ChartCard { RacePaceCard(result: RacePaceReadiness.compute(recordSwims, tests: tests,
                                                                          minutesPerMile: profile.qualifyingMinutesPerMile,
                                                                          raceYards: profile.eventDistanceYards)) }
            } more: {
                ChartCard { MileProjectionChart(swims: swims, profile: profile) }
                EnduranceProgressionSection(sessions: allSessions, raceDay: raceDay, enduranceTargets: enduranceTargets, phases: phaseSpecs)
            }

            // 2. Fitter
            let easySeries = StatsInsights.easyPaceSeries(swims: swims, from: start)
            StatQuestion(id: "fitter", title: "Am I getting fitter?", takeaway: StatsInsights.fitnessTakeaway(series: easySeries)) {
                TakeawayCard(title: "Easy pace per 100 yd (swims rated 6/10 or easier)",
                             series: easySeries,
                             lowerIsBetter: true, format: { formatPace($0) },
                             headline: { "\(formatPace($0)) per 100 yd at easy effort" },
                             action: "Faster at the same easy effort is the clearest sign of fitness.",
                             needed: 3, have: swims.filter { $0.effort <= 6 && $0.avgPace != nil }.count)
                HeartRateTrendCard(trend: HeartRateInsights.trend(swims: allSwims))
            } more: {
                ChartCard { PaceCurveChart(points: PaceCurve.compute(recordSwims)) }
                ChartCard { ThresholdPaceChart(series: ThresholdPace.series(tests)) }
                ChartCard { PaceAtHeartRateChart(swims: swims) }
                TakeawayCard(title: "Pace fade in your longest swim",
                             series: weekly(technique.compactMap { s in TechniqueAnalytics.paceFade(s).map { (s.date, $0) } }),
                             lowerIsBetter: true, format: { String(format: "%+.0f%%", $0) },
                             headline: { $0 > 0 ? "Last third \(Int($0.rounded()))% slower than the first" : "Even or faster finish (\(Int($0.rounded()))%)" },
                             action: "For a long crossing, start slower and finish even. Aim for under 5%.",
                             needed: 3, have: technique.filter { TechniqueAnalytics.paceFade($0) != nil }.count)
                ChartCard { LongSwimMinutesChart(swims: swims, since: start) }
            }

            // 3. Consistent
            let monthSwims = allSessions.indices.map { i in
                let s = allSessions[i]
                return MonthlyProgress.Swim(date: s.date, yards: s.distance, longest: s.longestContinuousDistance, minutes: s.duration,
                                            plannedYards: plannedYards[i], isLongSwim: longMarks[i])
            }
            let months = MonthlyProgress.months(monthSwims)
            StatQuestion(id: "consistent", title: "Am I consistent?", takeaway: StatsInsights.consistencyTakeaway(metrics: snapshot.metrics)) {
                ChartCard { WeekVsWeekCard(swims: monthSwims) }
                MonthlyProgressCard(months: months, swims: monthSwims)
                ChartCard {
                    SwimCalendarGrid(weeks: SwimGrid.weeks(monthSwims, keptRule: { week in
                        let counting = week.filter { SwimCount.counts(minutes: $0.minutes, yards: $0.yards, plannedYards: $0.plannedYards, profile: profile) }.count
                        return SwimCount.weekIsKept(countingSwims: counting, longMarks: week.map(\.isLongSwim), profile: profile)
                    }, tripDay: { profile.trip(on: $0)?.mode.interruptsTraining == true }), sessions: allSessions)
                }
            } more: {
                ChartCard { MonthlyBarsChart(months: months) }
                ChartCard {
                    SwimTimingCard(grid: SwimTiming.grid(allSessions.filter { $0.date >= (Calendar.current.date(byAdding: .month, value: -6, to: .now) ?? .now) }.map(\.date)),
                                   reliability: SwimTiming.reliability(allWorkouts.filter { $0.scheduledDate >= (Calendar.current.date(byAdding: .month, value: -6, to: .now) ?? .now) }
                                       .map { (date: $0.scheduledDate, done: $0.isCompleted) }))
                }
                ChartCard { ConsistencyCalendar(weeks: weeksInRange, swims: swims, profile: profile) }
                ChartCard { WeeklyYardsChart(weeks: weeksInRange) }
                ChartCard { SwimStrengthChart(weeks: weeksInRange, strength: StrengthStore.shared.sessions) }
            }

            // 4. Efficient
            StatQuestion(id: "efficient", title: "Am I getting more efficient?", takeaway: StatsInsights.efficiencyTakeaway(strokes: strokes)) {
                TakeawayCard(title: "Strokes per length (freestyle, \(profile.poolLength) \(profile.poolUnit.shortLabel) pool laps only)",
                             series: strokes, lowerIsBetter: true, format: { String(format: "%.1f", $0) },
                             headline: { "\(String(format: "%.1f", $0)) strokes per length" },
                             action: "Fewer strokes at the same pace means a longer, easier stroke. Count one length per set.",
                             needed: 3, have: technique.filter { TechniqueAnalytics.strokesPerLength($0, poolYards: poolYards) != nil }.count)
            } more: {
                TakeawayCard(title: "Freestyle share",
                             series: weekly(technique.compactMap { s in TechniqueAnalytics.freestyleShare(s).map { (s.date, $0) } }),
                             lowerIsBetter: false, format: { "\(Int($0.rounded()))%" },
                             headline: { "\(Int($0.rounded()))% of yards freestyle" },
                             action: "The crossing is freestyle. Raise this a little each week; breaststroke breaks are fine.",
                             needed: 3, have: technique.filter { TechniqueAnalytics.freestyleShare($0) != nil }.count)
                TakeawayCard(title: "Swimming vs resting",
                             series: weekly(technique.compactMap { s in TechniqueAnalytics.swimShare(s).map { (s.date, $0) } }),
                             lowerIsBetter: false, format: { "\(Int($0.rounded()))%" },
                             headline: { "Swimming \(Int($0.rounded()))% of the session" },
                             action: "Shorter rests build endurance. Trim 5 s off rests before adding distance.",
                             needed: 3, have: technique.filter { TechniqueAnalytics.swimShare($0) != nil }.count)
            }

            // 5. Holding back
            StatQuestion(id: "holding", title: "What's holding me back?", takeaway: StatsInsights.holdingBackTakeaway(swims: swims)) {
                ChartCard { StopReasonsChart(swims: swims) }
            } more: {
                ZoneCard(swims: technique.filter { $0.date >= (Calendar.current.date(byAdding: .day, value: -28, to: now) ?? now) })
            }

            // 6. Open water (only once there is one)
            if allSwims.contains(where: \.isOpenWater) {
                StatQuestion(id: "openwater", title: "Open water", takeaway: StatsInsights.openWaterTakeaway(swims: swims.isEmpty ? allSwims : swims)) {
                    ChartCard { OpenWaterChart(swims: swims) }
                } more: { EmptyView() }
            }

            // 7. Records and totals (compares its own three windows; not affected by the range control)
            StatQuestion(id: "records", title: "Records and totals",
                         takeaway: "Last 4 weeks, this season and all time side by side. The range control above doesn't change this section.") {
                RecordsComparisonCard(comparison: RecordsComparison.compute(swims: comparisonSwims, profile: profile, excluded: excluded),
                                      sessions: allSessions, suspects: PaceFilter.suspects(allSessions))
            } more: {
                let analysed = allSessions.filter { $0.analysis != nil }.count
                if analysed > 0 {
                    NavigationLink {
                        AnalysesHistoryView()
                    } label: {
                        Label("Coach analyses (\(analysed))", systemImage: "chart.bar.doc.horizontal")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .cardStyle()
                    }
                    .buttonStyle(.plain)
                }
                NavigationLink {
                    SessionHistoryView()
                } label: {
                    Label("All \(allSessions.count) swims", systemImage: "list.bullet")
                        .cardStyle()
                }
                .buttonStyle(.plain)
            }

            Text("Range applies to every section except the plan and endurance charts, which always cover the season.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
        }
    }
}

// MARK: - Building blocks

/// A section: the question, a takeaway sentence, the primary chart, and "More".
struct StatQuestion<Primary: View, More: View>: View {
    let id: String
    let title: String
    let takeaway: String
    @ViewBuilder var primary: Primary
    @ViewBuilder var more: More
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            if !takeaway.isEmpty {
                Text(takeaway)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            primary
            if !(More.self == EmptyView.self) {
                if expanded {
                    VStack(spacing: 12) { more }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(expanded ? "Fewer charts" : "More charts")
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .imageScale(.small)
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityHint(expanded ? "Hides the extra charts" : "Shows the extra charts for this question")
            }
        }
        .padding(.horizontal)
        .id(id)
    }
}

/// Standard card container for charts that don't draw their own background.
struct ChartCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .cardStyle()
    }
}

/// The three biggest changes over the last 4 weeks against the 4 before.
struct WhatChangedStrip: View {
    let movers: [Mover]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What changed (last 4 weeks vs the 4 before)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if movers.isEmpty {
                Text("Needs swims in both the last 4 weeks and the 4 before.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: Design.innerRadius, style: .continuous))
            } else {
                HStack(spacing: 8) {
                    ForEach(movers) { m in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(m.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2, reservesSpace: true)
                                .minimumScaleFactor(0.8)
                            Text(m.text(m.current))
                                .font(.headline)
                                .fontDesign(.rounded)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            Label(m.deltaText, systemImage: m.delta > 0 ? "arrow.up.right" : "arrow.down.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(m.isImprovement ? Color.good : Color.behind)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(12)
                        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: Design.innerRadius, style: .continuous))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(m.title): \(m.text(m.current)), \(m.isImprovement ? "better" : "worse") by \(m.deltaText)")
                    }
                }
            }
        }
    }
}

// MARK: - Section Card (used by the endurance progression section)

struct SectionCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
            }
            .accessibilityAddTraits(.isHeader)

            content
        }
        .cardStyle()
    }
}

#Preview {
    StatisticsView()
        .modelContainer(for: [SwimSession.self, EnduranceTarget.self, Workout.self, SeasonPhase.self], inMemory: true)
}
