import Foundation
import CoreLocation

/// Geographic ground track for the simulation. Published airports and runway endpoints
/// anchor an otherwise synthetic flight path. Distances and headings use a sphere.
struct AirRouteGeometry {
    typealias Point = CLLocationCoordinate2D
    let overview: [Point]
    let distanceKm: Double
    private let distances: [Double]
    private let courses: [Double]
    private static let radius = 6371.0088
    private static let radians = Double.pi / 180

    private static let runways: [String: [Double]] = {
        var url = Bundle.main.url(forResource: "runways", withExtension: "json")
        #if SWIFT_PACKAGE
        if url == nil { url = Bundle.module.url(forResource: "runways", withExtension: "json") }
        #endif
        guard let url, let bytes = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [Double]].self, from: bytes) else { return [:] }
        return decoded
    }()

    init(from origin: Airport, to destination: Airport) {
        let a = origin.coordinate, b = destination.coordinate
        let direct = Self.length(a, b)
        var path: [Point] = [a]
        var approach: [Point] = [b]
        if direct > 25 {
            path = Self.departure(code: origin.code, airport: a, toward: b, distance: direct)
            approach = Self.departure(code: destination.code, airport: b, toward: a, distance: direct).reversed()
        }
        let joinA = path.last!, joinB = approach.first!
        let span = Self.length(joinA, joinB)
        let pieces = max(1, Int(ceil(span / 70)))
        if pieces > 1 {
            for i in 1..<pieces {
                path.append(Self.between(joinA, joinB, Double(i) / Double(pieces)))
            }
        }
        path.append(contentsOf: approach)
        var points = [path[0]]
        var cumulative = [0.0]
        var headings = [Double]()
        for p in path.dropFirst() {
            let previous = points.last!
            let km = Self.length(previous, p)
            guard km > 0.00001 else { continue }
            headings.append(Self.course(previous, p))
            points.append(p)
            cumulative.append(cumulative.last! + km)
        }
        overview = points
        distances = cumulative
        courses = headings
        distanceKm = cumulative.last!
    }

    private static func departure(code: String, airport: Point, toward other: Point, distance: Double) -> [Point] {
        guard let r = runways[code], r.count == 4 else { return [airport] }
        var start = Point(latitude: r[0], longitude: r[1])
        var end = Point(latitude: r[2], longitude: r[3])
        // Prefer the runway direction aligned with this route. This simulation doesn't request weather or ATC.
        if length(start, other) < length(end, other) { swap(&start, &end) }
        let runwayCourse = course(start, end)
        let runwayExit = move(end, bearing: runwayCourse, km: min(1.6, distance * 0.02))
        let join = move(airport, bearing: course(airport, other), km: min(14, distance * 0.21))
        let tangent1 = move(runwayExit, bearing: runwayCourse, km: min(3.6, distance * 0.04))
        let tangent2 = move(join, bearing: course(join, other) + 180, km: min(3.6, distance * 0.04))
        var result = [start, end, runwayExit]
        // A small spherical Bézier turn joins the runway axis to the great circle.
        for i in 1...18 {
            let f = Double(i) / 18
            let p = between(runwayExit, tangent1, f)
            let q = between(tangent1, tangent2, f)
            let s = between(tangent2, join, f)
            result.append(between(between(p, q, f), between(q, s, f), f))
        }
        return result
    }

    func point(at fraction: Double) -> Point {
        guard overview.count > 1, fraction > 0 else { return overview[0] }
        guard fraction < 1 else { return overview.last! }
        let km = fraction * distanceKm
        let index = segment(at: km)
        return Self.move(overview[index], bearing: courses[index], km: km - distances[index])
    }

    func fraction(atVertex index: Int) -> Double {
        distanceKm > 0 ? distances[index] / distanceKm : 0
    }

    /// The existing ground-track vertices between two exact points on the route.
    func points(from start: Double, through end: Double) -> [Point] {
        let first = min(1, max(0, start))
        let last = min(1, max(first, end))
        var result = [point(at: first)]
        guard first < last, distanceKm > 0 else { return result }
        var index = segment(at: first * distanceKm) + 1
        let endKm = last * distanceKm
        while index < overview.count, distances[index] < endKm {
            result.append(overview[index])
            index += 1
        }
        result.append(point(at: last))
        return result
    }

    func heading(at fraction: Double) -> Double {
        guard overview.count > 1 else { return 0 }
        let f = min(1, max(0, fraction))
        // Take a centered ground-track tangent through sampled runway turns.
        // At either end the same window lies along the rollout direction.
        let radius = min(0.01, 0.35 / distanceKm)
        let before = point(at: max(0, f - radius))
        let after = point(at: min(1, f + radius))
        return Self.course(before, after)
    }

    private func segment(at km: Double) -> Int {
        var low = 0, high = distances.count - 1
        while low + 1 < high {
            let mid = (low + high) / 2
            if distances[mid] <= km { low = mid } else { high = mid }
        }
        return low
    }

    private static func length(_ a: Point, _ b: Point) -> Double {
        let dLat = (b.latitude - a.latitude) * radians
        let dLon = (b.longitude - a.longitude) * radians
        let h = pow(sin(dLat / 2), 2) + cos(a.latitude * radians) * cos(b.latitude * radians) * pow(sin(dLon / 2), 2)
        return 2 * radius * asin(sqrt(min(1, max(0, h))))
    }

    private static func course(_ a: Point, _ b: Point) -> Double {
        let lat1 = a.latitude * radians, lat2 = b.latitude * radians
        let dLon = (b.longitude - a.longitude) * radians
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (atan2(y, x) / radians + 360).truncatingRemainder(dividingBy: 360)
    }

    static func move(_ start: Point, bearing: Double, km: Double) -> Point {
        let theta = bearing * radians, arc = km / radius
        let lat = start.latitude * radians, lon = start.longitude * radians
        let sinLat = sin(lat) * cos(arc) + cos(lat) * sin(arc) * cos(theta)
        let newLat = asin(min(1, max(-1, sinLat)))
        let newLon = lon + atan2(sin(theta) * sin(arc) * cos(lat), cos(arc) - sin(lat) * sin(newLat))
        return Point(latitude: newLat / radians,
                     longitude: (newLon / radians + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    static func between(_ a: Point, _ b: Point, _ fraction: Double) -> Point {
        if fraction <= 0 { return a }
        if fraction >= 1 { return b }
        return move(a, bearing: course(a, b), km: length(a, b) * fraction)
    }
}
