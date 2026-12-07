import AppKit
import SwiftUI
import UserNotifications

@main
struct LockedInFlightApp: App {
    @NSApplicationDelegateAdaptor(FlightAppDelegate.self) var appDelegate
    @StateObject private var model = FlightModel()
    @StateObject private var notifications = FlightNotifications()
    @StateObject private var display = FlightDisplayActivity()
    @AppStorage("flightKeepDisplayAwake") private var keepAwake = false
    @State private var showHistory = false

    var body: some Scene {
        Window("Locked In Flight", id: "flight") {
            FlightDeck(model: model, showHistory: $showHistory)
                .environment(\.locale, Locale(identifier: "de_DE"))
                .frame(minWidth: model.phase == .flying || model.phase == .paused ? 430 : 640,
                       minHeight: model.phase == .flying || model.phase == .paused ? 295 : 450)
                .tint(.primary)
                .onChange(of: LandingNoticeState(model: model), initial: true) { _, state in
                    notifications.updateFlight(state)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    notifications.refresh()
                }
                .onChange(of: keepAwake && model.phase == .flying, initial: true) { _, enabled in
                    display.keepAwake(enabled)
                }
                .onDisappear { display.keepAwake(false) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1060, height: 710)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Flug") {
                Button("Flugbuch öffnen") { showHistory = true }
                    .keyboardShortcut("l", modifiers: .command)
                Divider()
                Button(model.phase == .paused ? "Flug fortsetzen" : "Flug pausieren") {
                    if model.phase == .paused { model.resume() } else { model.pause() }
                }
                .disabled(model.phase != .flying && model.phase != .paused)
                .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
        Settings {
            FlightPreferences(notifications: notifications)
                .environment(\.locale, Locale(identifier: "de_DE"))
                .tint(.primary)
        }
    }
}

final class FlightAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

enum Palette {
    static let ink = Color(white: 0.07)
    static let muted = Color(white: 0.34)
    static let paper = Color(white: 0.965)
    static let rule = Color(white: 0.83)
    static let night = Color(white: 0.07)
}

struct Kicker: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(1.65).foregroundStyle(Palette.muted)
    }
}

struct PrimaryAction: View {
    let title: String
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 15, weight: .semibold))
                Spacer()
                Image(systemName: "arrow.right").font(.system(size: 15, weight: .semibold))
            }.foregroundStyle(colorScheme == .dark ? Palette.ink : .white)
                .padding(.horizontal, 17).frame(height: 46)
                .background(colorScheme == .dark ? Color.white : Palette.ink, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
    }
}

struct Brand: View {
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "airplane.departure")
                .font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink)
                .frame(width: 31, height: 27).background(.white, in: RoundedRectangle(cornerRadius: 6))
            Text("Locked In Flight").font(.system(size: 16, weight: .bold)).tracking(-0.55)
        }
    }
}

enum AirportEnd: String, Identifiable { case origin, destination; var id: Self { self } }

struct FlightDeck: View {
    @ObservedObject var model: FlightModel
    @Binding var showHistory: Bool
    @StateObject private var audio = FlightAudio()
    @AppStorage("flightSoundVolume") private var soundVolume = FlightSoundControl.defaultVolume
    @AppStorage("flightSoundMuted") private var soundMuted = false
    @State private var airportEnd: AirportEnd?
    @State private var mapAirport: Airport?
    @AppStorage(FlightMapPreference.key) private var useAppleMaps = FlightMapPreference.defaultValue
    @State private var mapMode: MapDisplayMode = .globe
    @State private var resetID = 0
    @StateObject private var zoomControl = MapZoomControl()

