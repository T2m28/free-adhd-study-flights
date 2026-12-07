import AppKit
import MapKit
import QuartzCore

/// Measures actual MapKit camera changes. Run in a macOS GUI session with the test window visible.
@main
struct FlightFrameCheck {
    private struct Sample {
        var time: TimeInterval
        var center: MKMapPoint
        var distance: CLLocationDistance
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            await check()
            exit(0)
        }
        app.run()
    }

    @MainActor private static func check() async {
        let frame = NSRect(x: 8, y: NSScreen.main!.visibleFrame.maxY - 246, width: 348, height: 238)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.hidesOnDeactivate = false
        window.level = .floating
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let chart = FlightChart(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = chart
        window.orderFrontRegardless()
        defer { chart.stop(); window.orderOut(nil) }
        let map = chart.subviews.compactMap { $0 as? MKMapView }.first!
        let route = AirRouteGeometry(from: .stuttgart, to: .innsbruck)
        let profile = FlightProfile(distanceKm: route.distanceKm)
        let started = CACurrentMediaTime()
        var clock = FlightMotionClock(profile: profile, elapsedAtAnchor: 600, mediaAnchor: started)
        var paused = false
        let zoomControl = MapZoomControl()

        func configure() {
            chart.configure(FlightMap(origin: .stuttgart, destination: .innsbruck, airports: [.stuttgart, .innsbruck],
                                      progress: clock.fraction(at: CACurrentMediaTime()), mode: .standard, followPlane: true,
                                      paused: paused, hudInset: 62, resetID: 0, zoomControl: zoomControl, motion: clock, onAirport: { _ in }))
            chart.layoutSubtreeIfNeeded()
        }
        func sample() -> Sample {
            let camera = map.camera
            return Sample(time: CACurrentMediaTime(), center: MKMapPoint(camera.centerCoordinate),
                          distance: camera.centerCoordinateDistance)
        }
        // Oversample so one display frame cannot masquerade as two independent camera updates.
        func observe(for seconds: TimeInterval) async -> [Sample] {
            var samples = [sample()]
            let end = samples[0].time + seconds
            while CACurrentMediaTime() < end {
                try? await Task.sleep(for: .milliseconds(4))
                samples.append(sample())
            }
            return samples
        }

        configure()
        try? await Task.sleep(for: .seconds(2))
        precondition(window.occlusionState.contains(.visible), "The motion check needs a visible test window.")
        let samples = await observe(for: 4.5)
        let first = samples.first!, last = samples.last!
        var distinct = [first]
        for s in samples.dropFirst() where s.center.distance(to: distinct.last!.center) > 0.02 {
            distinct.append(s)
        }
        let gaps = zip(distinct, distinct.dropFirst()).map { ($1.time - $0.time) * 1000 }.sorted()
        let hz = Double(gaps.count) / (last.time - first.time)
        precondition(!gaps.isEmpty, "Camera must advance between HUD updates.")
        print(String(format: "Follow camera %.1f updates/s; interval median %.1f ms, p95 %.1f ms",
                     hz, gaps[gaps.count / 2], gaps[gaps.count * 95 / 100]))
        precondition(hz >= 24, "Camera updates dropped well below the 30 Hz target.")
        // At cruise the jet follows a single geodesic over this observation interval.
        let remaining = distinct.map { $0.center.distance(to: MKMapPoint(route.point(at: 1))) }
        for (prev, next) in zip(remaining, remaining.dropFirst()) {
            precondition(next <= prev + 0.1, "The tracking camera must not move backwards.")
        }
        let lastFraction = clock.fraction(at: last.time)
        let headingError = abs((map.camera.heading - route.heading(at: lastFraction) + 540)
            .truncatingRemainder(dividingBy: 360) - 180)
        precondition(headingError < 0.2, "Following during a pan must preserve the direction of flight.")
        precondition(last.center.distance(to: MKMapPoint(route.point(at: lastFraction))) < 25,
                     "The follow camera must remain centered on the jet with the flight HUD visible.")
        let expected = (clock.fraction(at: last.time) - clock.fraction(at: first.time)) * route.distanceKm * 1000
        precondition(abs(first.center.distance(to: last.center) - expected) < expected * 0.06,
                     "Displayed travel must follow real elapsed time.")

        zoomControl.begin(-1)
        let zoom = await observe(for: 0.32)
        zoomControl.end()
        var zoomHeights = [first.distance]
        for s in zoom where abs(zoomHeights.last! - s.distance) > 0.5 { zoomHeights.append(s.distance) }
        print("Zoom-out displayed \(zoomHeights.count - 1) distinct intermediate/final camera distances.")
        precondition(zoomHeights.count >= 4, "Zoom must travel through intermediate scales.")
        precondition(zoom.last!.distance > first.distance * 1.20, "Zoom-out must increase visible ground area.")

        let frozenElapsed = 600 + CACurrentMediaTime() - started
        clock = FlightMotionClock(profile: profile, elapsedAtAnchor: frozenElapsed, mediaAnchor: nil)
        paused = true
        configure()
        try? await Task.sleep(for: .milliseconds(150))
        zoomControl.begin(1)
        let pausedSamples = await observe(for: 0.32)
        zoomControl.end()
        let pausedCenter = pausedSamples.first!.center
        precondition(pausedSamples.allSatisfy { $0.center.distance(to: pausedCenter) < 0.5 },
                     "Zoom in pause must keep the aircraft stationary.")
        precondition(abs(sample().distance - first.distance) < first.distance * 0.05,
                     "Equal opposite holds should return to the same scale.")
        let original = sample().distance
        zoomControl.nudge(-1)
        try? await Task.sleep(for: .milliseconds(400))
        precondition(sample().distance > original, "Accessibility activation must zoom out.")
        zoomControl.nudge(1)
        try? await Task.sleep(for: .milliseconds(400))
        precondition(abs(sample().distance - original) < original * 0.01,
                     "Opposite accessibility activations must preserve an arbitrary starting scale.")
        print("Camera advances in real time, zoom animates, and pausing holds the aircraft position.")
    }
}
