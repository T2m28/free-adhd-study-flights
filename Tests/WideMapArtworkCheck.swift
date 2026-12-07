import AppKit
import MapKit
import ScreenCaptureKit
import QuartzCore

private func require(_ condition: Bool, _ message: String) {
    guard condition else {
        FileHandle.standardError.write(Data(("Failed: " + message + "\n").utf8))
        exit(1)
    }
}

/// Transparent native annotations are independent positions on the rendered globe.
/// MKMapView.convert can still return a flat-world projection when Apple displays a globe.
private final class Anchor: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    init(_ coordinate: CLLocationCoordinate2D) { self.coordinate = coordinate }
}

private final class ChartDelegate: NSObject, MKMapViewDelegate {
    let chart: FlightChart
    let dot = NSImage(size: NSSize(width: 2, height: 2))
    init(_ chart: FlightChart) { self.chart = chart }
    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation is Anchor else { return chart.mapView(mapView, viewFor: annotation) }
        let v = MKAnnotationView(annotation: annotation, reuseIdentifier: nil)
        v.image = dot
        v.displayPriority = .required
        v.collisionMode = .none
        return v
    }
    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || chart.responds(to: selector)
    }
    override func forwardingTarget(for selector: Selector!) -> Any? { chart }
}

private struct WindowImage {
    let bytes: [UInt8]
    let width: Int, height: Int
    let scale: CGFloat

    @MainActor init(window: NSWindow, name: String) async throws {
        guard #available(macOS 14.4, *) else { fatalError("This window capture test requires macOS 14.4 or newer.") }
        let content = try await SCShareableContent.currentProcess
        let source = content.windows.first { $0.windowID == CGWindowID(window.windowNumber) }!
        let config = SCStreamConfiguration()
        let size = window.contentView!.bounds.size
        scale = 2
        width = Int(size.width * scale); height = Int(size.height * scale)
        config.width = width; config.height = height
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        if let directory = ProcessInfo.processInfo.environment["FLIGHT_TEST_SCREENSHOTS"] {
            let file = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
        }
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }
    private func rgb(_ point: CGPoint) -> (Int, Int, Int) {
        guard point.x >= 0, point.y >= 0, point.x < CGFloat(width) / scale, point.y < CGFloat(height) / scale else { return (0, 0, 0) }
        let i = (Int(point.y * scale) * width + Int(point.x * scale)) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }
    func white(_ point: CGPoint) -> Bool {
        let (r, g, b) = rgb(point)
        return min(r, g, b) > 231 && max(r, g, b) - min(r, g, b) < 15
    }
    func line(at point: CGPoint, flown: Bool) -> Bool {
        for ix in -5...5 {
            for iy in -5...5 {
                let p = CGPoint(x: point.x + CGFloat(ix) / 2, y: point.y + CGFloat(iy) / 2)
                let (r, g, b) = rgb(p)
                let brightness = (r + g + b) / 3
                let neutral = max(r, g, b) - min(r, g, b) < 35
                if neutral && (flown ? (128...198).contains(brightness) : brightness >= 169) { return true }
            }
        }
        return false
    }
}

/// Isolate the contiguous white aircraft silhouette so surrounding map labels do not leak into the measurement.
private struct Jet {
    private let side = 91
    private var mask = Set<Int>()
    let course: CGFloat
    var area: CGFloat { CGFloat(mask.count) / 4 }
    init(_ image: WindowImage, position: CGPoint, course: CGFloat) {
        self.course = course
        let middle = side / 2
        func white(_ i: Int) -> Bool {
            let x = CGFloat(i % side - middle) / 2, y = CGFloat(i / side - middle) / 2
            return image.white(CGPoint(x: position.x + x, y: position.y + y))
        }
        var seed: Int?, nearest = Int.max
        for x in -5...5 {
            for y in -5...5 {
                let i = (middle + y) * side + middle + x
                let distance = x * x + y * y
                if distance < nearest, white(i) { seed = i; nearest = distance }
            }
        }
        guard let seed else { return }
        var pending = [seed]
        mask.insert(seed)
        while let current = pending.popLast() {
            let x = current % side, y = current / side
            for neighbor in [current - 1, current + 1, current - side, current + side] where
                neighbor >= 0 && neighbor < side * side && abs(neighbor % side - x) <= 1 && abs(neighbor / side - y) <= 1 {
                if !mask.contains(neighbor), white(neighbor) { mask.insert(neighbor); pending.append(neighbor) }
            }
        }
    }
    func overlap(with reference: Jet) -> CGFloat {
        guard area > 0, reference.area > 0 else { return 0 }
        let ratio = sqrt(reference.area / area)
        let c = cos(reference.course - course), s = sin(reference.course - course)
        let mid = side / 2
        var matches = 0, covered = 0
        for i in 0..<(side * side) {
            let x = CGFloat(i % side - mid), y = CGFloat(i / side - mid)
            let nx = mid + Int(((c * x - s * y) * ratio).rounded())
            let ny = mid + Int(((s * x + c * y) * ratio).rounded())
            let now = mask.contains(i)
            let near = nx >= 0 && nx < side && ny >= 0 && ny < side && reference.mask.contains(ny * side + nx)
            if now || near { covered += 1 }
            if now && near { matches += 1 }
        }
        return CGFloat(matches) / CGFloat(max(1, covered))
    }
}