    var body: some View {
        ZStack {
            switch model.phase {
            case .planning, .ticket:
                VStack(spacing: 0) {
                    HStack {
                        Brand()
                        Spacer()
                        FlightSoundControl(volume: $soundVolume, muted: $soundMuted, outputNotice: audio.outputNotice)
                            .padding(.trailing, 6)
                        Button { showHistory = true } label: {
                            Label("Flugbuch", systemImage: "book.closed").font(.system(size: 13, weight: .medium))
                        }.buttonStyle(.plain)
                        SettingsLink { Image(systemName: "gearshape").frame(width: 30, height: 30) }
                            .buttonStyle(.plain).help("Einstellungen").accessibilityLabel("Einstellungen")
                    }.padding(.leading, 84).padding(.trailing, 24).frame(height: 54)
                        .foregroundStyle(.white).background(Palette.night)
                    ZStack {
                        Color.black
                        FlightMap(origin: model.origin, destination: model.destination, airports: model.airports,
                                  progress: nil, mode: mapMode, followPlane: false, hideDestination: model.isSurpriseFlight,
                                  resetID: resetID, zoomControl: zoomControl, onAirport: { mapAirport = $0 })
                        mapControls
                    }.clipped()
                    DepartureBar(model: model, choose: { airportEnd = $0 })
                }.preferredColorScheme(.dark)
            case .flying, .paused:
                InFlightView(model: model, soundVolume: $soundVolume, soundMuted: $soundMuted,
                             outputNotice: audio.outputNotice, openLogbook: { showHistory = true })
            case .arrived:
                Arrival(model: model, history: { showHistory = true })
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: model.phase, initial: true) { updateSound() }
        .onChange(of: model.elapsedSeconds) { updateSound() }
        .onChange(of: soundMuted ? 0 : soundVolume) { updateSound() }
        .onDisappear { audio.stop() }
        .sheet(item: $airportEnd) { end in AirportChooser(model: model, end: end) }
        .sheet(item: $mapAirport) { airport in
            VStack(alignment: .leading, spacing: 18) {
                SheetTitle(title: "Flughafen auswählen") { mapAirport = nil }
                Text(airport.code).font(.system(size: 50, weight: .semibold, design: .monospaced))
                VStack(alignment: .leading, spacing: 4) {
                    Text(airport.city).font(.title2.bold())
                    Text(airport.name).font(.body)
                    Text(airport.country).foregroundStyle(Palette.muted)
                }
                PrimaryAction(title: "Als Ziel wählen") { model.setDestination(airport); mapAirport = nil }
                Button("Als Abflug wählen") { model.setOrigin(airport); mapAirport = nil }
                    .buttonStyle(.plain).frame(maxWidth: .infinity)
            }.padding(24).frame(width: 370).sheetPaper()
        }
        .sheet(isPresented: $showHistory) { Logbook(model: model) }
    }

    private func updateSound() {
        audio.update(phase: model.phase, speedKmh: model.speedKmh, altitudeMeters: model.altitudeMeters,
                     progress: model.progress, volume: soundMuted ? 0 : soundVolume)
    }

    private var mapControls: some View {
        VStack {
            HStack(alignment: .top) {
                if useAppleMaps && !model.isSurpriseFlight {
                    HStack(spacing: 2) {
                        ForEach([MapDisplayMode.globe, .satellite], id: \.self) { style in
                            Button { mapMode = style } label: {
                                Label(style == .globe ? "Globus" : "Satellit", systemImage: style == .globe ? "globe.europe.africa" : "map")
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(.horizontal, 10).frame(height: 29)
                                    .foregroundStyle(style == mapMode ? Palette.ink : .white)
                                    .background(style == mapMode ? Palette.paper : .clear, in: Capsule())
                            }.buttonStyle(.plain)
                                .accessibilityAddTraits(style == mapMode ? .isSelected : [])
                        }
                    }.padding(4).background(Palette.night.opacity(0.86), in: Capsule())
                }
                Spacer()
                VStack(spacing: 7) {
                    MapButton(icon: "scope", title: "Route zentrieren") { resetID += 1 }
                    MapZoomControls(control: zoomControl)
                }
            }
            Spacer()
        }.padding(18)
    }
}

extension View {
    func sheetPaper() -> some View {
        self.foregroundStyle(Palette.ink).background(Palette.paper)
            .tint(Palette.ink).environment(\.colorScheme, .light).preferredColorScheme(.light)
    }
}

struct SheetTitle: View {
    let title: String
    let close: () -> Void
    var body: some View {
        HStack {
            Text(title).font(.system(size: 21, weight: .bold)).tracking(-0.5)
            Spacer()
            Button(action: close) { Image(systemName: "xmark").frame(width: 28, height: 28).background(.black.opacity(0.07), in: Circle()) }
                .buttonStyle(.plain).accessibilityLabel("Schließen").keyboardShortcut(.cancelAction)
        }
    }
}

struct MapButton: View {
    let icon: String
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                .frame(width: 38, height: 38).foregroundStyle(.white)
                .background(.ultraThinMaterial, in: Circle())
                .background(.black.opacity(0.34), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.17), lineWidth: 0.7))
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

struct MapZoomControls: View {
    let control: MapZoomControl

