import Foundation
import SwiftUI

/// Water temperature, tides and currents from NOAA CO-OPS (public, no account, no personal data sent).
/// Information only: never a safety clearance.
struct BayConditions: Codable, Equatable {
    struct Tide: Codable, Equatable { var time: Date; var feet: Double; var isHigh: Bool }
    struct Current: Codable, Equatable { var time: Date; var kind: String; var knots: Double }

    var fetchedAt: Date
    var waterTempF: Double?
    var waterTempTime: Date?
    var tides: [Tide]
    var currents: [Current]
}

struct NOAAStation: Identifiable, Equatable {
    var id: String
    var name: String
}

enum NOAA {
    static let temperatureStations = [NOAAStation(id: "9414750", name: "Alameda"),
                                      NOAAStation(id: "9414863", name: "Richmond"),
                                      NOAAStation(id: "9414290", name: "San Francisco (Golden Gate)")]
    static let tideStations = [NOAAStation(id: "9414290", name: "San Francisco (Golden Gate)"),
                               NOAAStation(id: "9414750", name: "Alameda"),
                               NOAAStation(id: "9414863", name: "Richmond")]
    static let currentStations = [NOAAStation(id: "SFB1201", name: "Golden Gate Bridge")]

    static let base = "https://api.tidesandcurrents.noaa.gov/api/prod/datagetter"

    /// Station times come back as "yyyy-MM-dd HH:mm" in Pacific local time (lst_ldt).
    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "America/Los_Angeles")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func url(station: String, product: String, extra: [String: String]) -> URL? {
        var c = URLComponents(string: base)
        var items = [URLQueryItem(name: "station", value: station), URLQueryItem(name: "product", value: product),
                     URLQueryItem(name: "units", value: "english"), URLQueryItem(name: "time_zone", value: "lst_ldt"),
                     URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "application", value: "swimtracker_app")]
        items += extra.map { URLQueryItem(name: $0.key, value: $0.value) }
        c?.queryItems = items
        return c?.url
    }

    // MARK: Parsing (pure, tested)

    static func parseTemperature(_ data: Data) -> (Double, Date)? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let first = (root["data"] as? [[String: Any]])?.first,
              let v = (first["v"] as? String).flatMap(Double.init), let t = (first["t"] as? String).flatMap(timeFormatter.date) else { return nil }
        return (v, t)
    }

    static func parseTides(_ data: Data) -> [BayConditions.Tide] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = root["predictions"] as? [[String: Any]] else { return [] }
        return rows.compactMap { r in
            guard let t = (r["t"] as? String).flatMap(timeFormatter.date), let v = (r["v"] as? String).flatMap(Double.init) else { return nil }
            return BayConditions.Tide(time: t, feet: v, isHigh: (r["type"] as? String) == "H")
        }
    }

    static func parseCurrents(_ data: Data) -> [BayConditions.Current] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = (root["current_predictions"] as? [String: Any])?["cp"] as? [[String: Any]] else { return [] }
        return rows.compactMap { r in
            guard let t = (r["Time"] as? String).flatMap(timeFormatter.date), let kind = r["Type"] as? String else { return nil }
            let knots = (r["Velocity_Major"] as? Double) ?? (r["Velocity_Major"] as? String).flatMap(Double.init) ?? 0
            return BayConditions.Current(time: t, kind: kind, knots: knots)
        }
    }
}

/// Fetches and caches bay conditions (refreshed at most every 3 hours; cached copy shown when offline).
@MainActor
@Observable
final class BayConditionsStore {
    static let shared = BayConditionsStore()
    private static let cacheKey = "bayConditions.v1"

    var conditions: BayConditions?
    var isLoading = false
    var lastError: String?
    var session: URLSession = .shared

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey) {
            conditions = try? JSONDecoder().decode(BayConditions.self, from: data)
        }
    }

    func refresh(profile: AthleteProfile, force: Bool = false) async {
        if !force, let c = conditions, Date.now.timeIntervalSince(c.fetchedAt) < 3 * 3600 { return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let range = ["date": "today", "range": "48"]
        async let temp = fetch(NOAA.url(station: profile.waterTempStation, product: "water_temperature", extra: ["date": "latest"]))
        async let tides = fetch(NOAA.url(station: profile.tideStation, product: "predictions", extra: range.merging(["datum": "MLLW", "interval": "hilo"]) { $1 }))
        async let currents = fetch(NOAA.url(station: profile.currentStation, product: "currents_predictions", extra: range.merging(["interval": "MAX_SLACK"]) { $1 }))
        let (t, td, cu) = await (temp, tides, currents)
        guard t != nil || td != nil || cu != nil else {
            lastError = "Couldn't reach NOAA. Showing the last saved conditions."
            return
        }
        let parsedTemp = t.flatMap(NOAA.parseTemperature)
        let new = BayConditions(fetchedAt: .now, waterTempF: parsedTemp?.0, waterTempTime: parsedTemp?.1,
                                tides: td.map(NOAA.parseTides) ?? [], currents: cu.map(NOAA.parseCurrents) ?? [])
        conditions = new
        lastError = nil
        if let data = try? JSONEncoder().encode(new) { UserDefaults.standard.set(data, forKey: Self.cacheKey) }
    }

    private func fetch(_ url: URL?) async -> Data? {
        guard let url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        guard let (data, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

/// Card for open water days and the open water phase.
struct BayConditionsCard: View {
    @State private var store = BayConditionsStore.shared
    var day: Date = .now

    var body: some View {
        let profile = ProfileStore.shared.profile
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: "Bay Conditions", systemImage: "water.waves") {
                if store.isLoading { ProgressView().controlSize(.small) }
            }
            if let c = store.conditions {
                if let temp = c.waterTempF {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Water, \(stationName(profile.waterTempStation, NOAA.temperatureStations))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(temp.rounded()))°F")
                            .font(.title2.weight(.semibold))
                            .fontDesign(.rounded)
                            .monospacedDigit()
                    }
                }
                let cal = Calendar.current
                let tides = c.tides.filter { cal.isDate($0.time, inSameDayAs: day) }
                if !tides.isEmpty {
                    eventGrid(title: "Tides, San Francisco", rows: tides.map { t in
                        (t.time, t.isHigh ? "High" : "Low", String(format: "%.1f ft", t.feet), t.isHigh ? "arrow.up" : "arrow.down")
                    })
                }
                let currents = c.currents.filter { cal.isDate($0.time, inSameDayAs: day) }
                if !currents.isEmpty {
                    eventGrid(title: "Golden Gate current", rows: currents.map { cur in
                        (cur.time, cur.kind.capitalized, cur.kind == "slack" ? "" : String(format: "%.1f kt", abs(cur.knots)),
                         cur.kind == "slack" ? "pause" : (cur.kind == "flood" ? "arrow.right" : "arrow.left"))
                    })
                }
                Text("NOAA predictions, updated \(c.fetchedAt.formatted(.relative(presentation: .named))). Information only, not a safety clearance. Never swim open water alone; follow your group's or the event's guidance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(store.lastError ?? "Loading NOAA conditions…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .cardStyle()
        .task { await store.refresh(profile: profile) }
    }

    private func eventGrid(title: String, rows: [(Date, String, String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    GridRow {
                        Text(r.0.formatted(date: .omitted, time: .shortened))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                        Label(r.1, systemImage: r.3)
                        Text(r.2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func stationName(_ id: String, _ list: [NOAAStation]) -> String {
        list.first { $0.id == id }?.name ?? id
    }
}
