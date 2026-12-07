import SwiftUI
import AppKit

struct InFlightView: View {
    @ObservedObject var model: FlightModel
    @Binding var soundVolume: Double
    @Binding var soundMuted: Bool
    var outputNotice: String?
    var openLogbook: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(FlightMapPreference.key) private var useAppleMaps = FlightMapPreference.defaultValue
    @AppStorage("flightDistanceUnit") private var unit = FlightDistanceUnit.kilometers
    @State private var mode: MapDisplayMode = .standard
    @State private var following = true
    @State private var windowBlend = 0.0
    @State private var windowPan = 0.0
    @State private var panMotion: Task<Void, Never>?
    @State private var wantsWindowView = false
    @State private var resetID = 0
    @StateObject private var zoomControl = MapZoomControl()
    @State private var details = false
    @State private var styles = false
    @State private var confirmEnd = false
    @State private var stayOnTop = false
    @State private var window: NSWindow?

    private var seatSide: WindowSeatSide { WindowSeatSide(seat: model.legacySeat ?? "") }
    private var lookingOutside: Bool { windowBlend > 0 }

    var body: some View {
        ZStack(alignment: .top) {
            Palette.night
            ZStack(alignment: .bottom) {
                GeometryReader { frame in mapContent(size: frame.size) }
                instruments
            }
            mapControls
        }
        .preferredColorScheme(.dark)
        .background(WindowReader { window = $0 })
        .onChange(of: zoomControl.canOpenWindowView) { _, available in
            if available && wantsWindowView {
                wantsWindowView = false
                zoomControl.openWindowView()
            }
        }
        .onChange(of: useAppleMaps) {
            wantsWindowView = false
            windowBlend = 0
            windowPan = 0
            panMotion?.cancel()
        }
        .onChange(of: lookingOutside) { _, active in
            if !active {
                panMotion?.cancel()
                windowPan = 0
            }
        }
        .onDisappear {
            panMotion?.cancel()
            window?.level = .normal
        }
        .alert("End this flight early?", isPresented: $confirmEnd) {
            Button("Keep flying", role: .cancel) { }
            Button("End flight", role: .destructive) { model.cancelFlight() }
        } message: {
            Text("Your focus time so far will be saved in the flight log on this Mac.")
        }
    }

    @ViewBuilder
    private func mapContent(size: CGSize) -> some View {
        let cabin = CabinWindowLayout(size: size, side: seatSide, pan: reduceMotion ? 0 : windowPan)
        let mapInset = 62 + (cabin.bottomInset - 62) * windowBlend
        let leadingInset = cabin.leadingInset * windowBlend
        let nearWindow = max(0, (windowBlend - 0.8) / 0.2)
        let upperFrame = cabin.topInset * nearWindow * nearWindow
        ZStack {
            FlightMap(origin: model.origin, destination: model.destination, airports: model.airports,
                      progress: model.progress, mode: mode, followPlane: following, paused: model.phase == .paused,
                      hideDestination: model.isSurpriseFlight, hudInset: mapInset, hudLeadingInset: leadingInset, resetID: resetID,
                      zoomControl: zoomControl, motion: model.motionClock,
                      windowSeatSide: seatSide, windowPan: windowPan, onWindowViewChange: { windowBlend = $0 },
                      onWindowPan: { delta in
                          panMotion?.cancel()
                          windowPan = clampedPan(windowPan + delta)
                      }, onAirport: { _ in details = true })
                .padding(.top, upperFrame)
            if lookingOutside {
                CabinWindowView(layout: cabin).opacity(windowBlend)
            }
        }
    }

