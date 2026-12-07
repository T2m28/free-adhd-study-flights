import AppKit
import CoreLocation
import simd

/// Orthographic map built from the bundled NASA image and local route coordinates.
class OfflineGlobe: NSView {
    override var isFlipped: Bool { true }
    private var plan: FlightMap?
    private var route: AirRouteGeometry?
    private var loggedTracks: [[CLLocationCoordinate2D]] = []
    private var loggedAirports: [Airport] = []
    private var tracking = false
    private var latitude = 48.0
    private var longitude = 9.0
    private(set) var zoom = 1.0
    var onZoom: ((CGFloat, Bool) -> Void)?
    var onZoomEnd: (() -> Void)?
    private var globe: NSImage?
    private var dragStart = NSPoint.zero
    private var dragLast = NSPoint.zero
    private var pins: [(CGPoint, Airport)] = []
    var fraction = 0.0 {
        didSet {
            guard oldValue != fraction else { return }
            if tracking, let point = route?.point(at: fraction), simd_dot(globeVector(point), basis.front) < 0.985 {
                aim(at: point)
            }
            needsDisplay = true
        }
    }
    private var radius: CGFloat { min(bounds.width, bounds.height) * 0.41 * zoom }
    private var center: CGPoint {
        guard tracking, let point = route?.point(at: fraction) else { return CGPoint(x: bounds.midX, y: bounds.midY) }
        let jet = globeVector(point), axes = basis
        return CGPoint(x: bounds.midX - radius * simd_dot(jet, axes.east),
                       y: bounds.midY + radius * simd_dot(jet, axes.north))
    }

    private func aim(at point: CLLocationCoordinate2D) {
        latitude = point.latitude
        longitude = point.longitude
        globe = nil
        needsDisplay = true
    }

    func follow(_ point: CLLocationCoordinate2D) {
        tracking = true
        aim(at: point)
        zoom = max(zoom, 5)
    }

    func configureHistory(tracks: [[CLLocationCoordinate2D]], airports: [Airport],
                          center: CLLocationCoordinate2D, widthInDegrees: Double) {
        loggedTracks = tracks
        loggedAirports = airports
        zoom = min(16, max(1, 110 / max(1, widthInDegrees)))
        aim(at: center)
    }

    func configure(_ plan: FlightMap, route: AirRouteGeometry?, recenter: Bool) {
        self.plan = plan
        self.route = route
        if recenter, let mid = route?.point(at: plan.hideDestination ? (plan.progress ?? 0) : 0.5) {
            tracking = false
            aim(at: mid)
            zoom = plan.progress == nil && plan.airports.isEmpty ? min(16, max(1, 10_000 / max(1, route?.distanceKm ?? 1))) : 1
        }
        fraction = plan.progress ?? 0
        if !isHidden { needsDisplay = true }
    }

