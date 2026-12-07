import AppKit
import ScreenCaptureKit
import SwiftUI

/// Capture only windows created by this process. No desktop or other apps are captured.
@main @MainActor
enum MacScreenshots {
    static func main() async throws {
        guard #available(macOS 14.4, *) else { fatalError("macOS 14.4 or newer is required for current-process capture.") }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "examples.lockedinflight." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // Use the bundled map so the documentation can be regenerated without a network connection.
        let offline = ProcessInfo.processInfo.environment["FLIGHT_SCREENSHOTS_APPLE_MAPS"] != "1"
        defaults.set(!offline, forKey: FlightMapPreference.key)
        defaults.set(true, forKey: "flightSoundMuted")

        let sampleEpoch = Date(timeIntervalSince1970: 1_744_368_000)
        var mockNow = sampleEpoch
        let demo = FlightModel(defaults: defaults, now: { mockNow }, liveClock: false)
        let airports = Dictionary(uniqueKeysWithValues: demo.airports.map { ($0.code, $0) })
        func route(_ origin: String, _ destination: String) {
            demo.setOrigin(airports[origin]!)
            demo.setDestination(airports[destination]!)
        }
        let deck = { FlightDeck(model: demo, showHistory: .constant(false)) }
        route("BOS", "LHR")
        try await capture(deck(), root: root, name: "mac-departure", width: 1060, height: 680, defaults: defaults, settle: offline ? 1 : 7)

        // Seed the log through the same transitions as an actual flight. Advance the test clock only.
        for (start, end) in [("SFO", "LAX"), ("LAX", "LAS"), ("BOS", "JFK")] {
            route(start, end)
            demo.depart()
            mockNow = demo.scheduledLandingDate!.addingTimeInterval(1)
            demo.tick()
            demo.newFlight()
            mockNow.addTimeInterval(86_400)
        }
        route("SFO", "SEA")
        demo.depart()
        mockNow.addTimeInterval(44 * 60)
        demo.tick()
        try await capture(deck(), root: root, name: "mac-in-flight", width: 1060, height: 680, defaults: defaults, settle: offline ? 1 : 10)
        try await capture(Logbook(model: demo), root: root, name: "mac-flight-log", width: 650, height: 475, defaults: defaults, settle: 1)
    }

    @available(macOS 14.4, *)
    static func capture<V: View>(_ rootView: V, root: URL, name: String, width: Int, height: Int,
                                  defaults: UserDefaults, settle: Double) async throws {
        let size = NSSize(width: width, height: height)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 28, y: 38), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        let host = NSHostingView(rootView: rootView
            .frame(width: size.width, height: size.height)
            .environment(\.locale, Locale(identifier: "en_US"))
            .defaultAppStorage(defaults))
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .seconds(settle))
        let visible = try await SCShareableContent.currentProcess
        guard let ownWindow = visible.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw NSError(domain: "MacScreenshots", code: 1, userInfo: [NSLocalizedDescriptionKey: "The example window was not found."])
        }
        let config = SCStreamConfiguration()
        config.width = width * 2; config.height = height * 2
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!
        try data.write(to: root.appendingPathComponent(name + ".jpg"), options: .atomic)
        print("Saved \(name) (\(image.width) × \(image.height))")
    }
}
