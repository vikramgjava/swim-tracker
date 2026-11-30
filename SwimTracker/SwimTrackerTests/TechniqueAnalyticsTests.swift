import XCTest
@testable import SwimTracker

final class TechniqueAnalyticsTests: XCTestCase {
    typealias T = TechniqueAnalytics
    private let cal = SeasonCalendar.calendar
    private func date(_ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: 8))! }

    private func lap(_ dist: Double, _ sec: Double, strokes: Int? = 18, stroke: String = "Freestyle", hr: Int? = 130) -> T.Lap {
        T.Lap(date: .now, distance: dist, seconds: sec, strokes: strokes, stroke: stroke, heartRate: hr)
    }

    func testOnlyPoolLengthLapsCountForStrokes() {
        let yardLaps = Array(repeating: lap(25, 30, strokes: 20), count: 6)
        let meterLaps = Array(repeating: lap(27.34, 30, strokes: 14), count: 6) // 25 m pool in yards
        let s = T.SwimData(date: .now, laps: yardLaps + meterLaps, longestSetLaps: [], swimSeconds: 360, restSeconds: 60)
        XCTAssertEqual(T.strokesPerLength(s, poolYards: 25), 20)
        let onlyMeters = T.SwimData(date: .now, laps: meterLaps, longestSetLaps: [], swimSeconds: 180, restSeconds: 0)
        XCTAssertNil(T.strokesPerLength(onlyMeters, poolYards: 25))
    }

    func testPaceFade() {
        let laps = [30, 30, 31, 32, 33, 36].map { lap(25, Double($0)) }
        let s = T.SwimData(date: .now, laps: laps, longestSetLaps: laps, swimSeconds: 192, restSeconds: 0)
        XCTAssertEqual(T.paceFade(s)!, (34.5 - 30) / 30 * 100, accuracy: 0.01)
        let short = T.SwimData(date: .now, laps: Array(laps.prefix(4)), longestSetLaps: Array(laps.prefix(4)), swimSeconds: 0, restSeconds: 0)
        XCTAssertNil(T.paceFade(short))
    }

    func testGapsBreakTheLine() {
        let values = [(date(1, 5), 20.0), (date(1, 12), 19.0), (date(2, 9), 18.0)]
        let weekly = T.weekly(values, from: date(1, 4), to: date(2, 15))
        let runs = T.runs(weekly)
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs[0].count, 2)
        XCTAssertEqual(runs[1].count, 1)
        XCTAssertEqual(T.change(weekly)!.current, 18)
        XCTAssertEqual(T.change(weekly)!.delta!, -1.5, accuracy: 0.001)
    }

    func testFreestyleShareSwimShareAndZones() {
        let laps = [lap(25, 30, hr: 110), lap(25, 30, hr: 135), lap(25, 30, stroke: "Breaststroke", hr: 160), lap(25, 30, hr: 140)]
        let s = T.SwimData(date: .now, laps: laps, longestSetLaps: [], swimSeconds: 120, restSeconds: 40)
        XCTAssertEqual(T.freestyleShare(s)!, 75, accuracy: 0.01)
        XCTAssertEqual(T.swimShare(s)!, 75, accuracy: 0.01)
        let zones = T.zoneMinutes([s])
        XCTAssertEqual(zones["Aerobic"]!, 1.0, accuracy: 0.001)
        XCTAssertEqual(zones["Recovery"]!, 0.5, accuracy: 0.001)
        XCTAssertEqual(zones["Threshold"]!, 0.5, accuracy: 0.001)
    }
}
