import AppKit
import MapKit
import SwiftUI

/// Exercises Apple's native views with an isolated defaults suite. No live tiles
/// are needed for these assertions. MapKit itself may request data from Apple.
@main @MainActor
struct AppleMapCheck {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "tests.lockedinflight.applemap." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let size = CGSize(width: 520, height: 350)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        window.contentView = host

        func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func mount<V: View>(_ view: V) {
            host.rootView = AnyView(view.frame(width: size.width, height: size.height).defaultAppStorage(defaults))
            host.layoutSubtreeIfNeeded()
            wait(0.18)
            host.layoutSubtreeIfNeeded()
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func nativeMap() -> MKMapView {
            let maps = descendants(host).compactMap { $0 as? MKMapView }
            precondition(maps.count == 1, "Each map surface must host exactly one native Apple map.")
            return maps[0]
        }
        func plan(_ mode: MapDisplayMode, progress: Double? = nil, following: Bool = false) -> FlightMap {
            FlightMap(origin: .stuttgart, destination: .innsbruck, airports: [.stuttgart, .innsbruck],
                      progress: progress, mode: mode, followPlane: following, resetID: 0, onAirport: { _ in })
        }
        let record = FlightRecord(id: UUID(), origin: .stuttgart, destination: .innsbruck, date: Date(), minutes: 35,
                                  seat: "12A", activity: nil)
        for previousSetting in [nil, false, true] as [Bool?] {
            if let previousSetting { defaults.set(previousSetting, forKey: "flightUseAppleMaps") }
            else { defaults.removeObject(forKey: "flightUseAppleMaps") }
            mount(plan(.globe))
            precondition(nativeMap().preferredConfiguration is MKImageryMapConfiguration)
            mount(plan(.standard, progress: 0.25, following: true))
            let active = nativeMap()
            precondition(active.preferredConfiguration is MKStandardMapConfiguration)
            active.delegate?.mapViewDidFailLoadingMap?(active, withError: URLError(.notConnectedToInternet))
            precondition(nativeMap() === active, "A load error must not replace the camera or the map provider.")
            mount(plan(.satellite, progress: 0.25, following: true))
            precondition(nativeMap().preferredConfiguration is MKHybridMapConfiguration)
            mount(FlightLogRouteMap(overview: .init(records: [record])))
            let history = nativeMap()
            precondition(history.annotations.count == 2 && !history.overlays.isEmpty,
                         "A saved flight must use native airport annotations and route overlays.")
        }

        let status = AppleMapAvailability()
        status.didFail(URLError(.notConnectedToInternet))
        wait(1.7)
        precondition(status.message != nil)
        status.didRender()
        precondition(status.message == nil)
        status.didFail(URLError(.cancelled))
        wait(1.7)
        precondition(status.message == nil, "Cancelled tile requests during zoom are expected.")
        print("Apple Maps passed for departure, in-flight views and the flight log with fresh and legacy settings. Load failure and recovery passed.")
    }
}