    private var basis: (east: SIMD3<Double>, north: SIMD3<Double>, front: SIMD3<Double>) {
        let lat = latitude * .pi / 180, lon = longitude * .pi / 180
        return (SIMD3(-sin(lon), cos(lon), 0),
                SIMD3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat)),
                SIMD3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat)))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.025, alpha: 1).setFill()
        bounds.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let axes = basis
        let r = radius, ctr = center
        let disk = CGRect(x: ctr.x - r, y: ctr.y - r, width: r * 2, height: r * 2)
        if globe == nil {
            globe = GroundTexture.image(east: axes.east, north: axes.north, front: axes.front)
        }
        globe?.draw(in: disk, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.43).cgColor)
        ctx.setLineWidth(1.2); ctx.strokeEllipse(in: disk)
        let project: (CLLocationCoordinate2D) -> CGPoint? = { c in
            let p = globeVector(c)
            guard simd_dot(p, axes.front) > 0.004 else { return nil }
            return CGPoint(x: ctr.x + r * simd_dot(p, axes.east), y: ctr.y - r * simd_dot(p, axes.north))
        }
        func stroke(_ track: [CLLocationCoordinate2D], color: NSColor, dash: [CGFloat] = []) {
            let path = CGMutablePath()
            var lift = true
            for c in track {
                guard let p = project(c) else { lift = true; continue }
                if lift { path.move(to: p); lift = false } else { path.addLine(to: p) }
            }
            for (width, ink, pattern) in [(3.4, NSColor.black.withAlphaComponent(0.45), []), (1.7, color, dash)] {
                ctx.addPath(path)
                ctx.setLineJoin(.round)
                ctx.setLineDash(phase: 0, lengths: pattern)
                ctx.setStrokeColor(ink.cgColor)
                ctx.setLineWidth(width)
                ctx.strokePath()
            }
            ctx.setLineDash(phase: 0, lengths: [])
        }
        for track in loggedTracks { stroke(track, color: .white) }
        if let plan, let route, plan.progress != nil {
            stroke(route.points(from: 0, through: fraction), color: flownTrackColor, dash: flownTrackDash)
            if !plan.hideDestination {
                stroke(route.points(from: fraction, through: 1), color: .white.withAlphaComponent(0.85))
            }
        } else if let plan, let route, !plan.hideDestination {
            stroke(route.overview, color: .white)
        }
        pins = []
        var occupied = Set<Int>()
        let airports = plan.map { [$0.origin, $0.destination] + ($0.progress == nil ? $0.airports : []) } ?? loggedAirports
        var shownCodes = Set<String>()
        for airport in airports {
            if let plan, plan.hideDestination && airport.code == plan.destination.code { continue }
            var coordinate = airport.coordinate
            if let plan, let route, plan.progress != nil {
                coordinate = route.point(at: airport.code == plan.origin.code ? 0 : 1)
            }
            guard let p = project(coordinate), bounds.contains(p) else { continue }
            guard shownCodes.insert(airport.code).inserted else { continue }
            let departure = airport.code == plan?.origin.code
            let selected = plan == nil || departure || airport.code == plan?.destination.code
            let key = Int(p.x / 40) + 10000 * Int(p.y / 40)
            if !occupied.insert(key).inserted && !selected { continue }
            pins.append((p, airport))
            if selected {
                drawAirportEndpoint(in: ctx, at: p, diameter: 8, isDeparture: departure)
                let title = NSAttributedString(string: airport.code, attributes: [.foregroundColor: NSColor.white, .backgroundColor: NSColor.black.withAlphaComponent(0.7), .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)])
                title.draw(at: CGPoint(x: departure ? p.x - title.size().width - 7 : p.x + 7, y: p.y - 6))
            } else {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
                ctx.fillEllipse(in: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3))
            }
        }
        if let plan, let route, plan.progress != nil, let p = project(route.point(at: fraction)) {
            // Project the local route tangent even when one of its ends lies beyond the limb.
            let span = min(0.02, 0.35 / max(0.001, route.distanceKm))
            let before = globeVector(route.point(at: max(0, fraction - span)))
            let after = globeVector(route.point(at: min(1, fraction + span)))
            let direction = after - before
            let angle = atan2(simd_dot(direction, axes.east), simd_dot(direction, axes.north))
            drawJet(ctx, at: p, angle: angle, metersPerPoint: 6_371_008.8 / max(1, r), wakeMeters: 0)
        }
        let credit = NSAttributedString(string: "Offline-Globus · NASA Blue Marble", attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.82), .backgroundColor: NSColor.black.withAlphaComponent(0.60), .font: NSFont.systemFont(ofSize: 10)])
        credit.draw(at: CGPoint(x: 10, y: bounds.maxY - 18 - (plan?.hudInset ?? 0)))
    }

    override func mouseDown(with event: NSEvent) {
        let here = convert(event.locationInWindow, from: nil)
        dragStart = here; dragLast = here
    }

    override func mouseDragged(with event: NSEvent) {
        if tracking, let point = route?.point(at: fraction) {
            tracking = false
            aim(at: point)
        }
        let here = convert(event.locationInWindow, from: nil)
        longitude -= (here.x - dragLast.x) * 58 / max(50, radius)
        latitude = min(89, max(-89, latitude + (here.y - dragLast.y) * 58 / max(50, radius)))
        dragLast = here
        globe = nil; needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let end = convert(event.locationInWindow, from: nil)
        guard hypot(end.x - dragStart.x, end.y - dragStart.y) < 4 else { return }
        if let nearest = pins.min(by: { hypot($0.0.x - end.x, $0.0.y - end.y) < hypot($1.0.x - end.x, $1.0.y - end.y) }),
           hypot(nearest.0.x - end.x, nearest.0.y - end.y) <= 15 { plan?.onAirport(nearest.1) }
    }

    override func magnify(with event: NSEvent) {
        if !event.phase.contains(.cancelled) { gestureZoom(max(0.01, 1 + event.magnification), precise: true) }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { onZoomEnd?() }
    }
    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let sensitivity = event.hasPreciseScrollingDeltas ? 0.009 : 0.055
        if !event.phase.contains(.cancelled) {
            gestureZoom(exp(min(3, max(-3, event.scrollingDeltaY * sensitivity))), precise: event.hasPreciseScrollingDeltas)
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { onZoomEnd?() }
    }
    private func gestureZoom(_ factor: CGFloat, precise: Bool) {
        if let onZoom { onZoom(factor, precise) } else { applyZoom(factor) }
    }

    func applyZoom(_ factor: CGFloat) {
        guard factor.isFinite && factor > 0 else { return }
        zoom = max(0.55, min(16, zoom * factor))
        needsDisplay = true
    }
}

