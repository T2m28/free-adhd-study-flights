import AppKit
import ScreenCaptureKit
import SwiftUI

/// Capture only windows created by this process. No desktop or other apps are captured.
@main @MainActor
enum MacScreenshots {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await renderExamples(); exit(EXIT_SUCCESS) }
            catch { FileHandle.standardError.write(Data("Screenshot error: \(error)\n".utf8)); exit(EXIT_FAILURE) }
        }
        // MapKit's onscreen renderer needs the full AppKit event loop.
        app.run()
    }

    static func renderExamples() async throws {
        guard #available(macOS 14.4, *) else { fatalError("macOS 14.4 or newer is required for current-process capture.") }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "examples.lockedinflight." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // The two map shots require a working connection to Apple's map service.
        let previewMaps = ProcessInfo.processInfo.environment["FLIGHT_SCREENSHOTS_SKIP_MAPS"] != "1"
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
        try await capture(AirportChooser(model: demo, end: .origin), root: root, name: "mac-airports", width: 510, height: 480, defaults: defaults, settle: 1)
        if previewMaps {
            try await capture(deck(), root: root, name: "mac-departure", width: 1060, height: 680, defaults: defaults, settle: 12)
        }

        // Seed the log through the same transitions as an actual flight. Advance the test clock only.
        for (start, end) in [("SFO", "LAX"), ("LAX", "LAS"), ("BOS", "JFK")] {
            route(start, end)
            demo.depart()
            mockNow = demo.scheduledLandingDate!.addingTimeInterval(1)
            demo.tick()
            demo.newFlight()
            mockNow.addTimeInterval(86_400)
        }
        route("STR", "INN")
        demo.depart()
        mockNow.addTimeInterval(150)
        demo.tick()
        if previewMaps {
            try await capture(deck(), root: root, name: "mac-in-flight", width: 1060, height: 680, defaults: defaults, settle: 12)
        }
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
        try await Task.sleep(for: .seconds(0.25))
        let visible = try await SCShareableContent.currentProcess
        guard let ownWindow = visible.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw NSError(domain: "MacScreenshots", code: 1, userInfo: [NSLocalizedDescriptionKey: "The example window was not found."])
        }
        let config = SCStreamConfiguration()
        config.width = width * 2; config.height = height * 2
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
        // Warm the window server's backing surface before waiting for Metal/MapKit tiles.
        _ = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try await Task.sleep(for: .seconds(settle))
        var image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        if name == "mac-departure" || name == "mac-in-flight" {
            // These fixed scenes contain varied land and water or city streets. A flat render
            // with only our flight controls is not a map screenshot and must not overwrite one.
            for _ in 0..<3 where !containsMapDetail(image) {
                try await Task.sleep(for: .seconds(4))
                image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            }
            guard containsMapDetail(image) else {
                throw NSError(domain: "MacScreenshots", code: 2, userInfo: [NSLocalizedDescriptionKey: "Apple Maps tiles did not render for \(name). The previous image is unchanged."])
            }
        }
        let bitmap = NSBitmapImageRep(cgImage: image)
        let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!
        try data.write(to: root.appendingPathComponent(name + ".jpg"), options: .atomic)
        print("Saved \(name) (\(image.width) × \(image.height))")
    }

    private static func containsMapDetail(_ image: CGImage) -> Bool {
        let w = 48, h = 32
        guard let crop = image.cropping(to: CGRect(x: Double(image.width) * 0.15, y: Double(image.height) * 0.20,
                                                   width: Double(image.width) * 0.70, height: Double(image.height) * 0.55)),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data else { return false }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var bins = [Int: Int]()
        for n in 0..<(w * h) {
            let i = n * 4
            let key = (Int(bytes[i] >> 4) << 8) | (Int(bytes[i + 1] >> 4) << 4) | Int(bytes[i + 2] >> 4)
            bins[key, default: 0] += 1
        }
        return bins.count > 10 && (bins.values.max() ?? 0) < w * h * 9 / 10
    }
}
