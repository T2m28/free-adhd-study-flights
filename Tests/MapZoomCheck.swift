import AppKit
import MapKit

/// AppKit provides no public magnification event constructor. These local inputs exercise
/// both the flight's event monitor and the free map's magnification responder.
private final class TrackpadInput: NSEvent {
    let target: NSWindow
    let kind: EventType
    let delta: CGFloat
    let horizontal: CGFloat
    let gesturePhase: Phase
    let inertiaPhase: Phase
    let precise: Bool
    private let eventTime = ProcessInfo.processInfo.systemUptime

    init(_ target: NSWindow, _ kind: EventType, _ delta: CGFloat, phase: Phase, inertia: Phase = [], precise: Bool = true, horizontal: CGFloat = 0) {
        self.target = target
        self.kind = kind
        self.delta = delta
        self.horizontal = horizontal
        gesturePhase = phase
        inertiaPhase = inertia
        self.precise = precise
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    override var type: EventType { kind }
    override var window: NSWindow? { target }
    override var locationInWindow: CGPoint { CGPoint(x: 220, y: 146) }
    override var windowNumber: Int { target.windowNumber }
    override var timestamp: TimeInterval { eventTime }
    override var modifierFlags: ModifierFlags { [] }
    override var magnification: CGFloat { delta }
    override var scrollingDeltaY: CGFloat { delta }
    override var scrollingDeltaX: CGFloat { horizontal }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var phase: Phase { gesturePhase }
    override var momentumPhase: Phase { inertiaPhase }
}

/// Exercise the actual MapKit camera in a separate nonactivating window on macOS.
@main
struct MapZoomCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let frame = NSRect(x: 0, y: 0, width: 640, height: 440)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let chart = FlightChart(frame: frame)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView = chart
        window.hidesOnDeactivate = false
        window.orderBack(nil)
        defer { chart.stop(); window.orderOut(nil) }
        guard let map = chart.subviews.compactMap({ $0 as? MKMapView }).first else {
            fatalError("The chart must host an MKMapView.")
        }

        let control = MapZoomControl()
        var progress: Double?
        var mode = MapDisplayMode.globe
        var following = false
        var paused = false
        var motion: FlightMotionClock?
        var windowBlend = 0.0
        var seatSide = WindowSeatSide.left
        var windowPan = 0.0
        func advance(_ seconds: Double) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        func update(wait: TimeInterval = 0.25) {
            chart.configure(FlightMap(origin: .stuttgart, destination: .innsbruck, airports: [.stuttgart, .innsbruck],
                                      progress: progress, mode: mode, followPlane: following, paused: paused,
                                      resetID: 0, zoomControl: control, motion: motion,
                                      windowSeatSide: seatSide, windowPan: windowPan,
                                      onWindowViewChange: { windowBlend = $0 },
                                      onWindowPan: { windowPan += $0 }, onAirport: { _ in }))
            chart.layoutSubtreeIfNeeded()
            advance(wait)
        }
        func distance() -> Double { map.camera.centerCoordinateDistance }
        func close(_ a: Double, _ b: Double, relative: Double = 0.002) -> Bool {
            abs(a - b) <= max(0.05, a * relative)
        }
        func checkNudge(_ direction: Int) -> Double {
            let before = distance()
            control.nudge(direction)
            advance(0.3)
            let factor = distance() / before
            precondition(direction > 0 ? (0.85..<0.997).contains(factor) : (1.003..<1.18).contains(factor),
                         "A single keyboard or accessibility action should zoom by a fine increment.")
            return distance()
        }

        // End the hold at an observed distance between the former 1.5× stops.
        func hold(to target: Double, observing: () -> Void = {}) {
            let before = distance()
            let direction = target < before ? 1 : -1
            control.begin(direction)
            var distinct = 0
            var last = before
            let deadline = Date().addingTimeInterval(15)
            while direction > 0 ? distance() > target : distance() < target {
                precondition(Date() < deadline, "Continuous zoom must reach the requested scale.")
                advance(0.009)
                if !close(last, distance(), relative: 0.0001) { last = distance(); distinct += 1 }
                observing()
            }
            control.end()
            let released = distance()
            advance(0.25)
            precondition(distinct >= 2 && close(released, target, relative: 0.12),
                         "A hold should pass through selectable intermediate scales.")
            precondition(close(released, distance(), relative: 0.0002),
                         "The camera must stay exactly at its released distance.")
        }