private enum GroundTexture {
    private static let width = 2304, height = 1152
    private static let pixels: [UInt8]? = {
        var url = Bundle.main.url(forResource: "Earth", withExtension: "jpg")
        #if SWIFT_PACKAGE
        if url == nil { url = Bundle.module.url(forResource: "Earth", withExtension: "jpg") }
        #endif
        guard let url, let bytes = try? Data(contentsOf: url), let bitmap = NSBitmapImageRep(data: bytes), let image = bitmap.cgImage else { return nil }
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        data.withUnsafeMutableBytes { bytes in
            guard let canvas = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            canvas.interpolationQuality = .high
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return data
    }()

    static func image(east: SIMD3<Double>, north: SIMD3<Double>, front: SIMD3<Double>) -> NSImage? {
        guard let pixels else { return nil }
        let size = 650
        var output = [UInt8](repeating: 0, count: size * size * 4)
        for j in 0..<size {
            let y = 1 - (Double(j) + 0.5) * 2 / Double(size)
            for i in 0..<size {
                let x = (Double(i) + 0.5) * 2 / Double(size) - 1
                let q = 1 - x*x - y*y
                guard q >= 0 else { continue }
                let z = sqrt(q)
                let v = x * east + y * north + z * front
                let u = min(width - 1, max(0, Int((atan2(v.y, v.x) / (2 * .pi) + 0.5) * Double(width))))
                let t = min(height - 1, max(0, Int((0.5 - asin(max(-1, min(1, v.z))) / .pi) * Double(height))))
                let k = 4 * (t * width + u), l = 4 * (j * size + i)
                let light = max(0.30, 0.62 + 0.43 * (0.7*z + 0.46*y - 0.50*x))
                let haze = pow(1 - z, 4)
                output[l] = UInt8(min(255, Double(pixels[k]) * light + 22*haze))
                output[l + 1] = UInt8(min(255, Double(pixels[k + 1]) * light + 62*haze))
                output[l + 2] = UInt8(min(255, Double(pixels[k + 2]) * light + 100*haze))
                output[l + 3] = 255
            }
        }
        let data = Data(output)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
    }
}
