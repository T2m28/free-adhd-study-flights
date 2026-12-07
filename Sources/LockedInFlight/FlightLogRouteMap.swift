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

    var body: some View {
        if overview.airports.isEmpty {
            Text("Your route will appear here after your first landing.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            AppleMapPanel { availability in NativeLogMap(overview: overview, availability: availability) }
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel("Apple Maps route map of completed flights")
        }
    }
}

private final class LogMapView: MKMapView {
    // SwiftUI can supply the route before the native map has its final size.
    var pendingBounds: MKMapRect?
    func fitOverviewIfPossible() {
        guard let rect = pendingBounds, bounds.width > 20, bounds.height > 20 else { return }
        pendingBounds = nil
        setVisibleMapRect(rect, animated: false)
    }
    override func layout() {
        super.layout()
        fitOverviewIfPossible()
    }
}

private struct NativeLogMap: NSViewRepresentable {
    let overview: FlightLogRouteMap.Overview
    let availability: AppleMapAvailability

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        weak var availability: AppleMapAvailability?
        var routeIDs: [String]?
        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = .labelColor
            renderer.lineWidth = 2
            return renderer
        }
        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let airport = annotation as? MKPointAnnotation else { return nil }
            let marker = (map.dequeueReusableAnnotationView(withIdentifier: "logAirport") as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: airport, reuseIdentifier: "logAirport")
            marker.annotation = airport
            marker.glyphImage = NSImage(systemSymbolName: "airplane", accessibilityDescription: nil)
            marker.markerTintColor = .darkGray
            marker.titleVisibility = .visible
            marker.canShowCallout = true
            return marker
        }
        func mapViewDidFailLoadingMap(_ map: MKMapView, withError error: Error) { availability?.didFail(error) }
        func mapViewDidFinishRenderingMap(_ map: MKMapView, fullyRendered: Bool) { if fullyRendered { availability?.didRender() } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> LogMapView {
        let map = LogMapView(frame: .zero)
        context.coordinator.availability = availability
        map.delegate = context.coordinator
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = config
        map.showsCompass = false
        map.showsZoomControls = false
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        return map
    }
    func updateNSView(_ map: LogMapView, context: Context) {
        let ids = overview.tracks.map(\.id)
        guard context.coordinator.routeIDs != ids else { return }
        context.coordinator.routeIDs = ids
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations)
        for track in overview.tracks {
            for segment in track.segments { map.addOverlay(MKPolyline(coordinates: segment, count: segment.count)) }
        }
        for airport in overview.airports {
            let pin = MKPointAnnotation()
            pin.coordinate = airport.coordinate
            pin.title = airport.code
            pin.subtitle = airport.displayCity
            map.addAnnotation(pin)
        }
        map.pendingBounds = overview.bounds
        map.fitOverviewIfPossible()
    }
    static func dismantleNSView(_ map: LogMapView, coordinator: Coordinator) { map.delegate = nil }
}