        func checkFreePinch() {
            // Feed the real event monitor an off-center gesture and measure the point under the fingers.
            let began = TrackpadInput(window, .magnify, 0, phase: .began)
            let cursor = map.convert(began.locationInWindow, from: nil)
            let anchor = map.convert(cursor, toCoordinateFrom: map)
            let freeStart = distance()
            app.sendEvent(began)
            let changes = [0.032, 0.019, 0.047, 0.024]
            for (index, delta) in changes.enumerated() {
                app.sendEvent(TrackpadInput(window, .magnify, delta, phase: .changed))
                advance(index == 0 ? 0.105 : 0.04)
            }
            let beforeRelease = distance()
            app.sendEvent(TrackpadInput(window, .magnify, 0, phase: .ended))
            advance(0.5)
            let screenAnchor = map.convert(anchor, toPointTo: map)
            print(String(format: "Free-map pinch %.1f → %.1f m, settled %.1f m, cursor error %.2f pt",
                         freeStart, beforeRelease, distance(), hypot(screenAnchor.x - cursor.x, screenAnchor.y - cursor.y)))
            let fingerDistance = changes.reduce(freeStart) { $0 / (1 + $1) }
            precondition(close(beforeRelease, fingerDistance, relative: 0.004) && close(beforeRelease, distance()),
                         "A free-map pinch should keep its last finger-selected scale.")
            precondition(hypot(screenAnchor.x - cursor.x, screenAnchor.y - cursor.y) < 3,
                         "The free map should maintain the native pinch anchor.")

            let shortStart = distance()
            map.magnify(with: TrackpadInput(window, .magnify, 0, phase: .began))
            map.magnify(with: TrackpadInput(window, .magnify, 0.0317, phase: .changed))
            map.magnify(with: TrackpadInput(window, .magnify, 0, phase: .ended))
            let shortEnd = distance()
            advance(0.35)
            precondition(close(shortEnd, shortStart / 1.0317, relative: 0.004) && close(distance(), shortEnd),
                         "A pinch released within one display frame must apply its last delta exactly once.")

            let wheelStart = distance()
            let wheel = TrackpadInput(window, .scrollWheel, -1, phase: [], precise: false)
            let wheelAnchor = map.convert(cursor, toCoordinateFrom: map)
            app.sendEvent(wheel)
            advance(0.45)
            let wheelPoint = map.convert(wheelAnchor, toPointTo: map)
            precondition((1.015..<1.10).contains(distance() / wheelStart) &&
                         hypot(wheelPoint.x - cursor.x, wheelPoint.y - cursor.y) < 3,
                         "A free-map wheel notch should finely change scale around the pointer.")
        }

        mode = .standard
        update(wait: 0.8)
        checkFreePinch()
        mode = .globe
        update(wait: 0.8)
        let globe = distance()
        _ = checkNudge(1)
        _ = checkNudge(-1)
        precondition(close(globe, distance()))
        hold(to: globe * 0.74)

        progress = 0.10
        mode = .standard
        following = true
        update()
        let start = map.camera.centerCoordinate
        let initial = distance()
        let selected = checkNudge(1)
        for fraction in [0.101, 0.105, 0.110] {
            progress = fraction
            update()
            precondition(close(distance(), selected), "Position updates must preserve the chosen zoom.")
        }
        precondition(MKMapPoint(start).distance(to: MKMapPoint(map.camera.centerCoordinate)) > 500,
                     "The zoomed camera must keep following the plane.")
        paused = true
        update()
        precondition(close(distance(), selected), "Pause must keep the current zoom.")
        _ = checkNudge(-1)
        precondition(close(distance(), initial), "Opposite small nudges should restore the original distance.")
        hold(to: initial * 1.23)
        let arbitrary = distance()
        update()
        precondition(close(distance(), arbitrary), "SwiftUI updates must keep an arbitrary zoom level.")

        func send(_ kind: NSEvent.EventType, _ delta: CGFloat, _ phase: NSEvent.Phase, inertia: NSEvent.Phase = []) {
            app.sendEvent(TrackpadInput(window, kind, delta, phase: phase, inertia: inertia))
        }
        send(.magnify, 0, .began)
        send(.magnify, 0.173, .changed)
        send(.magnify, 0, .ended)
        advance(0.05)
        let pinched = distance()
        precondition(close(pinched, arbitrary / 1.173, relative: 0.004),
                     "An arbitrary pinch delta must be reflected at gesture release.")
        advance(0.3)
        precondition(close(pinched, distance(), relative: 0.0002), "Pinch release must not start a settle animation.")

        send(.scrollWheel, -3.7, .began)
        send(.scrollWheel, -1.8, .changed)
        send(.scrollWheel, 0, .ended)
        advance(0.05)
        let scrollEnd = distance()
        precondition(scrollEnd > pinched * 1.001, "Precise scroll input must change the follow camera distance.")
        send(.scrollWheel, -11.1, [], inertia: .began)
        send(.scrollWheel, -4.6, [], inertia: .changed)
        send(.scrollWheel, 0, [], inertia: .ended)
        advance(0.3)
        precondition(close(scrollEnd, distance(), relative: 0.0002), "Scroll inertia must not move the released zoom.")

