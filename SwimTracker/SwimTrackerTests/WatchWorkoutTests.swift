import XCTest
import WorkoutKit
@testable import SwimTracker

final class WatchWorkoutTests: XCTestCase {
    private let gap = WatchWorkoutSpec.Step(goal: .seconds(30), name: "Rest")

    private func set(_ type: String, _ reps: Int, _ distance: Int, rest: Int) -> WorkoutSet {
        WorkoutSet(type: type, reps: reps, distance: distance, rest: rest, instructions: "")
    }

    /// Checks the Watch blocks in order: iterations, step purposes and step goals.
    private func assertBlocks(_ spec: WatchWorkoutSpec, _ expected: [(Int, [IntervalStep.Purpose], [WorkoutGoal])],
                              file: StaticString = #filePath, line: UInt = #line) {
        let blocks = spec.customWorkout.blocks
        XCTAssertEqual(blocks.map(\.iterations), expected.map { $0.0 }, file: file, line: line)
        XCTAssertEqual(blocks.map { $0.steps.map(\.purpose) }, expected.map { $0.1 }, file: file, line: line)
        XCTAssertEqual(blocks.map { $0.steps.map(\.step.goal) }, expected.map { $0.2 }, file: file, line: line)
    }

    private func sets() -> [WorkoutSet] {
        [WorkoutSet(type: "Warm-up", reps: 1, distance: 200, rest: 0, instructions: "Easy"),
         WorkoutSet(type: "Drill", reps: 6, distance: 50, rest: 20, instructions: "Catch-up"),
         WorkoutSet(type: "Main", reps: 4, distance: 100, rest: 30, instructions: ""),
         WorkoutSet(type: "Main", reps: 1, distance: 600, rest: 0, instructions: "Continuous"),
         WorkoutSet(type: "Cool Down", reps: 1, distance: 100, rest: 0, instructions: "Choice")]
    }

    func testMappingToSteps() {
        let spec = WatchWorkoutSpec.from(title: "Technique: long exhale", sets: sets())
        XCTAssertEqual(spec.warmup, .init(goal: .yards(200), name: "Warm-Up: Easy"))
        XCTAssertEqual(spec.cooldown?.goal, .yards(100))
        XCTAssertEqual(spec.blocks.count, 3)
        XCTAssertEqual(spec.blocks[0], .init(iterations: 6, work: .init(goal: .yards(50), name: "Drill: Catch-up"), rest: .init(goal: .seconds(20), name: "Rest")))
        XCTAssertEqual(spec.blocks[1].work.name, "Swim")
        XCTAssertNil(spec.blocks[2].rest, "a continuous swim has no rest of its own")
        XCTAssertEqual(spec.restAfterWarmup, gap)
        XCTAssertEqual(spec.blocks.map(\.restAfter), [nil, nil, gap], "only the set without rest gets one added")
        XCTAssertEqual(spec.totalYards, 200 + 300 + 400 + 600 + 100)
    }

    func testNoWarmupOrCooldownAndEmptySetsIgnored() {
        let spec = WatchWorkoutSpec.from(title: "Long", sets: [WorkoutSet(type: "Main", reps: 1, distance: 800, rest: 0, instructions: ""),
                                                               WorkoutSet(type: "Main", reps: 0, distance: 100, rest: 0, instructions: "")])
        XCTAssertNil(spec.warmup)
        XCTAssertNil(spec.cooldown)
        XCTAssertEqual(spec.blocks.count, 1)
    }