    var body: some View {
        VStack(spacing: 0) {
            ZoomButton(control: control, direction: 1)
                .frame(width: 34, height: 32)
            Divider().frame(width: 21)
            ZoomButton(control: control, direction: -1)
                .frame(width: 34, height: 32)
        }
        .padding(2)
        .background(.ultraThinMaterial, in: Capsule())
        .background(.black.opacity(0.35), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.7))
    }
}

private struct ZoomButton: NSViewRepresentable {
    let control: MapZoomControl
    let direction: Int

    func makeNSView(context: Context) -> ZoomPressButton {
        let button = ZoomPressButton()
        let title = direction > 0 ? "Karte vergrößern" : "Karte verkleinern"
        let icon = direction > 0 ? "plus" : "minus"
        button.direction = direction
        button.title = ""
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        button.imagePosition = .imageOnly
        button.contentTintColor = .white
        button.isBordered = false
        button.keyEquivalent = direction > 0 ? "+" : "-"
        button.keyEquivalentModifierMask = .command
        button.toolTip = title + " · Für stufenlosen Zoom gedrückt halten"
        button.setAccessibilityLabel(title)
        button.setAccessibilityIdentifier(icon)
        button.target = button
        button.action = #selector(ZoomPressButton.activateOnce)
        return button
    }

    func updateNSView(_ button: ZoomPressButton, context: Context) {
        if button.control !== control { button.endPress(); button.control = control }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ZoomPressButton, context: Context) -> CGSize? {
        CGSize(width: 34, height: 32)
    }

    static func dismantleNSView(_ button: ZoomPressButton, coordinator: ()) { button.endPress() }
}

private final class ZoomPressButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    private static weak var activeButton: ZoomPressButton?
    weak var control: MapZoomControl?
    var direction = 1
    private var pressed = false
    private var releaseMonitor: Any?
    private var cancellationObservers: [NSObjectProtocol] = []

    // Accessibility and programmatic activation have no physical press duration.
    @objc func activateOnce() { control?.nudge(direction) }

    override func mouseDown(with event: NSEvent) { beginPress() }
    override func mouseUp(with event: NSEvent) { endPress() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let commandOnly = event.modifierFlags.intersection([.command, .option, .control]) == .command
        guard commandOnly, event.type == .keyDown, window?.isKeyWindow == true,
              event.charactersIgnoringModifiers == keyEquivalent || (direction > 0 && event.charactersIgnoringModifiers == "=")
        else { return super.performKeyEquivalent(with: event) }
        if !event.isARepeat { beginPress(keyCode: event.keyCode) }
        return true
    }

    private func beginPress(keyCode: UInt16? = nil) {
        guard !pressed, let window, let control else { return }
        // Switching +/- while the first key is still down transfers ownership of the hold.
        Self.activeButton?.endPress()
        Self.activeButton = self
        pressed = true
        highlight(true)
        control.begin(direction)
        releaseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] next in
            if next.type == .keyDown && next.keyCode == 53 { // Escape
                self?.endPress()
                return nil
            }
            guard let keyCode else { return next }
            if next.type == .keyUp && next.keyCode == keyCode {
                self?.endPress()
                return nil
            }
            if next.type == .flagsChanged && !next.modifierFlags.contains(.command) { self?.endPress() }
            return next
        }
        let notifications: [(Notification.Name, AnyObject)] = [
            (NSWindow.didResignKeyNotification, window), (NSWindow.willCloseNotification, window),
            (NSApplication.didResignActiveNotification, NSApp)
        ]
        for (name, object) in notifications {
            cancellationObservers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endPress() }
            })
        }
    }

    func endPress() {
        guard pressed else { return }
        pressed = false
        Self.activeButton = nil
        if let releaseMonitor { NSEvent.removeMonitor(releaseMonitor) }
        releaseMonitor = nil
        for observer in cancellationObservers { NotificationCenter.default.removeObserver(observer) }
        cancellationObservers.removeAll()
        highlight(false)
        control?.end()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { endPress() }
        super.viewWillMove(toWindow: newWindow)
    }
}

func clockText(_ seconds: Int) -> String {
    let total = max(0, seconds)
    return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                         : String(format: "%02d:%02d", total / 60, total % 60)
}

func durationText(_ minutes: Int) -> String {
    minutes >= 60 ? (minutes % 60 == 0 ? "\(minutes / 60) Std." : "\(minutes / 60) Std. \(minutes % 60) Min.") : "\(minutes) Min."
}
