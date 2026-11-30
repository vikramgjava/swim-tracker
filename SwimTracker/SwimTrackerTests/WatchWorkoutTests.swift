import XCTest
import WorkoutKit
@testable import SwimTracker

final class WatchWorkoutTests: XCTestCase {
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
        XCTAssertNil(spec.blocks[2].rest, "a single continuous swim has no rest step")
        XCTAssertEqual(spec.totalYards, 200 + 300 + 400 + 600 + 100)
    }

    func testNoWarmupOrCooldownAndEmptySetsIgnored() {
        let spec = WatchWorkoutSpec.from(title: "Long", sets: [WorkoutSet(type: "Main", reps: 1, distance: 800, rest: 0, instructions: ""),
                                                               WorkoutSet(type: "Main", reps: 0, distance: 100, rest: 0, instructions: "")])
        XCTAssertNil(spec.warmup)
        XCTAssertNil(spec.cooldown)
        XCTAssertEqual(spec.blocks.count, 1)
    }

    func testBuildsAValidPoolSwimCustomWorkout() {
        let spec = WatchWorkoutSpec.from(title: "Technique", sets: sets())
        let w = spec.customWorkout
        XCTAssertEqual(w.activity, .swimming)
        XCTAssertEqual(w.location, .indoor)
        XCTAssertEqual(w.blocks.count, 3)
        XCTAssertEqual(w.blocks[0].iterations, 6)
        XCTAssertEqual(w.blocks[0].steps.map(\.purpose), [.work, .recovery])
        XCTAssertEqual(w.warmup?.goal, .distance(200, .yards))
        XCTAssertTrue(CustomWorkout.supportsGoal(.distance(50, .yards), activity: .swimming, location: .indoor))
        _ = spec.plan
    }
}