@main struct WideMapArtworkCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await check(); exit(0) }
            catch { require(false, "Window capture: \(error)") }
        }
        app.run()
    }

    @MainActor static func check() async throws {
        let face = NSScreen.main!.visibleFrame
        let rect = CGRect(x: face.maxX - 584, y: face.minY + 5, width: 576, height: 390)
        let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.hidesOnDeactivate = false; window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false; window.level = .floating
        let chart = FlightChart(frame: CGRect(origin: .zero, size: rect.size))
        window.contentView = chart; window.orderFrontRegardless()
        let map = chart.subviews.compactMap { $0 as? MKMapView }.first!
        let observer = ChartDelegate(chart)
        map.delegate = observer
        defer { withExtendedLifetime(observer) {}; chart.stop(); window.orderOut(nil) }
        func airport(_ code: String) -> Airport { AirportCatalog.airports.first { $0.code == code }! }
        var origin = airport("MUC"), destination = airport("AMS")
        var route = AirRouteGeometry(from: origin, to: destination)
        var fraction = 0.40, mode = MapDisplayMode.standard, follow = true, paused = true
        let zoomControl = MapZoomControl()
        var anchors = [Double: Anchor]()
        let offsets = [0.0001, 0.001, 0.01, 0.04, 0.12]
        let localOffsets = (-8...8).map { Double($0) * 0.0007 }
        func update() {
            chart.configure(FlightMap(origin: origin, destination: destination, airports: [origin, destination],
                                      progress: fraction, mode: mode, followPlane: follow, paused: paused,
                                      hudInset: 62, resetID: 0, zoomControl: zoomControl, onAirport: { _ in }))
            chart.layoutSubtreeIfNeeded()
        }
        func resetAnchors() {
            map.removeAnnotations(Array(anchors.values))
            anchors.removeAll()
            let track = (0...30).map { Double($0) / 30 }
            let local = localOffsets.map { fraction + $0 }
            for f in Set(track + offsets.map { fraction + $0 } + offsets.map { fraction - $0 } + local + [fraction]) {
                anchors[f] = Anchor(route.point(at: f))
            }
            map.addAnnotations(Array(anchors.values))
        }
        func point(_ f: Double) -> CGPoint? {
            guard let anchor = anchors[f], let v = map.view(for: anchor), v.superview != nil else { return nil }
            let b = v.bounds
            let p = v.convert(CGPoint(x: b.midX, y: b.midY), to: chart)
            return CGPoint(x: p.x, y: chart.bounds.height - p.y)
        }
        func sample(_ image: WindowImage) -> Jet {
            guard let p = point(fraction) else { fatalError("Native jet control point must be visible.") }
            for delta in offsets {
                if let a = point(fraction - delta), let b = point(fraction + delta),
                   hypot(a.x - b.x, a.y - b.y) > 7 {
                    return Jet(image, position: p, course: atan2(b.x - a.x, a.y - b.y))
                }
            }
            fatalError("Native anchors ahead and behind the jet must be visible.")
        }
        func checkTrack(_ image: WindowImage, minSamples: Int) {
            let center = point(fraction)!
            var count = 0, hits = 0, hitsBefore = 0, hitsAfter = 0
            for i in 1..<30 {
                let f = Double(i) / 30
                if let p = point(f), chart.bounds.insetBy(dx: 5, dy: 5).contains(p), hypot(p.x - center.x, p.y - center.y) > 20 {
                    count += 1
                    if image.line(at: p, flown: f < fraction) {
                        hits += 1
                        if f < fraction { hitsBefore += 1 } else { hitsAfter += 1 }
                    }
                }
            }
            print("Visible route samples \(hits)/\(count), flown \(hitsBefore), ahead \(hitsAfter)")
            require(count >= minSamples && hits >= count - 2 && hitsBefore > 0 && hitsAfter > 0,
                    "Geographic anchors must lie on both rendered halves of the track.")
        }
        update(); resetAnchors()
        try? await Task.sleep(for: .seconds(2))
        let near = sample(try await WindowImage(window: window, name: "close"))
        require(near.area > 80, "Missing close-up jet (area \(near.area)).")
        var largestStep: CGFloat = 0
        var previousCourse = map.camera.heading
        zoomControl.begin(-1)
        let zoomDeadline = CACurrentMediaTime() + 8
        while map.camera.centerCoordinateDistance < 2_150_000 && CACurrentMediaTime() < zoomDeadline {
            try? await Task.sleep(for: .milliseconds(32))
            let current = map.camera.heading
            let delta = (current - previousCourse) * .pi / 180
            largestStep = max(largestStep, abs(atan2(sin(delta), cos(delta))))
            previousCourse = current
        }
        zoomControl.end()
        require(map.camera.centerCoordinateDistance >= 2_150_000, "The held zoom must reach the regional view.")
        try? await Task.sleep(for: .milliseconds(550))
        require(largestStep < .pi / 7, "Camera snapped \(largestStep * 180 / .pi) degrees during gradual zoom-out.")
        let regionalImage = try await WindowImage(window: window, name: "country")
        let country = sample(regionalImage)
        checkTrack(regionalImage, minSamples: 15)
        print(String(format: "Regional jet area %.1f, close area %.1f, orientation overlap %.2f", country.area, near.area, country.overlap(with: near)))
        require(country.area < near.area * 0.8 && country.area > 20 && country.overlap(with: near) > 0.55,
                "Regional jet must stay centered, readable, and point along the route.")

        for (code, f) in [(origin.code, 0.0), (destination.code, 1.0)] {
            let label = map.annotations.first { ($0.title ?? nil) == code }!
            let pin = map.view(for: label)!
            let dot = CGPoint(x: pin.bounds.midX - pin.centerOffset.x, y: pin.bounds.midY)
            let p = pin.convert(dot, to: chart), expected = point(f)!
            require(hypot(p.x - expected.x, chart.bounds.height - p.y - expected.y) < 2,
                    "The airport dot for \(code) is displaced from the end of the actual track.")
        }
        follow = false; update()
        try? await Task.sleep(for: .milliseconds(600))
        let free = try await WindowImage(window: window, name: "overview")
        checkTrack(free, minSamples: 15)
        require(sample(free).overlap(with: near) > 0.55, "Free camera jet must point along the rendered route.")

        // Both vertices of a long east–west leg can lie outside the window.
        map.setCamera(MKMapCamera(lookingAtCenter: route.point(at: fraction), fromDistance: 24_000,
                                  pitch: 0, heading: route.heading(at: fraction) + 90), animated: false)
        try? await Task.sleep(for: .milliseconds(600))
        let horizontal = try await WindowImage(window: window, name: "horizontal")
        let center = point(fraction)!
        var horizontalSamples = 0
        for offset in localOffsets {
            let f = fraction + offset
            if let p = point(f), chart.bounds.insetBy(dx: 3, dy: 3).contains(p), abs(p.x - center.x) > 24 {
                require(horizontal.line(at: p, flown: offset < 0), "A horizontal part of the route disappeared.")
                horizontalSamples += 1
            }
        }
        require(horizontalSamples >= 6, "The zoomed, horizontal leg needs visible samples on both sides.")
        origin = airport("HND"); destination = airport("SFO")
        route = AirRouteGeometry(from: origin, to: destination)
        fraction = (0...1000).map { Double($0) / 1000 }.min {
            abs(180 - abs(route.point(at: $0).longitude)) < abs(180 - abs(route.point(at: $1).longitude))
        }!
        mode = .globe; paused = false
        update(); resetAnchors()
        // MapKit's animated transition from a local street to an orbital camera can take
        // several seconds. Wait for both the native marker and the route tiles to settle.
        let deadline = CACurrentMediaTime() + 7
        var steadySince = CACurrentMediaTime(), previous: CGPoint?
        while CACurrentMediaTime() < deadline {
            try? await Task.sleep(for: .milliseconds(90))
            let p = point(fraction + 0.12)
            let routesReady = !map.overlays.isEmpty && map.overlays.allSatisfy { map.renderer(for: $0) != nil }
            if !routesReady || previous == nil || p == nil || hypot(p!.x - previous!.x, p!.y - previous!.y) > 0.3 {
                steadySince = CACurrentMediaTime()
            } else if CACurrentMediaTime() - steadySince > 0.4 { break }
            previous = p
        }
        let globeImage = try await WindowImage(window: window, name: "pacific")
        checkTrack(globeImage, minSamples: 12)
        let globe = sample(globeImage)
        print(String(format: "Pacific jet area %.1f, orientation overlap %.2f, maximum camera step %.1f°", globe.area, globe.overlap(with: near), largestStep * 180 / .pi))
        require(globe.overlap(with: near) > 0.55, "Globe jet must coincide with the plane's actual position and direction.")
    }
}