    func testSingleSwimsKeepTheirRest() {
        var pyramid = [WorkoutSet(type: "Warm-up", reps: 1, distance: 200, rest: 0, instructions: "Easy")]
        pyramid += [50, 100, 150, 100, 50].map { WorkoutSet(type: "Main", reps: 1, distance: $0, rest: 20, instructions: "") }
        let last = WatchWorkoutSpec.from(title: "Pyramid", sets: pyramid)
        XCTAssertEqual(last.blocks.map { $0.rest?.goal }, [.seconds(20), .seconds(20), .seconds(20), .seconds(20), nil],
                       "no rest after the very last swim")

        pyramid.append(WorkoutSet(type: "Cool Down", reps: 1, distance: 100, rest: 0, instructions: ""))
        let spec = WatchWorkoutSpec.from(title: "Pyramid", sets: pyramid)
        XCTAssertEqual(spec.blocks.count, 5)
        XCTAssertTrue(spec.blocks.allSatisfy { $0.rest?.goal == .seconds(20) })
        XCTAssertTrue(spec.blocks.allSatisfy { $0.restAfter == nil })
        let wk = spec.customWorkout.blocks
        XCTAssertEqual(wk.map { $0.steps.map(\.purpose) }, [[.recovery]] + Array(repeating: [.work, .recovery], count: 5))
        XCTAssertEqual(wk[1].steps[1].step.goal, .time(20, .seconds))
        XCTAssertTrue(CustomWorkout.supportsGoal(.time(20, .seconds), activity: .swimming, location: .indoor))
    }

    func testWarmupAndCooldownWithRestsBecomeBlocks() {
        let spec = WatchWorkoutSpec.from(title: "Reps", sets: [
            WorkoutSet(type: "Warm-up", reps: 4, distance: 50, rest: 15, instructions: ""),
            WorkoutSet(type: "Main", reps: 4, distance: 100, rest: 30, instructions: ""),
            WorkoutSet(type: "Cool Down", reps: 2, distance: 50, rest: 10, instructions: "")])
        XCTAssertNil(spec.warmup)
        XCTAssertNil(spec.cooldown)
        XCTAssertEqual(spec.blocks.map(\.iterations), [4, 4, 2])
        XCTAssertEqual(spec.blocks.map { $0.rest?.goal }, [.seconds(15), .seconds(30), .seconds(10)])
        XCTAssertEqual(spec.totalYards, 200 + 400 + 100)
    }

    func testBuildsAValidPoolSwimCustomWorkout() {
        let spec = WatchWorkoutSpec.from(title: "Technique", sets: sets())
        let w = spec.customWorkout
        XCTAssertEqual(w.activity, .swimming)
        XCTAssertEqual(w.location, .indoor)
        XCTAssertEqual(w.blocks.count, 5, "3 sets, plus rests after the warm-up and the continuous swim")
        XCTAssertEqual(w.blocks[1].iterations, 6)
        XCTAssertEqual(w.blocks[1].steps.map(\.purpose), [.work, .recovery])
        XCTAssertEqual(w.warmup?.goal, .distance(200, .yards))
        XCTAssertTrue(CustomWorkout.supportsGoal(.distance(50, .yards), activity: .swimming, location: .indoor))
        _ = spec.plan
    }

    // MARK: Rests between sets

    func testTechniqueSwimHasOneRestAtEveryTransition() {
        let spec = WatchWorkoutSpec.from(title: "Technique", sets: [
            set("Warm-up", 1, 200, rest: 0), set("Drill", 6, 50, rest: 20),
            set("Main", 6, 50, rest: 30), set("Cool Down", 1, 100, rest: 0)])
        XCTAssertEqual(spec.restAfterWarmup, gap)
        XCTAssertEqual(spec.blocks.map(\.restAfter), [nil, nil], "each set's last rest is already the gap")
        assertBlocks(spec, [(1, [.recovery], [.time(30, .seconds)]),
                            (6, [.work, .recovery], [.distance(50, .yards), .time(20, .seconds)]),
                            (6, [.work, .recovery], [.distance(50, .yards), .time(30, .seconds)])])
        XCTAssertEqual(spec.customWorkout.warmup?.goal, .distance(200, .yards))
        XCTAssertEqual(spec.customWorkout.cooldown?.goal, .distance(100, .yards))
    }

    func testContinuousSwimHasRestBeforeAndAfter() {
        let spec = WatchWorkoutSpec.from(title: "Endurance", sets: [
            set("Warm-up", 1, 200, rest: 0), set("Main", 1, 1000, rest: 0), set("Cool Down", 1, 100, rest: 0)])
        assertBlocks(spec, [(1, [.recovery], [.time(30, .seconds)]),
                            (1, [.work], [.distance(1000, .yards)]),
                            (1, [.recovery], [.time(30, .seconds)])])
        XCTAssertEqual(spec.totalYards, 1300, "rests add no distance")
    }