    private var mapControls: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    MapButton(icon: model.phase == .paused ? "play.fill" : "pause.fill", title: model.phase == .paused ? "Resume flight" : "Pause flight") {
                        if model.phase == .paused { model.resume() } else { model.pause() }
                    }
                    FlightSoundControl(volume: $soundVolume, muted: $soundMuted, outputNotice: outputNotice)
                }
                MapButton(icon: "airplane", title: "Flight details") { details.toggle() }
                    .popover(isPresented: $details, arrowEdge: .trailing) { flightInfo }
                MapZoomControls(control: zoomControl)
            }
            Spacer()
            VStack(spacing: 7) {
                VStack(spacing: 0) {
                    if !model.isSurpriseFlight {
                        cameraButton("point.topleft.down.to.point.bottomright.curvepath", title: "Show entire route", active: !following) {
                            wantsWindowView = false
                            following = false; resetID += 1
                        }
                    }
                    cameraButton("location.north.fill", title: "Follow the plane from above", active: following && !lookingOutside) {
                        wantsWindowView = false
                        if following && mode != .globe {
                            zoomControl.returnToAircraft()
                        } else {
                            if mode == .globe { mode = .standard }
                            following = true
                            resetID += 1
                        }
                    }
                    if useAppleMaps {
                        cameraButton("rectangle.portrait", title: "Open window view (beta)", active: lookingOutside) {
                            enterWindowView()
                        }
                        .accessibilityHint("Zoom all the way in to open the window view.")
                        .overlay(alignment: .leading) {
                            Text(lookingOutside ? "Window view · Beta" : "Beta")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Palette.night.opacity(0.9), in: Capsule())
                                .fixedSize()
                                .padding(.trailing, 7)
                                .frame(width: 0, alignment: .trailing)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .disabled(following && !zoomControl.canOpenWindowView)
                    }
                }.padding(2).background(.ultraThinMaterial, in: Capsule())
                    .background(.black.opacity(0.35), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.7))
                MapButton(icon: "map.fill", title: "Map view") { styles.toggle() }
                    .popover(isPresented: $styles, arrowEdge: .leading) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Map view").font(.headline).padding(.bottom, 4)
                            if !useAppleMaps {
                                Text("The offline globe is stored on your Mac.")
                                    .font(.callout).foregroundStyle(.secondary)
                                Text("Enable Apple Maps to download satellite imagery for this area and use the window view (beta).")
                                    .font(.callout).foregroundStyle(.secondary)
                                Button("Enable Apple Maps") {
                                    useAppleMaps = true
                                    styles = false
                                }
                            } else if model.isSurpriseFlight {
                                Text("Surprise flights show satellite imagery with place names hidden.")
                                    .font(.callout).foregroundStyle(.secondary)
                            } else {
                                ForEach([MapDisplayMode.standard, .satellite, .globe], id: \.self) { value in
                                    Button {
                                        wantsWindowView = false
                                        if lookingOutside { zoomControl.returnToAircraft() }
                                        mode = value
                                        if value == .globe { following = false }
                                        styles = false
                                    } label: {
                                        HStack {
                                            Text(value == .standard ? "Apple Maps · Standard" : value == .satellite ? "Apple Maps · Satellite" : "Globe")
                                            Spacer()
                                            if value == mode { Image(systemName: "checkmark") }
                                        }.contentShape(Rectangle()).padding(.vertical, 5)
                                    }.buttonStyle(.plain)
                                }
                            }
                            if useAppleMaps && !lookingOutside && (!following || zoomControl.canOpenWindowView) {
                                Divider()
                                Button {
                                    styles = false
                                    enterWindowView()
                                } label: {
                                    Label("Window view (beta)", systemImage: "rectangle.portrait")
                                        .padding(.vertical, 5)
                                }.buttonStyle(.plain)
                                    .help("You can also zoom all the way in to open it.")
                            }
                        }.padding(15).frame(width: 235)
                    }
                MapButton(icon: stayOnTop ? "pin.fill" : "macwindow", title: stayOnTop ? "Stop keeping window on top" : "Keep window on top while studying") {
                    stayOnTop.toggle()
                    window?.level = stayOnTop ? .floating : .normal
                }
            }
        }.padding(.horizontal, 12).padding(.top, 45)
    }

    private func enterWindowView() {
        if zoomControl.canOpenWindowView && following {
            wantsWindowView = false
            zoomControl.openWindowView()
        } else {
            wantsWindowView = true
            if mode == .globe { mode = .satellite }
            following = true
            resetID += 1
        }
    }

    private func clampedPan(_ angle: Double) -> Double {
        min(WindowSeatSide.panLimit, max(-WindowSeatSide.panLimit, angle))
    }

    private func look(toward angle: Double) {
        panMotion?.cancel()
        let start = windowPan
        let target = clampedPan(angle)
        guard !reduceMotion, abs(target - start) > 0.1 else { windowPan = target; return }
        let began = ProcessInfo.processInfo.systemUptime
        panMotion = Task { @MainActor in
            while !Task.isCancelled {
                let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / 0.20)
                windowPan = start + (target - start) * t * t * (3 - 2 * t)
                if t == 1 { return }
                try? await Task.sleep(for: .milliseconds(32))
            }
        }
    }

    private var lookControls: some View {
        HStack(spacing: 0) {
            cameraButton("chevron.left", title: "Look left", active: false) { look(toward: windowPan - 15) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            cameraButton("scope", title: "Center the window view", active: abs(windowPan) < 0.1) { look(toward: 0) }
            cameraButton("chevron.right", title: "Look right", active: false) { look(toward: windowPan + 15) }
                .keyboardShortcut(.rightArrow, modifiers: [])
        }
        .background(Palette.night.opacity(0.88), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.7))
        .help("Drag left or right to look around")
    }

    private func cameraButton(_ image: String, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(active ? 1 : 0.76)).frame(width: 34, height: 32)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
            .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    private var instruments: some View {
        HStack(alignment: .bottom) {
            instrument("Time remaining", value: String(Int(ceil(Double(model.remainingSeconds) / 60))), unit: "min")
                .help("Time remaining: " + clockText(model.remainingSeconds))
            Spacer()
            VStack(spacing: 2) {
                if model.phase == .paused {
                    Label("Paused", systemImage: "pause.circle").font(.system(size: 13, weight: .medium))
                        .padding(.bottom, 3)
                }
                if lookingOutside { lookControls }
            }
            Spacer()
            instrument("Distance remaining", value: String(Int(unit.value(kilometers: model.remainingKm).rounded())), unit: unit.symbol, alignment: .trailing)
                .help(model.isSurpriseFlight ? "Distance remaining until landing" : "Distance remaining to " + model.destination.displayCity)
        }.foregroundStyle(.white).padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 10)
            .background {
                ZStack {
                    Rectangle().fill(.thinMaterial)
                        .mask(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom))
                    LinearGradient(colors: [.clear, .black.opacity(0.4)], startPoint: .top, endPoint: .bottom)
                }
            }
    }

    private func instrument(_ label: String, value: String, unit: String, alignment: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.68))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 26, weight: .bold)).monospacedDigit()
                Text(unit).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white.opacity(0.78))
            }
        }
    }

    private var flightInfo: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("\(model.origin.code)  →  \(model.isSurpriseFlight ? "???" : model.destination.code)").font(.system(size: 23, weight: .semibold, design: .monospaced))
            Text(model.isSurpriseFlight ? "Surprise flight from " + model.origin.displayCity : model.origin.displayCity + " to " + model.destination.displayCity).font(.subheadline)
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                info("Flight", model.ticket?.flightNumber ?? "—")
                info("Flight phase", model.flightStage)
                info("Time remaining", clockText(model.remainingSeconds))
                info("Simulated altitude", "\(Int(model.altitudeMeters.rounded())) m")
                info("Speed", "\(Int(model.speedKmh.rounded())) km/h")
            }.font(.system(size: 12))
            Divider()
            Button { details = false; openLogbook() } label: { Label("Open flight log", systemImage: "book.closed") }
                .buttonStyle(.plain)
            Button("End flight early…") { details = false; confirmEnd = true }.buttonStyle(.plain)
        }.padding(16).frame(minWidth: 255)
    }

    private func info(_ label: String, _ value: String) -> some View {
        GridRow { Text(label).foregroundStyle(.secondary); Text(value).monospacedDigit() }
    }
}

struct WindowReader: NSViewRepresentable {
    var report: (NSWindow) -> Void
    final class Attachment: NSView {
        var report: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self] in self?.report?(window) }
        }
    }
    func makeNSView(context: Context) -> Attachment {
        let view = Attachment()
        view.report = report
        return view
    }
    func updateNSView(_ nsView: Attachment, context: Context) { }
}
