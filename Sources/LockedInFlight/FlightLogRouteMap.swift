import MapKit
import SwiftUI

struct FlightLogRouteMap: View {
    struct Overview {
        struct Track: Identifiable {
            let id: String
            let segments: [[CLLocationCoordinate2D]]
        }

        let airports: [Airport]
        let tracks: [Track]
        let bounds: MKMapRect
        private let distances: [String: Double]

        func routeDistance(from origin: Airport, to destination: Airport) -> Double {
            distances[origin.code + "/" + destination.code] ?? 0
        }

        init(records: [FlightRecord]) {
            var places: [String: Airport] = [:]
            var lines: [Track] = []
            var length: [String: Double] = [:]
            var points: [MKMapPoint] = []
            for entry in records where !entry.endedEarly {
                let key = entry.origin.code + "/" + entry.destination.code
                guard length[key] == nil else { continue }
                let route = AirRouteGeometry(from: entry.origin, to: entry.destination)
                length[key] = route.distanceKm
                places[entry.origin.code] = entry.origin
                places[entry.destination.code] = entry.destination
                lines.append(Track(id: key, segments: Self.segments(route.overview)))
                points.append(contentsOf: route.overview.map(MKMapPoint.init))
            }
            airports = places.values.sorted { $0.code < $1.code }
            tracks = lines
            distances = length
            bounds = Self.enclosingRect(points)
        }

        // A native line never jumps across the map when its route crosses the date line.
        private static func segments(_ coordinates: [CLLocationCoordinate2D]) -> [[CLLocationCoordinate2D]] {
            guard let first = coordinates.first else { return [] }
            var result: [[CLLocationCoordinate2D]] = []
            var part = [first]
            for next in coordinates.dropFirst() {
                let previous = part[part.count - 1]
                if abs(previous.longitude - next.longitude) > 180 {
                    let eastbound = previous.longitude >= 0
                    let boundary = eastbound ? 180.0 : -180
                    let unwrapped = next.longitude + (eastbound ? 360 : -360)
                    let delta = unwrapped - previous.longitude
                    let fraction = delta == 0 ? 0 : (boundary - previous.longitude) / delta
                    let latitude = AirRouteGeometry.between(previous, next, fraction).latitude
                    let edge = boundary.sign == .plus ? 179.99999999 : -179.99999999
                    part.append(.init(latitude: latitude, longitude: edge))
                    result.append(part)
                    part = [.init(latitude: latitude, longitude: -edge)]
                }
                part.append(next)
            }
            if part.count > 1 { result.append(part) }
            return result
        }

        private static func enclosingRect(_ points: [MKMapPoint]) -> MKMapRect {
            guard let first = points.first else { return .world }
            let world = MKMapRect.world.width
            let xs = points.map(\.x).sorted()
            var start = xs[0]
            // Remove the longest empty longitude interval. A route between Fiji and
            // Samoa then frames the Pacific even though its endpoints straddle ±180°.
            var gap = start + world - xs[xs.count - 1]
            for (a, b) in zip(xs, xs.dropFirst()) where b - a > gap {
                gap = b - a
                start = b
            }
            let ys = points.map(\.y)
            let top = ys.min() ?? first.y
            let height = (ys.max() ?? first.y) - top
            let width = world - gap
            let minMargin = MKMapPointsPerMeterAtLatitude(first.coordinate.latitude) * 1_500
            let rect = MKMapRect(x: start, y: top, width: width, height: height)
            return rect.insetBy(dx: -max(minMargin, width * 0.16), dy: -max(minMargin, height * 0.24))
        }
    }

    let overview: Overview
    @AppStorage(FlightMapPreference.key) private var useAppleMaps = FlightMapPreference.defaultValue

    var body: some View {
        if overview.airports.isEmpty {
            Text("Nach der ersten Landung erscheint hier deine geflogene Route.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !useAppleMaps {
            LocalLogGlobe(overview: overview)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel("Lokale Routenkarte der gelandeten Flüge")
        } else {
            Map(initialPosition: .rect(overview.bounds), interactionModes: [.pan, .zoom]) {
                ForEach(overview.tracks) { track in
                    ForEach(track.segments.indices, id: \.self) { index in
                        MapPolyline(coordinates: track.segments[index]).stroke(.black.opacity(0.7), lineWidth: 2)
                    }
                }
                ForEach(overview.airports) { airport in
                    Annotation(airport.code, coordinate: airport.coordinate) {
                        Circle().fill(.white)
                            .overlay(Circle().stroke(.black, lineWidth: 2)).frame(width: 8, height: 8)
                            .accessibilityLabel(airport.city + " · " + airport.code)
                    }
                }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .accessibilityLabel("Routenkarte der gelandeten Flüge")
        }
    }
}

private struct LocalLogGlobe: NSViewRepresentable {
    let overview: FlightLogRouteMap.Overview

    final class Coordinator { var routeIDs: [String]? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> OfflineGlobe { OfflineGlobe(frame: .zero) }

    func updateNSView(_ view: OfflineGlobe, context: Context) {
        let ids = overview.tracks.map(\.id)
        guard context.coordinator.routeIDs != ids else { return }
        context.coordinator.routeIDs = ids
        let box = overview.bounds
        let center = MKMapPoint(x: box.midX, y: box.midY).coordinate
        let span = MKCoordinateRegion(box).span
        view.configureHistory(tracks: overview.tracks.flatMap(\.segments), airports: overview.airports,
                              center: center, widthInDegrees: max(span.latitudeDelta, span.longitudeDelta))
    }
}