    func testRepsWithoutRestGetOneRestAfterTheWholeSet() {
        let spec = WatchWorkoutSpec.from(title: "Reps", sets: [set("Main", 4, 100, rest: 0), set("Main", 2, 200, rest: 15),
                                                               set("Cool Down", 1, 100, rest: 0)])
        XCTAssertNil(spec.restAfterWarmup, "no warm-up, so no rest at the start")
        assertBlocks(spec, [(4, [.work], [.distance(100, .yards)]),
                            (1, [.recovery], [.time(30, .seconds)]),
                            (2, [.work, .recovery], [.distance(200, .yards), .time(15, .seconds)])])
    }

    func testNoRestAddedAfterTheLastStep() {
        let noCooldown = WatchWorkoutSpec.from(title: "Reps", sets: [set("Warm-up", 1, 200, rest: 0), set("Main", 4, 100, rest: 0)])
        XCTAssertNil(noCooldown.blocks.last?.restAfter)
        assertBlocks(noCooldown, [(1, [.recovery], [.time(30, .seconds)]), (4, [.work], [.distance(100, .yards)])])

        let warmupOnly = WatchWorkoutSpec.from(title: "Easy", sets: [set("Warm-up", 1, 200, rest: 0)])
        XCTAssertNil(warmupOnly.restAfterWarmup)
        XCTAssertTrue(warmupOnly.customWorkout.blocks.isEmpty)
    }

    func testWarmupStraightToCooldownHasARest() {
        let spec = WatchWorkoutSpec.from(title: "Easy", sets: [set("Warm-up", 1, 200, rest: 0), set("Cool Down", 1, 100, rest: 0)])
        XCTAssertTrue(spec.blocks.isEmpty)
        assertBlocks(spec, [(1, [.recovery], [.time(30, .seconds)])])
    }

    // MARK: Names on the Watch

    func testLabelsKeepWholeClauses() {
        func label(_ base: String, _ cue: String) -> String { WatchWorkoutSpec.label(base: base, cue: cue) }
        XCTAssertEqual(label("Warm-Up", "Easy, any stroke, settle the breathing"), "Warm-Up: Easy, any stroke")
        XCTAssertEqual(label("Drill", "Focus: head still, eyes down, one goggle out to breathe"), "Drill: head still, eyes down")
        XCTAssertEqual(label("Drill", "FOCUS: Catch-up"), "Drill: Catch-up", "a short cue is kept whole")
        XCTAssertEqual(label("Drill", "Focus:"), "Drill")
        XCTAssertEqual(label("Swim", ""), "Swim")
        XCTAssertEqual(label("Drill", "bilateral breathing (every 3 strokes) where it feels easy"), "Drill: bilateral breathing")
        XCTAssertEqual(label("Swim", "Build (easy, then hard) - finish strong every time"), "Swim: Build (easy, then hard)")
    }

    func testLongFirstClauseLeavesJustTheSetName() {
        XCTAssertEqual(WatchWorkoutSpec.label(base: "Swim", cue: "Keep the very same effort on every one of these, all the way"), "Swim")
        XCTAssertEqual(WatchWorkoutSpec.label(base: "Drill", cue: "Focus: long, smooth strokes from the wall to the far flags"), "Drill",
                       "\"long\" alone says nothing")
    }

    func testBuiltInCuesUseTheirShortPhrase() {
        func label(_ base: String, _ cue: String) -> String { WatchWorkoutSpec.label(base: base, cue: cue) }
        let pace = " Aim for about 2:16/100 (from your last test)."
        XCTAssertEqual(label("Drill", "Focus: long, slow exhale through the nose and mouth underwater"), "Drill: long, slow exhale")
        XCTAssertEqual(label("Swim", "Even pace, breathe out fully every stroke" + pace), "Swim: Even pace, 2:16/100")
        XCTAssertEqual(label("Swim", "Same easy pace as the swims get longer" + pace), "Swim: Same easy pace, 2:16/100")
        XCTAssertEqual(label("Swim", "Up the pyramid steady, down it a touch quicker" + pace), "Swim: Steady up, quicker down, 2:16/100")
        XCTAssertEqual(label("Swim", "Think of it as one long swim with tiny breaks" + pace), "Swim: One long swim, tiny breaks",
                       "the pace is left out when it doesn't fit")
    }

