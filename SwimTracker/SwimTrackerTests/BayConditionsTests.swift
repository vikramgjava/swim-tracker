import XCTest
@testable import SwimTracker

/// Parsing tests use responses captured from the live NOAA CO-OPS API on Nov 30, 2026.
final class BayConditionsTests: XCTestCase {
    func testParseRealResponses() throws {
        let temp = #"{"metadata":{"id":"9414750","name":"Alameda","lat":"37.772","lon":"-122.3003"},"data":[{"t":"2026-11-30 02:30", "v":"59.0", "f":"0,0,0"}]}"#
        let (f, t) = try XCTUnwrap(NOAA.parseTemperature(Data(temp.utf8)))
        XCTAssertEqual(f, 59.0)
        XCTAssertEqual(NOAA.timeFormatter.string(from: t), "2026-11-30 02:30")

        let tides = #"{ "predictions" : [{"t":"2026-11-30 04:56", "v":"5.174", "type":"H"},{"t":"2026-11-30 10:15", "v":"2.708", "type":"L"}]}"#
        let parsedTides = NOAA.parseTides(Data(tides.utf8))
        XCTAssertEqual(parsedTides.count, 2)
        XCTAssertTrue(parsedTides[0].isHigh)
        XCTAssertEqual(parsedTides[1].feet, 2.708, accuracy: 0.001)

        let currents = #"{"current_predictions":{"units":"feet, knots","cp":[{"Type":"flood","meanFloodDir":61,"Bin":"26","meanEbbDir":239,"Time":"2026-11-30 02:31","Depth":"19","Velocity_Major":2.53},{"Type":"slack","Time":"2026-11-30 05:42","Velocity_Major":-0.01}]}}"#
        let parsedCurrents = NOAA.parseCurrents(Data(currents.utf8))
        XCTAssertEqual(parsedCurrents.map(\.kind), ["flood", "slack"])
        XCTAssertEqual(parsedCurrents[0].knots, 2.53, accuracy: 0.001)
    }

    func testErrorsAndJunkGiveNothing() {
        let err = #"{"error": {"message":"No data was found. This product may not be offered at this station at the requested time."}}"#
        XCTAssertNil(NOAA.parseTemperature(Data(err.utf8)))
        XCTAssertTrue(NOAA.parseTides(Data("not json".utf8)).isEmpty)
        XCTAssertTrue(NOAA.parseCurrents(Data(#"{"current_predictions":{}}"#.utf8)).isEmpty)
    }

    func testRequestCarriesOnlyStationAndProduct() throws {
        let url = try XCTUnwrap(NOAA.url(station: "9414750", product: "water_temperature", extra: ["date": "latest"]))
        let names = Set(URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map(\.name))
        XCTAssertEqual(names, ["station", "product", "units", "time_zone", "format", "application", "date"])
    }

    func testProfileDefaultsForStations() throws {
        let p = try JSONDecoder().decode(AthleteProfile.self, from: Data("{}".utf8))
        XCTAssertEqual(p.waterTempStation, "9414750")
        XCTAssertEqual(p.tideStation, "9414290")
        XCTAssertEqual(p.currentStation, "SFB1201")
    }
}
