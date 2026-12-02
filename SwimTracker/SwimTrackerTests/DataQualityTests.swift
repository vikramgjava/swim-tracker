import XCTest
@testable import SwimTracker

final class DataQualityTests: XCTestCase {
    private let cal = Calendar.current
    private func d(_ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: day, hour: 7))! }

    /// January 2026 in a 25 m pool at about 2:20/100 yd; Jan 24 recorded with the Watch set to 50 m, so every length
    /// reads 54.7 yd in the time of a 27.3 yd length (≈ 1:14/100) and nothing is an outlier inside that swim.
    private func januaryShapes() -> [DataQuality.SwimShape] {
        var shapes = [3, 7, 10, 14, 17, 21, 28, 31].map { day in
            DataQuality.SwimShape(key: "jan\(day)", date: d(1, day), medianLapYards: 27.34, typicalPace: 140)
        }
        shapes.append(DataQuality.SwimShape(key: "jan24", date: d(1, 24), medianLapYards: 54.68, typicalPace: 74))
        return shapes
    }

    func testWrongPoolLengthIsDetected() {
        let suspects = DataQuality.poolLengthSuspects(januaryShapes())
        XCTAssertEqual(suspects.map(\.key), ["jan24"])
        XCTAssertEqual(suspects.first?.factor, 0.5)
        XCTAssertEqual(suspects.first?.lengthText, "recorded as 50 m lengths, probably 25 m")
        XCTAssertTrue(DataQuality.poolLengthSuspects(januaryShapes(), verified: ["jan24"]).isEmpty, "the athlete said it's right")
    }

    func testRecordsIgnoreTheWrongSwimAndUnbelievablePaces() {
        func lapsSwim(_ key: String, _ date: Date, lap: Double, secs: Double, count: Int, test: Bool = false) -> RecordsComparison.Swim {
            let laps = Array(repeating: BestEfforts.Lap(distance: lap, seconds: secs), count: count)
            let yards = lap * Double(count)
            let shape = DataQuality.SwimShape(key: key, date: date, medianLapYards: lap, typicalPace: secs / lap * 100, isTimeTrial: test)
            return RecordsComparison.Swim(date: date, distance: yards, minutes: secs * Double(count) / 60 * 1.2, longest: yards,
                                          sets: [laps], key: key, isTimeTrial: test, shape: shape)
        }
        var swims = [3, 7, 10, 14, 17, 21, 28].map { lapsSwim("jan\($0)", d(1, $0), lap: 27.34, secs: 38, count: 20) }  // ≈ 2:19/100
        let wrong = lapsSwim("jan24", d(1, 24), lap: 54.68, secs: 40.5, count: 20)                                  // ≈ 1:14/100
        swims.append(wrong)
        var p = AthleteProfile.default
        p.trainingStartDate = d(1, 1)
        let now = d(2, 1)
        let excluded = Set(DataQuality.poolLengthSuspects(swims.compactMap(\.shape)).map(\.key))
        let c = RecordsComparison.compute(swims: swims, profile: p, excluded: excluded, now: now)
        let fastest100 = c.records.first { $0.title == "Fastest 100" }!.cells[2]
        XCTAssertEqual(fastest100.value!, 139, accuracy: 1, "about 2:19, not 1:14")
        XCTAssertNotEqual(fastest100.swimKey, "jan24")
        XCTAssertNotEqual(c.records.first { $0.title == "Biggest swim" }!.cells[2].swimKey, "jan24")

        // Even without the pool check, the cross-swim rule rejects a pace far faster than the surrounding 8 weeks.
        let noExclusion = RecordsComparison.compute(swims: swims, profile: p, now: now)
        XCTAssertEqual(noExclusion.records.first { $0.title == "Fastest 100" }!.cells[2].value!, 139, accuracy: 1)

        // A marked timed test is believed.
        swims.append(lapsSwim("test", d(1, 30), lap: 27.34, secs: 30, count: 20, test: true))  // ≈ 1:50
        let withTest = RecordsComparison.compute(swims: swims, profile: p, excluded: excluded, now: now)
        XCTAssertEqual(withTest.records.first { $0.title == "Fastest 100" }!.cells[2].swimKey, "test")
    }

    func testUnmeasuredWallRestSlowsTheWindow() {
        let laps = Array(repeating: BestEfforts.Lap(distance: 25, seconds: 30), count: 8)
        XCTAssertEqual(BestEfforts.bestPace(sets: [laps], over: 100)!, 120, accuracy: 0.01)
        XCTAssertEqual(BestEfforts.bestPace(sets: [laps], over: 100, restScale: 1.25)!, 150, accuracy: 0.01)
        var withGaps = laps
        for i in 1..<withGaps.count { withGaps[i].gapBefore = 10 }   // 10 s at each wall
        XCTAssertEqual(BestEfforts.bestPace(sets: [withGaps], over: 100)!, 150, accuracy: 0.01, "(4×30 + 3×10) / 100 yd")
    }

    func testPoolFixRescalesAndUndoes() {
        let lap = LapData(distance: 54.68, duration: 40, pace: 40.0 / 60 / 0.5468)
        let set = SwimSet(laps: Array(repeating: lap, count: 10), restAfter: 0, totalDistance: 546.8, totalDuration: 400,
                          averagePace: 1.22, strokeType: "Freestyle")
        let data = WorkoutDetailedData(sets: [set], totalDistance: 546.8, totalDuration: 400, longestContinuousDistance: 546.8, averagePace: 1.22)
        let s = SwimSession(date: d(1, 24), distance: 546.8, duration: 8, detailedData: data)
        s.applyPoolFix(factor: 0.5)
        XCTAssertEqual(s.distance, 273)
        XCTAssertEqual(s.detailedData!.sets[0].laps[0].distance, 27.34, accuracy: 0.01)
        XCTAssertEqual(s.detailedData!.averagePace!, 2.44, accuracy: 0.01)
        XCTAssertEqual(s.longestContinuousDistance, 273.4, accuracy: 0.1)
        s.applyPoolFix(factor: 0.5)
        XCTAssertEqual(s.distance, 273, "applying twice does nothing")
        s.undoPoolFix()
        XCTAssertEqual(s.distance, 546.8)
        XCTAssertEqual(s.detailedData!.sets[0].laps[0].distance, 54.68, accuracy: 0.01)
        XCTAssertNil(s.poolFixFactor)
    }

    func testExclusionsAreReversible() {
        let ud = UserDefaults(suiteName: "excl-\(UUID())")!
        RecordExclusions.exclude("k", label: "Fastest 100", ud)
        XCTAssertEqual(RecordExclusions.excluded(ud)["k"], "Fastest 100")
        RecordExclusions.restore("k", ud)
        XCTAssertTrue(RecordExclusions.excluded(ud).isEmpty)
    }
}