    func testTimesAndDecimalsAreNotSplit() {
        XCTAssertEqual(WatchWorkoutSpec.label(base: "Swim", cue: "Aim for about 2:11/100. Keep it even from the first to the last"),
                       "Swim: Aim for about 2:11/100")
        XCTAssertEqual(WatchWorkoutSpec.label(base: "Swim", cue: "Hold the same steady effort with 2:11 pace"), "Swim", "not \"... with 2\"")
        XCTAssertEqual(WatchWorkoutSpec.label(base: "Swim", cue: "Hold an even effort all through 1.5 miles"), "Swim", "not \"... through 1\"")
    }

    func testWorkoutNameIsCutBetweenWords() {
        let title = "Technique and endurance: smooth breathing practice"
        let spec = WatchWorkoutSpec.from(title: title, sets: sets())
        XCTAssertEqual(spec.name, "Technique and endurance: smooth")
        XCTAssertEqual(WatchWorkoutSpec.shortName("Pyramid"), "Pyramid")
        XCTAssertEqual(WatchWorkoutSpec.sentNames(title), [spec.name, String(title.prefix(40))], "copies sent under the old cut are still replaced")
    }

    /// Runs every cue of a season of built-in plans through the label. Writes them to WATCH_LABELS_PATH when set.
    func testBuiltInCuesGiveCompleteLabels() throws {
        let cal = Calendar.current
        var profile = AthleteProfile.default
        profile.trainingStartDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 29))!
        var cues: [String: String] = [:] // full label -> Watch label
        func add(_ type: String, _ cue: String) {
            let base = type == "Main" ? "Swim" : type.capitalized
            cues["\(base): \(cue)"] = WatchWorkoutSpec.label(base: base, cue: cue)
        }
        for skill in WeekPlanner.skills { add("Drill", "Focus: \(skill.lowercased())") }
        var day = SeasonCalendar.weekStart(for: profile.trainingStartDate)
        while day < profile.eventDate {
            let recent = (1...4).map { SessionPoint(date: cal.date(byAdding: .day, value: -3 * $0, to: day)!, durationMinutes: 25, distance: 1000,
                                                    longestContinuous: 500, longestContinuousSeconds: 700) }
            for sessions in [[], recent] {
                let metrics = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: profile, today: day)
                for phase in [PhaseKind.rebuild, .base, .build, .openWater, .taper] {
                    for level in [350.0, 900, 2000] {
                        let plan = WeekPlanner.plan(profile: profile, phase: phase, metrics: metrics, currentLevel: level, today: day)
                        for swim in plan + WeekPlanner.withPaceTargets(plan, threshold: 131) {
                            for s in swim.sets { add(s.type, s.cue) }
                        }
                    }
                }
            }
            day = cal.date(byAdding: .day, value: 7, to: day)!
        }
        XCTAssertGreaterThan(cues.count, 20)
        for (match, _) in WatchWorkoutSpec.builtInPhrases {
            XCTAssertTrue(cues.keys.contains { $0.lowercased().contains(match) }, "no built-in cue matches \"\(match)\" any more")
        }
        XCTAssertTrue(cues.keys.contains { $0.contains("Aim for about") }, "pace targets are covered")
        for (full, shown) in cues {
            XCTAssertLessThanOrEqual(shown.count, 40, full)
            XCTAssertFalse(["Drill", "Swim"].contains(shown), "only the set name is left of: \(full)")
            XCTAssertNil(shown.firstMatch(of: /^(Drill|Swim): \d+:\d{2}\/100$/), "only the pace is left of: \(full)")
            let label = shown.replacing(/, \d+:\d{2}\/100$/, with: "")
            if WatchWorkoutSpec.builtInPhrases.contains(where: { label.hasSuffix(": \($0.phrase)") }) { continue }
            let plain = full.replacingOccurrences(of: ": Focus: ", with: ": ")
            XCTAssertTrue(plain.hasPrefix(label), "\(label) | \(full)")
            if let next = plain.dropFirst(label.count).first {
                XCTAssertTrue(".,;:…( ".contains(next), "cut inside a word: \(label) | \(full)")
            }
        }
        if let path = ProcessInfo.processInfo.environment["WATCH_LABELS_PATH"] {
            try cues.map { "\($0.value)  <=  \($0.key)" }.sorted().joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Descending rest

    private let descendingCue = "Rest 30 s, then 25, 20, 15… as the set goes on"

    private func descending(reps: Int, rest: Int = 30, cue: String? = nil, cooldown: Bool) -> WatchWorkoutSpec {
        var sets = [set("Warm-up", 1, 200, rest: 0),
                    WorkoutSet(type: "Main", reps: reps, distance: 200, rest: rest, instructions: cue ?? descendingCue)]
        if cooldown { sets.append(set("Cool Down", 1, 100, rest: 0)) }
        return WatchWorkoutSpec.from(title: "Descending rest", sets: sets)
    }

    func testDescendingRestGetsShorterEachRep() {
        let spec = descending(reps: 4, cooldown: true)
        let swim = WorkoutGoal.distance(200, .yards)
        assertBlocks(spec, [(1, [.recovery], [.time(30, .seconds)])] + [30.0, 25, 20, 15].map {
            (1, [.work, .recovery], [swim, .time($0, .seconds)])
        })
        XCTAssertTrue(spec.blocks.allSatisfy { $0.restAfter == nil }, "the last rep's own rest is the gap before the cool-down")
        XCTAssertEqual(Set(spec.blocks.map(\.work.name)), ["Swim: Same distance, shorter rests"])
        XCTAssertEqual(spec.totalYards, 200 + 800 + 100)
        XCTAssertEqual(spec.setCount, 3, "warm-up, one main set, cool-down")
    }

    func testDescendingRestStopsAtTenSeconds() {
        XCTAssertEqual(descending(reps: 7, cooldown: true).blocks.map { $0.rest?.goal },
                       [30, 25, 20, 15, 10, 10, 10].map { .seconds($0) })
        let last = descending(reps: 7, cooldown: false)
        XCTAssertEqual(last.blocks.map { $0.rest?.goal }, [30, 25, 20, 15, 10, 10].map { .seconds($0) } + [nil], "no rest after the last swim")
        XCTAssertNil(last.blocks.last?.restAfter)
        XCTAssertEqual(last.totalYards, 200 + 1400)
        XCTAssertEqual(last.setCount, 2)
        XCTAssertEqual(descending(reps: 4, cooldown: false).blocks.map { $0.rest?.goal }, [.seconds(30), .seconds(25), .seconds(20), nil])
    }

    func testDescendingRestWithAPaceTarget() {
        let spec = descending(reps: 4, cue: descendingCue + " Aim for about 2:16/100 (from your last test).", cooldown: true)
        XCTAssertEqual(spec.blocks.map { $0.rest?.goal }, [30, 25, 20, 15].map { .seconds($0) })
        XCTAssertEqual(spec.blocks[0].work.name, "Swim: Same distance, shorter rests", "the pace doesn't fit in 40 characters")
    }

    func testOtherRepeatedSetsStayOneBlock() {
        let short = descending(reps: 4, rest: 10, cooldown: true)
        XCTAssertEqual(short.blocks.map(\.iterations), [4], "already at the shortest rest, so it stays constant")
        XCTAssertEqual(short.blocks[0].rest?.goal, .seconds(10))
        let ordinary = descending(reps: 6, cue: "Even pace, breathe out fully every stroke", cooldown: true)
        XCTAssertEqual(ordinary.blocks, [.init(iterations: 6, work: .init(goal: .yards(200), name: "Swim: Even pace"), rest: .init(goal: .seconds(30), name: "Rest"))])
        XCTAssertEqual(ordinary.setCount, 3)
    }
}