        paused = false
        progress = 0.111
        update()
        precondition(close(distance(), scrollEnd), "Resuming must keep the chosen zoom.")

        // MapKit enforces north-up at continental scales. Cross that boundary in both directions.
        func degreesFromNorth() -> Double { min(map.camera.heading, 360 - map.camera.heading) }
        let track = degreesFromNorth()
        precondition(track > 60)
        for target in [2_000_000.0, initial] {
            var previous = degreesFromNorth()
            var intermediates = Set<Int>()
            hold(to: target) {
                let heading = degreesFromNorth()
                if heading > 0.1 * track && heading < 0.9 * track { intermediates.insert(Int(heading)) }
                precondition(abs(heading - previous) < track * 0.65, "Zooming must not snap the camera to north.")
                previous = heading
            }
            precondition(intermediates.count >= 2)
            precondition(abs(degreesFromNorth() - (target == initial ? track : 0)) < 2)
        }

        following = false
        update(wait: 1.4)
        let free = distance()
        hold(to: free * 0.83)
        _ = checkNudge(-1)
        checkFreePinch()
        print(String(format: "Selected %.1f m by holding; pinch ended at %.1f m; scroll ended at %.1f m.", arbitrary, pinched, scrollEnd))

        // The passenger camera's pitched viewing distance can be much longer than its logical zoom.
        // Enter using the real zoom hold, stop partway, then reverse the same gesture.
        following = true
        paused = true
        let route = AirRouteGeometry(from: .stuttgart, to: .innsbruck)
        let profile = FlightProfile(distanceKm: route.distanceKm)
        motion = FlightMotionClock(profile: profile, elapsedAtAnchor: 165, mediaAnchor: nil)
        progress = motion!.fraction(at: CACurrentMediaTime())
        update()
        func waitFor(_ predicate: () -> Bool) {
            let deadline = Date().addingTimeInterval(9)
            while !predicate() && Date() < deadline { advance(0.012) }
            precondition(predicate(), "The requested window transition did not complete.")
        }
        control.begin(1)
        waitFor { windowBlend >= 0.35 }
        control.end()
        advance(0.12)
        let midway = windowBlend
        precondition(midway > 0 && midway < 0.9 && map.camera.pitch > 0)
        advance(0.2)
        precondition(abs(windowBlend - midway) < 0.002, "Releasing a pinch or button must preserve partial window zoom.")
        control.begin(-1)
        waitFor { windowBlend == 0 }
        control.end()
        control.openWindowView()
        waitFor { windowBlend >= 0.999 }
        advance(0.65)
        precondition(map.preferredConfiguration is MKImageryMapConfiguration, "The window must open over genuine satellite imagery.")
        let aircraft = route.point(at: progress!)
        let bearing = route.heading(at: progress!)
        func expectWindowLook(offset: Double) {
            let camera = map.camera
            let expectedBearing = bearing + offset
            let error = abs((camera.heading - expectedBearing + 720 + 180).truncatingRemainder(dividingBy: 360) - 180)
            precondition(camera.pitch > 25 && error < 2, "The camera must look out of the selected window.")
            let radians = Double(camera.pitch) * .pi / 180
            let eyeHeight = distance() * cos(radians)
            let expectedHeight = profile.position(at: 165).altitude
            precondition(close(eyeHeight, expectedHeight, relative: 0.03), "Panning must preserve the flight altitude.")
            let span = distance() * sin(radians)
            precondition(span > 50)
            let target = AirRouteGeometry.move(aircraft, bearing: expectedBearing, km: span / 1000)
            precondition(MKMapPoint(target).distance(to: MKMapPoint(camera.centerCoordinate)) < max(10, span * 0.02),
                         "The passenger camera must pivot around the aircraft while it follows the route.")
        }
        for seat in ["1A", "12B", "30C"] { precondition(WindowSeatSide(seat: seat) == .left) }
        for seat in ["1D", "12E", "30F"] { precondition(WindowSeatSide(seat: seat) == .right) }
        for side in [WindowSeatSide.left, .right] {
            seatSide = side
            for pan in [0.0, 48, -53, 0] {
                windowPan = pan
                update(wait: 0.03)
                expectWindowLook(offset: (side == .left ? -90 : 90) + pan)
            }
        }
        let beforePan = distance()
        app.sendEvent(TrackpadInput(window, .scrollWheel, 1, phase: .began, horizontal: 80))
        app.sendEvent(TrackpadInput(window, .scrollWheel, 1, phase: .changed, horizontal: 20))
        app.sendEvent(TrackpadInput(window, .scrollWheel, 0, phase: .ended))
        update(wait: 0.035)
        precondition(windowPan < -10 && close(distance(), beforePan), "A horizontal trackpad swipe must pan without zoom.")
        expectWindowLook(offset: 90 + windowPan)

