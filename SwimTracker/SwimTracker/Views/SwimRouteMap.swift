import SwiftUI
import MapKit
import CoreLocation

/// Loads and shows the GPS route of an open water swim from Apple Health.
struct SwimRouteMap: View {
    let healthKitId: String

    @State private var coordinates: [CLLocationCoordinate2D] = []
    @State private var isLoading = true
    @State private var manager = HealthKitManager()

    var body: some View {
        Group {
            if isLoading {
                HStack {
                    ProgressView()
                    Text("Loading route…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            } else if coordinates.count < 2 {
                Label("No route recorded for this swim.", systemImage: "map")
                    .foregroundStyle(.secondary)
            } else {
                Map(initialPosition: .rect(boundingRect)) {
                    MapPolyline(coordinates: coordinates)
                        .stroke(.blue, lineWidth: 4)
                    if let start = coordinates.first {
                        Marker("Start", systemImage: "flag", coordinate: start)
                            .tint(.green)
                    }
                    if let end = coordinates.last {
                        Marker("Finish", systemImage: "flag.checkered", coordinate: end)
                            .tint(.red)
                    }
                }
                .mapStyle(.standard(elevation: .flat))
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel("Map of the swim route")
                LabeledContent("Route distance", value: "\(Int(routeDistanceYards).formatted()) yd")
            }
        }
        .task {
            if let workout = await manager.workout(withId: healthKitId) {
                coordinates = await manager.fetchRoute(for: workout)
            }
            isLoading = false
        }
    }

    private var boundingRect: MKMapRect {
        let points = coordinates.map(MKMapPoint.init)
        var rect = MKMapRect.null
        for p in points {
            rect = rect.union(MKMapRect(origin: p, size: MKMapSize(width: 1, height: 1)))
        }
        let padX = max(rect.size.width * 0.25, 200)
        let padY = max(rect.size.height * 0.25, 200)
        return rect.insetBy(dx: -padX, dy: -padY)
    }

    private var routeDistanceYards: Double {
        guard coordinates.count > 1 else { return 0 }
        var meters = 0.0
        for (a, b) in zip(coordinates, coordinates.dropFirst()) {
            meters += CLLocation(latitude: a.latitude, longitude: a.longitude)
                .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
        }
        return meters * 1.09361
    }
}
