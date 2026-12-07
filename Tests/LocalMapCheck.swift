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
        let providerKey = "flightUseAppleMaps"
        let checkAppleMaps = CommandLine.arguments.contains("--switch")
        precondition(defaults.object(forKey: providerKey) == nil)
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
        func checkNativeMap(_ message: String) {
            precondition(descendants(host).contains { $0 is MKMapView }, message)
        }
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
        let flight = FlightRecord(id: UUID(), origin: .stuttgart, destination: .innsbruck, date: Date(), minutes: 35,
                                  seat: "12A", activity: nil)
        func logMap() -> FlightLogRouteMap { FlightLogRouteMap(overview: .init(records: [flight])) }
        if checkAppleMaps {
            mount(plan())
            checkNativeMap("A fresh installation must show Apple Maps when selecting airports.")
            mount(logMap())
            checkNativeMap("A fresh installation must show Apple Maps in the flight log.")
            precondition(defaults.persistentDomain(forName: suite)?[providerKey] == nil)
        }
        // The normal test suite is offline, regardless of the app's initial map preference.
        defaults.set(false, forKey: providerKey)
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
        mount(logMap())
        _ = render(local())
        if checkAppleMaps {
            defaults.set(true, forKey: providerKey)
            mount(logMap())
            checkNativeMap("Re-enabling Apple Maps must update the flight log.")
            mount(plan())
            checkNativeMap("Re-enabling Apple Maps must update the departure map.")
            defaults.set(false, forKey: providerKey)
            mount(plan())
            _ = render(local())
            mount(logMap())
            _ = render(local())
            print("Apple Maps default and provider switching passed for the departure map and the flight log.")
        }
        print("Offline departure, pin selection, zoom, drag, flight tracking, overview and both log maps passed.")
    }
}