        // Exercise the installed NSPanGestureRecognizer through AppKit's local event
        // queue, with mouse events addressed only to this process's test window.
        let center = map.convert(CGPoint(x: map.bounds.midX, y: map.bounds.midY), to: nil)
        let dragStart = windowPan
        let startTime = ProcessInfo.processInfo.systemUptime
        let dragEvents: [NSEvent.EventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseDragged,
                                               .leftMouseDragged, .leftMouseUp]
        for (i, kind) in dragEvents.enumerated() {
            let event = NSEvent.mouseEvent(with: kind, location: CGPoint(x: center.x - CGFloat(i) * 20, y: center.y),
                                           modifierFlags: [], timestamp: startTime + Double(i) * 0.03,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: i + 1,
                                           clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1)!
            app.postEvent(event, atStart: false)
        }
        let mouseDeadline = Date().addingTimeInterval(0.25)
        while let event = app.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                                        until: mouseDeadline, inMode: .default, dequeue: true) {
            app.sendEvent(event)
        }
        update(wait: 0.035)
        precondition(windowPan > dragStart + 8 && close(distance(), beforePan),
                     "Dragging the map left must turn the window view right without zooming.")
        expectWindowLook(offset: 90 + windowPan)
        windowPan = 0
        mode = .satellite
        update()
        precondition(windowBlend == 0 && map.preferredConfiguration is MKHybridMapConfiguration,
                     "Choosing another map style should return to the aircraft overhead.")
        control.openWindowView()
        waitFor { windowBlend >= 0.999 }
        advance(0.65)
        expectWindowLook(offset: 90)
        print(String(format: "Passenger window at %.0f° pitch. Both seat sides, left/right panning and eye position passed.", map.camera.pitch))
        let resumeTime = CACurrentMediaTime()
        motion = FlightMotionClock(profile: profile, elapsedAtAnchor: 600, mediaAnchor: resumeTime)
        paused = false
        update()
        let cruiseStart = MKMapPoint(map.camera.centerCoordinate)
        advance(0.5)
        precondition(cruiseStart.distance(to: MKMapPoint(map.camera.centerCoordinate)) > 25,
                     "The native 3D camera must advance along the route during the flight.")
        let pauseTime = 600 + CACurrentMediaTime() - resumeTime
        motion = FlightMotionClock(profile: profile, elapsedAtAnchor: pauseTime, mediaAnchor: nil)
        paused = true
        update()
        let stopped = MKMapPoint(map.camera.centerCoordinate)
        advance(0.25)
        precondition(stopped.distance(to: MKMapPoint(map.camera.centerCoordinate)) < 0.25)
        let pausedPitch = map.camera.pitch
        send(.magnify, -0.60, .changed)
        send(.magnify, 0, .ended)
        advance(0.1)
        precondition(map.camera.pitch < pausedPitch && windowBlend == 1,
                     "A small zoom-out in full window view must change the actual viewing angle.")
        send(.magnify, -0.72, .changed)
        send(.magnify, 0, .ended)
        advance(0.1)
        precondition(windowBlend > 0 && windowBlend < 1,
                     "Trackpad zoom must leave the window view through intermediate viewing angles.")
        following = false
        update(wait: 0.8)
        precondition(windowBlend == 0 && map.camera.pitch < 0.1, "The route overview must dismiss the window view.")
        following = true
        motion = FlightMotionClock(profile: profile, elapsedAtAnchor: 0, mediaAnchor: nil)
        progress = 0
        update()
        control.openWindowView()
        waitFor { windowBlend >= 0.999 }
        advance(0.65)
        let runwayView = map.camera.copy() as! MKMapCamera
        let probe = runwayView.copy() as! MKMapCamera
        probe.pitch = 84
        map.setCamera(probe, animated: false)
        let nativeMaximum = map.camera.pitch
        map.setCamera(runwayView, animated: false)
        precondition(runwayView.pitch > 0 && nativeMaximum - runwayView.pitch < 5,
                     "The runway window view should approach the native MapKit pitch limit.")
        print(String(format: "Runway view %.1f° vs native limit %.1f°.", runwayView.pitch, nativeMaximum))
        control.returnToAircraft()
        waitFor { windowBlend == 0 }
        precondition(map.camera.pitch < 0.1 && map.preferredConfiguration is MKHybridMapConfiguration,
                     "Returning to the aircraft should restore the previous native style and overhead camera.")
        print("Passed continuous zoom, window look, pause, follow, globe, overview and heading checks.")
    }
}
