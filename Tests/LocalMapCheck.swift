import AppKit
import MapKit
import SwiftUI

/// Run with the bundled Earth.jpg next to the executable. No user preferences are used.
@main @MainActor
struct LocalMapCheck {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "tests.lockedinflight.localmap." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(defaults.object(forKey: "flightUseAppleMaps") == nil)
        precondition(Bundle.main.url(forResource: "Earth", withExtension: "jpg") != nil)
        let size = CGSize(width: 350, height: 245)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        window.contentView = host

        func mount<V: View>(_ view: V) {
            host.rootView = AnyView(view.frame(width: size.width, height: size.height).defaultAppStorage(defaults))
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            host.layoutSubtreeIfNeeded()
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func local() -> OfflineGlobe {
            let views = descendants(host)
            precondition(!views.contains { $0 is MKMapView || $0 is FlightChart }, "Local maps must never mount Apple's viewer.")
            return views.compactMap { $0 as? OfflineGlobe }.first!
        }
        func render(_ globe: OfflineGlobe) -> Data {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            globe.draw(globe.bounds)
            NSGraphicsContext.restoreGraphicsState()
            let data = bitmap.representation(using: .png, properties: [:])!
            precondition(data.count > 6_000, "The bundled surface must be rendered.")
            return data
        }
        let control = MapZoomControl()
        var picked: Airport?
        func plan(progress: Double? = nil, following: Bool = false, reset: Int = 0, detail: Bool = false) -> FlightMap {
            FlightMap(origin: .stuttgart, destination: .innsbruck, airports: detail ? [] : [.stuttgart, .innsbruck],
                      progress: progress, mode: .standard, followPlane: following, resetID: reset,
                      zoomControl: control, onAirport: { picked = $0 })
        }
        mount(plan())
        var globe = local()
        _ = render(globe)
        let center = globe.convert(CGPoint(x: size.width / 2, y: size.height / 2), to: nil)
        func mouse(_ type: NSEvent.EventType, _ location: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        globe.mouseDown(with: mouse(.leftMouseDown, center))
        globe.mouseUp(with: mouse(.leftMouseUp, center))
        precondition(picked != nil, "The departure globe must support airport selection.")
        let start = globe.zoom
        control.nudge(1)
        precondition(globe.zoom > start)
        let image = render(globe)
        globe.mouseDown(with: mouse(.leftMouseDown, center))
        globe.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: center.x + 45, y: center.y - 20)))
        precondition(render(globe) != image, "Dragging must rotate the local globe.")
        mount(plan(progress: 0.21, following: true))
        globe = local()
        precondition(globe.fraction == 0.21 && globe.zoom >= 5 && !control.canOpenWindowView)
        let early = render(globe)
        mount(plan(progress: 0.72, following: true))
        precondition(local().fraction == 0.72 && render(local()) != early)
        mount(plan(progress: 0.72, following: false, reset: 1))
        precondition(local().zoom == 1, "Route overview must recenter the globe.")
        mount(plan(detail: true))
        _ = render(local())
        let flight = FlightRecord(id: UUID(), origin: .stuttgart, destination: .innsbruck, date: Date(), minutes: 35,
                                  seat: "12A", activity: nil)
        mount(FlightLogRouteMap(overview: .init(records: [flight])))
        _ = render(local())
        if CommandLine.arguments.contains("--switch") {
            defaults.set(true, forKey: "flightUseAppleMaps")
            mount(plan())
            precondition(descendants(host).contains { $0 is MKMapView })
            defaults.set(false, forKey: "flightUseAppleMaps")
            mount(plan())
            _ = render(local())
        }
        print("Offline departure, pin selection, zoom, drag, flight tracking, overview and both log maps passed.")
    }
}
