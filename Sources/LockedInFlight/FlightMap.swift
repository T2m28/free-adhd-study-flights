import SwiftUI
import AppKit
import MapKit
import QuartzCore
import Network
import simd

enum FlightMapPreference {
    static let key = "flightUseAppleMaps"
    static let defaultValue = true
}

enum MapDisplayMode: String, CaseIterable {
    case globe, standard, satellite
}

@MainActor
private protocol FlightZoomTarget: AnyObject {
    var supportsWindowView: Bool { get }
    func beginZoom(_ direction: Int)
    func endZoom()
    func nudgeZoom(_ direction: Int)
    func zoomToWindow()
    func zoomToAircraft()
}

final class MapZoomControl: ObservableObject {
    fileprivate weak var chart: (any FlightZoomTarget)?
    @Published fileprivate(set) var canOpenWindowView = false

    @MainActor fileprivate func refreshWindowViewAvailability() {
        guard canOpenWindowView != (chart?.supportsWindowView == true) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let available = self.chart?.supportsWindowView == true
            if self.canOpenWindowView != available { self.canOpenWindowView = available }
        }
    }

    @MainActor func begin(_ direction: Int) { chart?.beginZoom(direction) }
    @MainActor func end() { chart?.endZoom() }
    @MainActor func nudge(_ direction: Int) { chart?.nudgeZoom(direction) }
    @MainActor func openWindowView() { chart?.zoomToWindow() }
    @MainActor func returnToAircraft() { chart?.zoomToAircraft() }
}

struct FlightMap: View {
    let origin: Airport
    let destination: Airport
    let airports: [Airport]
    let progress: Double?
    let mode: MapDisplayMode
    let followPlane: Bool
    var paused: Bool = false
    var hideDestination: Bool = false
    var hudInset: CGFloat = 0
    var hudLeadingInset: CGFloat = 0
    let resetID: Int
    var zoomControl: MapZoomControl? = nil
    var motion: FlightMotionClock? = nil
    var windowSeatSide: WindowSeatSide = .left
    var windowPan: Double = 0
    var onWindowViewChange: ((Double) -> Void)? = nil
    var onWindowPan: ((Double) -> Void)? = nil
    let onAirport: (Airport) -> Void

    var body: some View { FlightMapSurface(plan: self) }
}

private struct FlightMapSurface: View {
    let plan: FlightMap
    @AppStorage(FlightMapPreference.key) private var useAppleMaps = FlightMapPreference.defaultValue

    var body: some View {
        if useAppleMaps {
            AppleFlightMap(plan: plan)
        } else {
            LocalFlightMap(plan: plan)
        }
    }
}

private struct AppleFlightMap: NSViewRepresentable {
    let plan: FlightMap
    func makeNSView(context: Context) -> FlightChart { FlightChart(frame: .zero) }
    func updateNSView(_ view: FlightChart, context: Context) { view.configure(plan) }

    static func dismantleNSView(_ view: FlightChart, coordinator: Void) { view.stop() }
}

// The local branch owns only an on-device globe. Apple's view and network monitor
// are constructed exclusively by AppleFlightMap after explicit opt-in.
private struct LocalFlightMap: NSViewRepresentable {
    let plan: FlightMap
    func makeNSView(context: Context) -> LocalFlightGlobe { LocalFlightGlobe(frame: .zero) }
    func updateNSView(_ view: LocalFlightGlobe, context: Context) { view.update(plan) }
    static func dismantleNSView(_ view: LocalFlightGlobe, coordinator: Void) { view.stop() }
}

private final class LocalFlightGlobe: OfflineGlobe, FlightZoomTarget {
    private var current: FlightMap?
    private var track: AirRouteGeometry?
    private var frameLink: CADisplayLink?
    private var heldZoom: (direction: Int, start: CFTimeInterval, scale: Double)?
    var supportsWindowView: Bool { false }

    func update(_ plan: FlightMap) {
        let old = current
        let changed = old?.origin.code != plan.origin.code || old?.destination.code != plan.destination.code
        if changed { track = AirRouteGeometry(from: plan.origin, to: plan.destination) }
        if old?.zoomControl !== plan.zoomControl, let control = old?.zoomControl, control.chart === self {
            control.chart = nil
            control.refreshWindowViewAvailability()
        }
        let reframe = changed || old?.resetID != plan.resetID || old?.followPlane != plan.followPlane ||
            (old?.progress == nil) != (plan.progress == nil)
        current = plan
        configure(plan, route: track, recenter: reframe)
        if let motion = plan.motion, !plan.paused { fraction = motion.fraction(at: CACurrentMediaTime()) }
        if reframe && plan.followPlane && plan.progress != nil { zoomToAircraft() }
        plan.zoomControl?.chart = self
        plan.zoomControl?.refreshWindowViewAvailability()
        if old == nil {
            DispatchQueue.main.async { [weak self] in self?.current?.onWindowViewChange?(0) }
        }
        updateFrames()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { heldZoom = nil }
        updateFrames()
    }

    func stop() {
        if let control = current?.zoomControl, control.chart === self {
            control.chart = nil
            control.refreshWindowViewAvailability()
        }
        current = nil
        heldZoom = nil
        updateFrames()
    }

    func zoomToAircraft() {
        if let point = track?.point(at: fraction) { follow(point) }
    }

    func zoomToWindow() {}

    func beginZoom(_ direction: Int) {
        guard direction != 0 else { return }
        heldZoom = (direction, CACurrentMediaTime(), zoom)
        updateFrames()
    }

    func endZoom() {
        applyHeldZoom(at: CACurrentMediaTime())
        heldZoom = nil
        updateFrames()
    }

    func nudgeZoom(_ direction: Int) { applyZoom(exp(Double(direction) * 0.1)) }

    private func applyHeldZoom(at time: CFTimeInterval) {
        guard let heldZoom else { return }
        let amount = Double(heldZoom.direction) * 1.4 * min(10, max(0, time - heldZoom.start))
        applyZoom(heldZoom.scale * exp(amount) / zoom)
    }

    private func updateFrames() {
        guard window != nil && (heldZoom != nil || (current?.motion != nil && current?.paused == false)) else {
            frameLink?.invalidate()
            frameLink = nil
            return
        }
        guard frameLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(frame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        frameLink = link
    }

    @objc private func frame(_ link: CADisplayLink) {
        if let clock = current?.motion, current?.paused == false { fraction = clock.fraction(at: link.targetTimestamp) }
        applyHeldZoom(at: link.targetTimestamp)
    }
}

private final class AirportMark: NSObject, MKAnnotation {
    let airport: Airport
    let role: Int // 0 airport, 1 departure, 2 arrival
    let labelOnLeft: Bool
    let coordinate: CLLocationCoordinate2D
    var title: String? { airport.code }
    init(_ airport: Airport, role: Int, labelOnLeft: Bool = false, coordinate: CLLocationCoordinate2D? = nil) {
        self.airport = airport
        self.role = role
        self.labelOnLeft = labelOnLeft
        self.coordinate = coordinate ?? airport.coordinate
    }
}

let flownTrackColor = NSColor(white: 0.68, alpha: 1)
let flownTrackDash: [CGFloat] = [6, 4]

func drawAirportEndpoint(in ctx: CGContext, at point: CGPoint, diameter: CGFloat, isDeparture: Bool) {
    let box = CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2, width: diameter, height: diameter)
    let symbol = isDeparture ? CGPath(ellipseIn: box, transform: nil)
        : CGPath(roundedRect: box, cornerWidth: 1, cornerHeight: 1, transform: nil)
    ctx.saveGState()
    ctx.setStrokeColor(NSColor.black.cgColor)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.setLineWidth(1.4)
    ctx.addPath(symbol)
    ctx.drawPath(using: .fillStroke)
    if isDeparture {
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillEllipse(in: box.insetBy(dx: diameter * 0.28, dy: diameter * 0.28))
    }
    ctx.restoreGState()
}

private final class FlightMapView: MKMapView {
    override func magnify(with event: NSEvent) {
        guard isZoomEnabled, !event.phase.contains(.cancelled), event.magnification.isFinite,
              event.magnification != 0 else { return }
        let cursor = convert(event.locationInWindow, from: nil)
        let anchor = convert(cursor, toCoordinateFrom: self)
        // Apply each finger delta once. No inertial animation runs after release.
        setDistance(camera.centerCoordinateDistance / max(0.01, 1 + event.magnification),
                    keeping: anchor, at: cursor)
    }

    fileprivate func setDistance(_ distance: Double, keeping anchor: CLLocationCoordinate2D, at cursor: CGPoint) {
        guard distance.isFinite, distance > 0 else { return }
        let before = camera.centerCoordinateDistance
        let adjusted = camera.copy() as! MKMapCamera
        adjusted.centerCoordinateDistance = distance
        setCamera(adjusted, animated: false)
        guard CLLocationCoordinate2DIsValid(anchor), abs(camera.centerCoordinateDistance - before) > 0.000_001 else { return }
        let underCursor = convert(cursor, toCoordinateFrom: self)
        guard CLLocationCoordinate2DIsValid(underCursor) else { return }
        let wanted = MKMapPoint(anchor), actual = MKMapPoint(underCursor)
        let world = MKMapRect.world.size.width
        var dx = wanted.x - actual.x
        dx -= (dx / world).rounded() * world
        let center = MKMapPoint(camera.centerCoordinate)
        centerCoordinate = MKMapPoint(x: center.x + dx, y: center.y + wanted.y - actual.y).coordinate
    }
}

/// Smooth discrete wheel ticks and keyboard or accessibility presses only.
private struct ZoomMotion {
    var distance: Double
    var destination: Double
    var lastFrame: TimeInterval
    var anchor: (coordinate: CLLocationCoordinate2D, point: CGPoint)?

    mutating func advance(to time: TimeInterval) -> Bool {
        let dt = max(0, time - lastFrame)
        lastFrame = max(time, lastFrame)
        let difference = log(destination / distance)
        // Cap the distance covered in one frame when several wheel ticks arrive together.
        let travel = min(abs(difference) * (1 - exp(-dt / 0.045)), 3.2 * dt)
        let gap = difference - (difference < 0 ? -travel : travel)
        if abs(gap) < 0.0008 {
            distance = destination
            return true
        }
        distance = destination * exp(-gap)
        return false
    }
}

final class FlightChart: NSView, MKMapViewDelegate, FlightZoomTarget {
    fileprivate let map = FlightMapView(frame: .zero)
    private lazy var windowLook = WindowLookGesture(map: map) { [weak self] degrees in
        self?.plan?.onWindowPan?(degrees)
    }
    private let artwork = FlightArtwork(frame: .zero)
    private let nativeTrack = NativeFlightTrack()
    private var handoff: DispatchWorkItem?
    private var updatingArtwork = false
    private let offline = OfflineGlobe(frame: .zero)
    private var monitor: NWPathMonitor?
    private var frameLink: CADisplayLink?
    private var zoomMotion: ZoomMotion?
    private var heldZoom: (direction: Double, start: TimeInterval, distance: Double)?
    private var pendingGestureDistance: Double?
    private var pins: [String: AirportMark] = [:]
    private var pendingPinRefresh: DispatchWorkItem?
    private var isOffline = false
    private var networkAvailable = true
    private var pendingOfflineFallback: DispatchWorkItem?
    fileprivate var plan: FlightMap?
    fileprivate var route: AirRouteGeometry?
    fileprivate private(set) var fraction = 0.0
    private var lastFollowPoint: CLLocationCoordinate2D?
    private var lastFollowHeading = 0.0
    private var unwrappedCourse: Double?
    private var followDistance: CLLocationDistance?
    private var flightAltitude = 0.0
    private var windowViewBlend = 0.0
    private var showingWindowImagery = false
    private var installedStyle: MapDisplayMode?
    private var windowPitchBands: [(slantScale: Double, tilt: Double)] = []
    private var windowViewUpdateQueued = false
    private var zoomEvents: Any?
    private var framingNeeded = false
    private var previousSize = NSSize.zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        map.delegate = self
        map.showsZoomControls = false
        map.showsCompass = false
        map.showsScale = false
        map.showsTraffic = false
        map.showsPitchControl = false
        map.appearance = NSAppearance(named: .darkAqua)
        addSubview(map)
        windowLook.isEnabled = false
        offline.isHidden = true
        offline.onZoom = { [weak self] factor, precise in self?.zoom(by: factor, direct: precise) }
        offline.onZoomEnd = { [weak self] in self?.finishGesture() }
        addSubview(offline)
        artwork.chart = self
        addSubview(artwork)
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status != .unsatisfied
            DispatchQueue.main.async {
                guard let self else { return }
                self.networkAvailable = connected
                if !connected { self.showOffline(true) }
                else if self.isOffline { self.showOffline(false); self.fitRoute() }
            }
        }
        self.monitor = monitor
        monitor.start(queue: DispatchQueue(label: "LockedInFlight.MapNetwork"))
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeZoomEvents()
        if window == nil { cancelZoom() }
        updateFrameLink()
        guard window != nil else { return }
        zoomEvents = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .leftMouseDown, .rotate, .smartMagnify]) { [weak self] event in
            self?.handleZoomEvent(event) == true ? nil : event
        }
        framingNeeded = true
        needsLayout = true
        // SwiftUI may attach the native view before its final proposed size arrives.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.layoutSubtreeIfNeeded()
            self.fitRoute()
            self.refreshPins()
        }
    }

    override func layout() {
        super.layout()
        map.frame = bounds
        offline.frame = bounds
        artwork.frame = bounds
        guard bounds.width > 30, bounds.height > 30 else { return }
        if framingNeeded || (previousSize == .zero && plan != nil) {
            framingNeeded = false
            fitRoute()
        } else if isFollowing && previousSize != bounds.size {
            updateFollow(force: true)
        }
        previousSize = bounds.size
    }

    func stop() {
        monitor?.cancel()
        pendingOfflineFallback?.cancel()
        pendingOfflineFallback = nil
        pendingPinRefresh?.cancel()
        handoff?.cancel()
        frameLink?.invalidate()
        frameLink = nil
        removeZoomEvents()
        cancelZoom()
        if let control = plan?.zoomControl, control.chart === self {
            control.chart = nil
            control.refreshWindowViewAvailability()
        }
        plan = nil
        map.delegate = nil
    }

    private func removeZoomEvents() {
        if let zoomEvents { NSEvent.removeMonitor(zoomEvents) }
        zoomEvents = nil
    }

    private var isFollowing: Bool {
        guard let plan else { return false }
        return plan.followPlane && plan.progress != nil && plan.mode != .globe
    }

    fileprivate var supportsWindowView: Bool { isFollowing && !isOffline }

    private func handleZoomEvent(_ event: NSEvent) -> Bool {
        guard !isOffline, let window, event.window === window, let content = window.contentView else { return false }
        let location = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let target = content.hitTest(location), target === map || target.isDescendant(of: map) else { return false }
        if windowLook.handleHorizontalScroll(event) { return true }
        // Consume scale input once. Let MapKit handle two-finger panning itself.
        if !isFollowing {
            if event.type == .magnify {
                cancelZoom()
                updateFrameLink()
                map.magnify(with: event)
                return true
            }
            if event.type == .scrollWheel && !event.hasPreciseScrollingDeltas {
                let point = map.convert(event.locationInWindow, from: nil)
                let coordinate = map.convert(point, toCoordinateFrom: map)
                zoom(by: exp(min(3, max(-3, Double(event.scrollingDeltaY) * 0.055))), direct: false,
                     anchor: (coordinate, point))
                return true
            }
            cancelZoom()
            updateFrameLink()
            return false
        }
        guard event.type == .magnify || event.type == .scrollWheel else { return false }
        if event.type == .scrollWheel && !event.momentumPhase.isEmpty { return true }
        if event.phase.contains(.cancelled) {
            finishGesture()
            return true
        }
        let factor: Double
        if event.type == .magnify {
            factor = max(0.01, 1 + event.magnification)
        } else {
            let sensitivity = event.hasPreciseScrollingDeltas ? 0.009 : 0.055
            factor = exp(min(3, max(-3, event.scrollingDeltaY * sensitivity)))
        }
        zoom(by: factor, direct: event.type == .magnify || event.hasPreciseScrollingDeltas)
        if event.phase.contains(.ended) { finishGesture() }
        return true
    }

    private var currentZoomDistance: Double {
        if isOffline { return 1 / offline.zoom }
        // A pitched camera looks ahead. Its slant range is independent of the chosen zoom.
        if isFollowing, let followDistance { return followDistance }
        return map.camera.centerCoordinateDistance
    }

    private func clampedDistance(_ value: Double) -> Double {
        let range = isOffline ? (1.0 / 6 ... 1.0 / 0.55) : (80.0 ... 40_000_000)
        return min(range.upperBound, max(range.lowerBound, value))
    }

    private func cancelZoom() {
        heldZoom = nil
        zoomMotion = nil
        pendingGestureDistance = nil
    }

    fileprivate func beginZoom(_ direction: Int) {
        guard direction != 0, window != nil, currentZoomDistance > 0 else { return }
        cancelZoom()
        heldZoom = (direction > 0 ? 1 : -1, CACurrentMediaTime(), currentZoomDistance)
        updateFrameLink()
    }

    private func heldDistance(at time: TimeInterval) -> Double? {
        guard let held = heldZoom else { return nil }
        let travel = 1.4 * min(20, max(0, time - held.start))
        return clampedDistance(held.distance * exp(-held.direction * travel))
    }

    fileprivate func endZoom() {
        guard let distance = heldDistance(at: CACurrentMediaTime()) else { return }
        heldZoom = nil
        applyZoom(distance)
        updateFrameLink()
    }

    fileprivate func nudgeZoom(_ direction: Int) {
        guard direction != 0 else { return }
        zoom(by: exp(direction > 0 ? 0.06 : -0.06), direct: false)
    }

    fileprivate func zoomToWindow() {
        guard supportsWindowView, currentZoomDistance > 0 else { return }
        cancelZoom()
        zoom(by: currentZoomDistance / clampedDistance(0), direct: false)
    }

    private var initialFollowDistance: Double {
        max(2600, min(10500, 7600 * Double(bounds.height / max(250, bounds.width))))
    }

    fileprivate func zoomToAircraft() {
        guard supportsWindowView else { return }
        cancelZoom()
        zoom(by: currentZoomDistance / initialFollowDistance, direct: false)
        updateFrameLink()
    }

    private func finishGesture() {
        if let distance = pendingGestureDistance {
            pendingGestureDistance = nil
            applyZoom(distance)
        }
        updateFrameLink()
    }

    private func zoom(by factor: Double, direct: Bool, anchor: (CLLocationCoordinate2D, CGPoint)? = nil) {
        guard factor > 0, factor.isFinite, factor != 1 else { return }
        let current = currentZoomDistance
        guard current > 0 else { return }
        heldZoom = nil
        if direct {
            zoomMotion = nil
            pendingGestureDistance = clampedDistance((pendingGestureDistance ?? current) / factor)
        } else {
            pendingGestureDistance = nil
            let now = CACurrentMediaTime()
            var motion = zoomMotion ?? ZoomMotion(distance: current, destination: current, lastFrame: now)
            if (factor > 1 && motion.destination > current) || (factor < 1 && motion.destination < current) {
                motion.distance = current
                motion.destination = current
            }
            motion.destination = clampedDistance(motion.destination / factor)
            motion.anchor = anchor
            zoomMotion = motion
        }
        updateFrameLink()
    }

    func configure(_ current: FlightMap) {
        let old = plan
        let routeChanged = old?.origin.code != current.origin.code || old?.destination.code != current.destination.code
        let styleChanged = old?.mode != current.mode
        let flightChanged = (old?.progress == nil) != (current.progress == nil)
        let cameraChanged = old?.followPlane != current.followPlane || old?.resetID != current.resetID
        if old?.zoomControl !== current.zoomControl, old?.zoomControl?.chart === self {
            old?.zoomControl?.chart = nil
            old?.zoomControl?.refreshWindowViewAvailability()
            cancelZoom()
        }
        current.zoomControl?.chart = self
        plan = current
        current.zoomControl?.refreshWindowViewAvailability()
        let enteringWindow = (zoomMotion?.destination ?? .infinity) < 1400
        let leaveWindow = !isFollowing || routeChanged || flightChanged || styleChanged
        if leaveWindow && (windowViewBlend > 0 || enteringWindow) {
            cancelZoom()
            followDistance = nil
            setWindowViewBlend(0)
        }
        if map.additionalSafeAreaInsets.bottom != current.hudInset || map.additionalSafeAreaInsets.left != current.hudLeadingInset {
            map.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: current.hudLeadingInset, bottom: current.hudInset, right: 0)
        }
        if routeChanged {
            route = AirRouteGeometry(from: current.origin, to: current.destination)
        }
        if current.motion == nil || current.paused || old?.paused != current.paused || flightChanged || routeChanged {
            let sample = current.motion?.sample(at: CACurrentMediaTime())
            fraction = sample?.fraction ?? current.progress ?? 0
            flightAltitude = sample?.altitude ?? 0
        }
        applyMapStyle()
        let freeCamera = !isFollowing
        if old == nil || map.isZoomEnabled != freeCamera {
            map.isScrollEnabled = freeCamera
            map.isRotateEnabled = freeCamera
            map.isPitchEnabled = freeCamera
            map.isZoomEnabled = freeCamera
        }
        let visibilityChanged = old?.hideDestination != current.hideDestination
        offline.configure(current, route: route, recenter: routeChanged || cameraChanged || styleChanged || visibilityChanged)
        if styleChanged || routeChanged || cameraChanged || flightChanged || visibilityChanged {
            cancelZoom()
            lastFollowPoint = nil
            unwrappedCourse = nil
            let showOverview = old != nil && current.progress != nil && !current.followPlane
            fitRoute(animated: showOverview && (styleChanged || old?.resetID != current.resetID))
            for pin in pins.values { map.removeAnnotation(pin) }
            pins.removeAll()
            refreshPins()
        } else if old?.airports.count != current.airports.count {
            refreshPins()
        }
        // Snap to the exact time of pause once. Later zooms can then keep the same center.
        let lookChanged = old?.windowSeatSide != current.windowSeatSide || old?.windowPan != current.windowPan
        if lookChanged && windowViewBlend > 0 {
            updateFollow(force: true)
        } else if current.paused {
            updateFollow(force: old?.paused != current.paused)
        }
        updateFrameLink()
        refreshArtwork()
    }

    private func applyMapStyle() {
        guard let plan else { return }
        // Apple’s unlabelled imagery preserves the real terrain while keeping airport names
        // off the map on a surprise flight. Window view uses the same photographic terrain.
        let style: MapDisplayMode = showingWindowImagery || plan.hideDestination ? .globe : plan.mode
        guard style != installedStyle else { return }
        installedStyle = style
        windowPitchBands.removeAll()
        switch style {
        case .globe: map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
        case .satellite: map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .realistic)
        case .standard:
            let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .default)
            config.pointOfInterestFilter = .includingAll
            map.preferredConfiguration = config
        }
    }

    private func showOffline(_ visible: Bool) {
        pendingOfflineFallback?.cancel()
        pendingOfflineFallback = nil
        guard visible != isOffline else { return }
        cancelZoom()
        isOffline = visible
        plan?.zoomControl?.refreshWindowViewAvailability()
        offline.isHidden = !visible
        if visible { setWindowViewBlend(0) }
        else if isFollowing { updateFollow(force: true) }
        refreshArtwork()
        offline.needsDisplay = true
    }

    private func fitRoute(animated: Bool = false) {
        guard let plan, let route else { return }
        guard bounds.width > 30, bounds.height > 30 else { framingNeeded = true; return }
        if plan.progress != nil && plan.followPlane && plan.mode != .globe {
            updateFollow(force: true)
        } else if plan.mode == .globe {
            let mid = route.point(at: plan.hideDestination ? fraction / 2 : 0.5)
            // Leave the entire limb inside the shortest dimension in both window orientations.
            let portraitCompensation = max(1, bounds.height / bounds.width)
            let altitude = 33_000_000.0 * Double(portraitCompensation)
            map.setCamera(MKMapCamera(lookingAtCenter: mid, fromDistance: altitude, pitch: 0, heading: 0), animated: animated)
        } else {
            // Unwrap x at the date line before calculating the overview bounds.
            let world = MKMapRect.world.size.width
            var previous = MKMapPoint(plan.origin.coordinate).x
            var rect = MKMapRect.null
            let visibleRoute = plan.hideDestination ? route.points(from: 0, through: fraction) : route.overview
            for c in visibleRoute {
                var p = MKMapPoint(c)
                p.x += ((previous - p.x) / world).rounded() * world
                previous = p.x
                rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
            }
            if !rect.isNull {
                if map.camera.pitch > 0 {
                    let level = map.camera.copy() as! MKMapCamera
                    level.pitch = 0
                    level.heading = 0
                    map.setCamera(level, animated: false)
                }
                map.setVisibleMapRect(rect, edgePadding: NSEdgeInsets(top: 75, left: 68, bottom: 66, right: 68), animated: animated)
            }
        }
        refreshArtwork()
    }

    private func cameraHeading(for course: Double, distance: Double, latitude: Double) -> Double {
        // MapKit releases rotation at continental map scales. Ease toward north before
        // that limit, taking latitude and the actual size of this map into account.
        let cosine = max(0.01, cos(latitude * .pi / 180))
        let equatorialScale = distance * (2 * tan(Double.pi / 12)) / (max(1, bounds.height) * cosine)
        let t = max(0, min(1, log(equatorialScale / 140) / log(950.0 / 140)))
        let previous = (t > 0 && t < 1) ? (unwrappedCourse ?? 0) : 0
        let continuous = course + 360 * ((previous - course) / 360).rounded()
        unwrappedCourse = continuous
        let trackWeight = 1 - t * t * (3 - 2 * t)
        let heading = (continuous * trackWeight).truncatingRemainder(dividingBy: 360)
        return heading < 0 ? heading + 360 : heading
    }

    private func setWindowViewBlend(_ value: Double) {
        windowLook.isEnabled = value > 0 && plan?.onWindowPan != nil
        let imagery = showingWindowImagery ? value > 0.30 : value >= 0.90
        if imagery != showingWindowImagery {
            showingWindowImagery = imagery
            applyMapStyle()
        }
        guard windowViewBlend != value else { return }
        windowViewBlend = value
        artwork.alphaValue = 1 - value
        for pin in pins.values { map.view(for: pin)?.alphaValue = 1 - value }
        guard !windowViewUpdateQueued, plan?.onWindowViewChange != nil else { return }
        windowViewUpdateQueued = true
        // configure() may run during a SwiftUI layout pass. Publish only the latest frame.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.windowViewUpdateQueued = false
            self.plan?.onWindowViewChange?(self.windowViewBlend)
        }
    }

    private func smoothStep(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    private func windowPitchLimit(above coordinate: CLLocationCoordinate2D, eyeHeight: Double, heading: Double) -> Double {
        // MapKit caps pitch according to the ground scale of the map. Read the live renderer's
        // limits once per map style, before committing the final frame. The samples cover local
        // terrain through the regional scales reached at cruise altitude.
        let metersPerScaleUnit = max(1, bounds.height * cos(coordinate.latitude * .pi / 180))
        if windowPitchBands.isEmpty {
            windowPitchBands = [0.5, 2, 4, 12, 96].map { scale in
                let probe = MKMapCamera(lookingAtCenter: coordinate, fromDistance: scale * metersPerScaleUnit,
                                        pitch: 84, heading: heading)
                map.setCamera(probe, animated: false)
                return (scale, min(84, max(0, map.camera.pitch)))
            }
        }
        // For eye height h and pitch p, the native slant distance is h / cos(p).
        // This continuous bound approaches each reported ceiling without a sudden
        // pitch drop when a climbing aircraft crosses into the next scale band.
        let heightScale = eyeHeight / metersPerScaleUnit
        var limit = windowPitchBands.last?.tilt ?? 0
        for band in windowPitchBands.dropLast() where heightScale < band.slantScale {
            let heightLimitedTilt = acos(heightScale / band.slantScale) * 180 / .pi
            limit = max(limit, min(band.tilt, heightLimitedTilt))
        }
        return limit
    }

    private func windowCamera(above coordinate: CLLocationCoordinate2D, eyeHeight: Double,
                               pitch: Double, course: Double) -> MKMapCamera {
        let radians = pitch * .pi / 180
        let target = AirRouteGeometry.move(coordinate, bearing: course, km: eyeHeight * tan(radians) / 1000)
        return MKMapCamera(lookingAtCenter: target, fromDistance: eyeHeight / cos(radians),
                           pitch: pitch, heading: course)
    }

    private func updateFollow(force: Bool) {
        guard !isOffline, let plan, plan.progress != nil, plan.followPlane, plan.mode != .globe, let route else { return }
        let p = fraction
        let coordinate = route.point(at: p)
        // The initial framing shows roughly 7 km. Subsequent tracking retains the user's scale.
        let distance = followDistance ?? initialFollowDistance
        let blend = smoothStep(log(1400 / distance) / log(1400.0 / 300))
        let pan = plan.windowPan.isFinite ? min(WindowSeatSide.panLimit, max(-WindowSeatSide.panLimit, plan.windowPan)) : 0
        let viewBearing = route.heading(at: p) + blend * (plan.windowSeatSide.bearingOffset + pan)
        let heading = cameraHeading(for: viewBearing, distance: distance, latitude: coordinate.latitude)
        setWindowViewBlend(blend)
        if blend > 0 {
            // Place the eye over the aircraft, with clearance for Apple's near clipping
            // plane on the runway. Its line of sight points through the selected window.
            let eyeHeight = exp(log(distance) * (1 - blend) + log(max(45, flightAltitude)) * blend)
            let maxPitch = windowPitchLimit(above: coordinate, eyeHeight: eyeHeight, heading: heading)
            let depth = smoothStep(log(300 / distance) / log(300.0 / 80))
            let pitch = blend * maxPitch * (0.90 + 0.10 * depth)
            if !force, let last = lastFollowPoint, last.latitude == coordinate.latitude,
               last.longitude == coordinate.longitude { return }
            let camera = windowCamera(above: coordinate, eyeHeight: eyeHeight, pitch: pitch, course: heading)
            map.setCamera(camera, animated: false)
            let acceptedPitch = map.camera.pitch
            if acceptedPitch + 0.1 < pitch {
                // Real terrain, viewport and latitude can further constrain the native camera.
                // Recalculate the look-ahead so its eye stays over the aircraft.
                map.setCamera(windowCamera(above: coordinate, eyeHeight: eyeHeight,
                                            pitch: acceptedPitch, course: heading), animated: false)
            }
            lastFollowPoint = coordinate
            lastFollowHeading = heading
            return
        }
        let turn = abs((heading - lastFollowHeading + 540).truncatingRemainder(dividingBy: 360) - 180)
        if !force, let last = lastFollowPoint, turn < 0.012 {
            guard last.latitude != coordinate.latitude || last.longitude != coordinate.longitude else { return }
            map.centerCoordinate = coordinate
        } else {
            let camera = MKMapCamera(lookingAtCenter: coordinate, fromDistance: distance, pitch: 0, heading: heading)
            map.setCamera(camera, animated: false)
            lastFollowHeading = heading
        }
        lastFollowPoint = coordinate
    }

    private var isZooming: Bool { heldZoom != nil || zoomMotion != nil || pendingGestureDistance != nil }

    private func updateFrameLink() {
        let flying = plan?.progress != nil && plan?.paused == false
        guard window != nil && (flying || isZooming) else {
            frameLink?.invalidate()
            frameLink = nil
            return
        }
        guard frameLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(renderFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        frameLink = link
    }

    @objc private func renderFrame(_ link: CADisplayLink) {
        let time = link.targetTimestamp
        if let clock = plan?.motion {
            let sample = clock.sample(at: time)
            fraction = sample.fraction
            flightAltitude = sample.altitude
        }
        let zooming = isZooming
        if let distance = heldDistance(at: CACurrentMediaTime()) {
            applyZoom(distance)
        } else if let distance = pendingGestureDistance {
            pendingGestureDistance = nil
            applyZoom(distance)
        } else if var motion = zoomMotion {
            let finished = motion.advance(to: time)
            zoomMotion = finished ? nil : motion
            applyZoom(motion.distance, anchor: motion.anchor)
        } else {
            updateFollow(force: false)
        }
        if isOffline { offline.fraction = fraction }
        else { refreshArtwork() }
        if zooming && !isZooming { updateFrameLink() }
    }

    private func applyZoom(_ distance: Double, anchor: (coordinate: CLLocationCoordinate2D, point: CGPoint)? = nil) {
        if isOffline {
            offline.applyZoom(1 / (offline.zoom * distance))
        } else if isFollowing {
            followDistance = distance
            updateFollow(force: true)
            if windowViewBlend == 0 { followDistance = map.camera.centerCoordinateDistance }
        } else if let anchor {
            map.setDistance(distance, keeping: anchor.coordinate, at: anchor.point)
        } else {
            let camera = map.camera
            map.setCamera(MKMapCamera(lookingAtCenter: camera.centerCoordinate, fromDistance: distance,
                                      pitch: camera.pitch, heading: camera.heading), animated: false)
        }
    }

    private func refreshArtwork() {
        guard !updatingArtwork, let plan, let route else { return }
        updatingArtwork = true
        defer { updatingArtwork = false }
        let enabled = !isOffline && windowViewBlend == 0 && (!isFollowing || map.camera.centerCoordinateDistance >= 180_000)
        let enteringNative = enabled && !nativeTrack.installed
        nativeTrack.update(map: map, view: artwork, route: route, plan: plan, fraction: fraction, enabled: enabled)
        if enteringNative && isFollowing && !artwork.isHidden {
            // Keep the coincident close route visible while MapKit prepares its first overlay frame.
            let release = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.handoff = nil
                self.refreshArtwork()
            }
            handoff?.cancel()
            handoff = release
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: release)
        } else if !enabled || !isFollowing {
            handoff?.cancel()
            handoff = nil
        }
        let nativeRoute = enabled && handoff == nil
        artwork.isHidden = isOffline || windowViewBlend == 1 || (nativeRoute && plan.progress == nil)
        if !artwork.isHidden { artwork.update(nativeRoute: nativeRoute, jet: nativeTrack.jet) }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        nativeTrack.renderer(for: overlay)
    }

    fileprivate func isVisibleHemisphere(_ c: CLLocationCoordinate2D) -> Bool {
        let distance = map.camera.centerCoordinateDistance
        guard plan?.mode != .standard, distance > 4_000_000 else { return true }
        return simd_dot(globeVector(c), globeVector(map.centerCoordinate)) > 6_371_000 / (6_371_000 + distance) - 0.015
    }

    private func refreshPins() {
        guard let plan, bounds.width > 30, bounds.height > 30 else { return }
        let destinationsOnLeft = plan.destination.longitude - plan.origin.longitude
        let destLeft = (destinationsOnLeft + 540).truncatingRemainder(dividingBy: 360) < 180
        var wanted = [String: AirportMark]()
        let flying = plan.progress != nil
        var occupied = Set<Int>()
        for (airport, role, labelLeft) in [(plan.origin, 1, !destLeft), (plan.destination, 2, destLeft)] {
            if plan.hideDestination && role == 2 { continue }
            let runway = flying ? route?.point(at: role == 1 ? 0 : 1) : nil
            wanted[airport.code] = pins[airport.code] ?? AirportMark(airport, role: role, labelOnLeft: labelLeft, coordinate: runway)
        }
        if !flying {
            // One airport per screen cell at each zoom level. Database order prioritizes hubs.
            let viewport = map.visibleMapRect
            let world = MKMapRect.world.size.width
            let size: CGFloat = map.camera.centerCoordinateDistance > 6_000_000 ? 45 : 56
            let shifted = MKMapRect(x: viewport.origin.x.truncatingRemainder(dividingBy: world), y: viewport.minY, width: viewport.width, height: viewport.height)
            for a in plan.airports where wanted[a.code] == nil {
                if plan.hideDestination && a.code == plan.destination.code { continue }
                let coord = a.coordinate
                let mp = MKMapPoint(coord)
                if !shifted.contains(mp) && !shifted.contains(MKMapPoint(x: mp.x - world, y: mp.y)) && !shifted.contains(MKMapPoint(x: mp.x + world, y: mp.y)) { continue }
                guard isVisibleHemisphere(coord) else { continue }
                let pt = map.convert(coord, toPointTo: map)
                guard bounds.contains(pt) else { continue }
                let key = Int(pt.x / size) + Int(pt.y / size) * 10000
                guard occupied.insert(key).inserted else { continue }
                wanted[a.code] = pins[a.code] ?? AirportMark(a, role: 0)
            }
        }
        let removed = pins.filter { wanted[$0.key] == nil }.map(\.value)
        let added = wanted.filter { pins[$0.key] == nil }.map(\.value)
        if !removed.isEmpty { map.removeAnnotations(removed) }
        if !added.isEmpty { map.addAnnotations(added) }
        pins = wanted
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if let view = nativeTrack.annotationView(for: annotation, map: mapView) { return view }
        guard let mark = annotation as? AirportMark else { return nil }
        let key = mark.role == 0 ? "field" : "endpoint"
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: key) ?? MKAnnotationView(annotation: annotation, reuseIdentifier: key)
        v.annotation = mark
        v.alphaValue = 1 - windowViewBlend
        v.canShowCallout = false
        v.displayPriority = mark.role == 0 ? .defaultLow : .required
        v.zPriority = mark.role == 0 ? .min : .defaultUnselected
        let endpoint = mark.role == 1 ? "Departure · " : mark.role == 2 ? "Destination · " : ""
        v.toolTip = endpoint + mark.airport.displayCity + " · " + mark.airport.code
        v.setAccessibilityLabel(v.toolTip)
        v.image = markerImage(mark)
        let sign: CGFloat = mark.labelOnLeft ? -1 : 1
        v.centerOffset = mark.role == 0 ? .zero : CGPoint(x: sign * (v.image!.size.width * 0.5 - 7), y: 0)
        return v
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let mark = view.annotation as? AirportMark else { return }
        mapView.deselectAnnotation(mark, animated: false)
        plan?.onAirport(mark.airport)
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        refreshArtwork()
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        refreshArtwork()
        guard plan?.progress == nil else { return }
        pendingPinRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshPins() }
        pendingPinRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func mapViewDidFailLoadingMap(_ mapView: MKMapView, withError error: Error) {
        let e = error as NSError
        guard e.code != NSURLErrorCancelled, e.code != NSUserCancelledError,
              networkAvailable, !isOffline, pendingOfflineFallback == nil else { return }
        // During a rapid camera or imagery change, a tile request can fail just before
        // its replacement renders. Keep the viewer and its zoom animation alive while
        // MapKit recovers. A lost network path still activates the offline globe immediately.
        let work = DispatchWorkItem { [weak self] in
            self?.pendingOfflineFallback = nil
            self?.showOffline(true)
        }
        pendingOfflineFallback = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    func mapViewDidFinishRenderingMap(_ mapView: MKMapView, fullyRendered: Bool) {
        if fullyRendered && networkAvailable { showOffline(false) }
        refreshArtwork()
    }
}

private func markerImage(_ mark: AirportMark) -> NSImage {
    if mark.role == 0 {
        return NSImage(size: NSSize(width: 17, height: 17), flipped: false) { _ in
            NSColor.black.withAlphaComponent(0.54).setFill()
            NSBezierPath(ovalIn: NSRect(x: 5, y: 5, width: 7, height: 7)).fill()
            NSColor.white.withAlphaComponent(0.83).setFill()
            NSBezierPath(ovalIn: NSRect(x: 6.7, y: 6.7, width: 3.6, height: 3.6)).fill()
            return true
        }
    }
    let w: CGFloat = 58
    return NSImage(size: NSSize(width: w, height: 24), flipped: false) { _ in
        let dotX: CGFloat = mark.labelOnLeft ? w - 7 : 7
        let plateX: CGFloat = mark.labelOnLeft ? 1 : 19
        NSColor.black.withAlphaComponent(0.69).setFill()
        NSBezierPath(roundedRect: CGRect(x: plateX, y: 3, width: 38, height: 18), xRadius: 5, yRadius: 5).fill()
        if let ctx = NSGraphicsContext.current?.cgContext {
            drawAirportEndpoint(in: ctx, at: CGPoint(x: dotX, y: 12), diameter: 10, isDeparture: mark.role == 1)
        }
        let text = NSAttributedString(string: mark.airport.code, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white])
        text.draw(at: CGPoint(x: plateX + (38 - text.size().width) / 2, y: 5.6))
        return true
    }
}

private struct ScreenJet {
    let point: CGPoint
    let angle: CGFloat
    let metersPerPoint: Double
    var wakeMeters: Double = 0

    var drawingBounds: CGRect {
        let radius = 32 + min(165, wakeMeters / max(0.1, metersPerPoint))
        return CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
    }
}

private final class FlightArtwork: NSView {
    weak var chart: FlightChart?
    private var nativeRoute = false
    private var nativeJet: ScreenJet?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool {
        guard nativeRoute, let jet = nativeJet else { return false }
        return !isHidden && bounds.contains(jet.point)
    }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { "Aircraft" }
    override func accessibilityFrame() -> NSRect {
        guard let jet = nativeJet, let window else { return super.accessibilityFrame() }
        let rect = CGRect(x: jet.point.x - 16, y: jet.point.y - 16, width: 32, height: 32)
        return window.convertToScreen(convert(rect, to: nil))
    }

    func update(nativeRoute: Bool, jet: ScreenJet?) {
        if nativeRoute && self.nativeRoute {
            if let old = nativeJet { setNeedsDisplay(old.drawingBounds) }
            if let jet { setNeedsDisplay(jet.drawingBounds) }
        } else {
            needsDisplay = true
        }
        self.nativeRoute = nativeRoute
        nativeJet = jet
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let chart, let route = chart.route,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        if nativeRoute {
            if let jet = nativeJet, dirtyRect.intersects(jet.drawingBounds) {
                drawJet(ctx, at: jet.point, angle: jet.angle, metersPerPoint: jet.metersPerPoint, wakeMeters: jet.wakeMeters)
            }
            return
        }
        let projection = FlightProjection(map: chart.map, view: self)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let fraction = chart.fraction
        let coordinate = route.point(at: fraction)
        let jet = projection.symbol(at: coordinate, bearing: route.heading(at: fraction))
        let metersPerPoint = jet?.metersPerPoint ?? projection.nominalMetersPerPoint
        let hidesDestination = chart.plan?.hideDestination == true
        let overview = max(hidesDestination ? 0.5 : 0, flightOverviewWeight(metersPerPoint: metersPerPoint))
        // At street scale only a small part of a long-haul route can reach the viewport.
        let reachKm = 2 * metersPerPoint * hypot(bounds.width, bounds.height) / 1000
        let reach = min(1, max(1, reachKm) / max(0.001, route.distanceKm))
        if overview > 0.001, fraction > 0 {
            let flown = projection.path(route.points(from: max(0, fraction - reach), through: fraction))
            stroke(flown, in: ctx, color: flownTrackColor.withAlphaComponent(0.95 * overview),
                   width: 1.8, outline: 0.40 * overview, dash: flownTrackDash)
        }
        // The two geographic paths meet at precisely the point used below for the jet.
        if !hidesDestination {
            let ahead = projection.path(route.points(from: fraction, through: min(1, fraction + reach)))
            stroke(ahead, in: ctx, color: .white.withAlphaComponent(0.53 + 0.32 * overview),
                   width: 1.1 + 0.7 * overview, outline: 0.45 * overview)
        }

        if let jet, bounds.insetBy(dx: -30, dy: -30).contains(jet.point) {
            drawJet(ctx, at: jet.point, angle: jet.angle, metersPerPoint: jet.metersPerPoint,
                    wakeMeters: min(1700, fraction * route.distanceKm * 1000))
        }
    }

    private func stroke(_ path: CGPath, in ctx: CGContext, color: NSColor, width: CGFloat,
                        outline: CGFloat, dash: [CGFloat] = []) {
        if outline > 0.001 {
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(outline).cgColor)
            ctx.setLineWidth(width + 1.7)
            ctx.strokePath()
        }
        ctx.addPath(path)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineDash(phase: 0, lengths: dash)
        ctx.setLineWidth(width)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }
}

/// Project the local follow view and the aircraft on flat regional maps with subpixel precision.
private struct FlightProjection {
    let map: MKMapView
    let view: NSView
    let nominalMetersPerPoint: Double
    private let viewport: CGRect

    init(map: MKMapView, view: NSView) {
        self.map = map
        self.view = view
        viewport = view.bounds.insetBy(dx: -3, dy: -3)
        nominalMetersPerPoint = max(0.1, map.camera.centerCoordinateDistance / max(1, view.bounds.height))
    }

    private func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint? {
        let point = map.convert(coordinate, toPointTo: view)
        // MapKit can return a sentinel point outside its projectable surface.
        guard abs(point.x) < 1e12, abs(point.y) < 1e12 else { return nil }
        return point
    }

    func symbol(at coordinate: CLLocationCoordinate2D, bearing: Double) -> ScreenJet? {
        guard let point = project(coordinate) else { return nil }
        let meters = min(2000, max(10, 2 * nominalMetersPerPoint))
        let front = project(AirRouteGeometry.move(coordinate, bearing: bearing, km: meters / 1000))
        let back = project(AirRouteGeometry.move(coordinate, bearing: bearing + 180, km: meters / 1000))
        // Prefer the local tangent if a probe falls on the other side of the map seam.
        let forward = front.map { CGVector(dx: $0.x - point.x, dy: $0.y - point.y) }
        let backward = back.map { CGVector(dx: point.x - $0.x, dy: point.y - $0.y) }
        let tangent = [forward, backward].compactMap { $0 }.min { hypot($0.dx, $0.dy) < hypot($1.dx, $1.dy) }
        guard let tangent, hypot(tangent.dx, tangent.dy) > 0.000001 else {
            return ScreenJet(point: point, angle: (bearing - map.camera.heading) * .pi / 180, metersPerPoint: nominalMetersPerPoint)
        }
        return ScreenJet(point: point, angle: atan2(tangent.dx, -tangent.dy), metersPerPoint: meters / hypot(tangent.dx, tangent.dy))
    }

    func path(_ coordinates: [CLLocationCoordinate2D]) -> CGPath {
        let path = CGMutablePath()
        guard var previous = coordinates.first else { return path }
        var projected = project(previous)
        for next in coordinates.dropFirst() {
            let end = project(next)
            append(from: previous, projected, to: next, end, depth: 0, into: path)
            previous = next
            projected = end
        }
        return path
    }

    private func append(from a: CLLocationCoordinate2D, _ start: CGPoint?, to b: CLLocationCoordinate2D,
                        _ end: CGPoint?, depth: Int, into path: CGMutablePath) {
        guard start != nil || end != nil else { return }
        if let start, let end {
            if max(start.x, end.x) < viewport.minX || min(start.x, end.x) > viewport.maxX ||
                max(start.y, end.y) < viewport.minY || min(start.y, end.y) > viewport.maxY { return }
            if hypot(end.x - start.x, end.y - start.y) < 48 {
                if path.isEmpty || path.currentPoint != start { path.move(to: start) }
                path.addLine(to: end)
                return
            }
        }
        guard depth < 14 else { return }
        // A real long segment may span the entire window. Its projected geographic midpoint
        // distinguishes it from a discontinuous jump across MapKit's world-wrap seam.
        let midCoordinate = AirRouteGeometry.between(a, b, 0.5)
        let mid = project(midCoordinate)
        if let start, let end, let mid,
           hypot(mid.x - (start.x + end.x) / 2, mid.y - (start.y + end.y) / 2) < 0.5 {
            if path.isEmpty || path.currentPoint != start { path.move(to: start) }
            path.addLine(to: end)
            return
        }
        append(from: a, start, to: midCoordinate, mid, depth: depth + 1, into: path)
        append(from: midCoordinate, mid, to: b, end, depth: depth + 1, into: path)
    }
}

/// Blend from street-level artwork to a readable aviation symbol over a logarithmic zoom range.
private func flightOverviewWeight(metersPerPoint: Double) -> Double {
    let amount = min(1, max(0, log(max(1, metersPerPoint) / 14) / log(1000 / 14.0)))
    return amount * amount * (3 - 2 * amount)
}

/// Reuse the same artwork at every heading. The three-pixel-per-point cache also
/// covers rotated Retina views; the two plumes grow together during departure.
private enum JetArtwork {
    static let airframeBounds = CGRect(x: -23, y: -26, width: 46, height: 50)
    static let wakeBounds = CGRect(x: -24, y: 5, width: 48, height: 160)

    private static func image(in bounds: CGRect, draw: (CGContext) -> Void) -> CGImage? {
        let scale: CGFloat = 3
        guard let ctx = CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
        draw(ctx)
        return ctx.makeImage()
    }

    static let wake = image(in: wakeBounds) { ctx in
        for side in [-1.0, 1.0] {
            let length = 158.0
            // Expanding, diffusing engine plumes start at the nacelles and fade into the wake.
            for i in 0..<42 {
                let t = Double(i) / 42, end = Double(i + 1) / 42
                let width = 0.65 + 5.8 * t
                let x = side * (7.2 + 5.4 * t) + sin(t * 5.2) * 1.1 * t
                let nextX = side * (7.2 + 5.4 * end) + sin(end * 5.2) * 1.1 * end
                ctx.setLineCap(.butt)
                for (w, a) in [(width * 2.4, 0.10), (width * 1.4, 0.20), (width * 0.7, 0.58)] {
                    ctx.setStrokeColor(NSColor.white.withAlphaComponent(a * pow(1 - t, 1.3)).cgColor)
                    ctx.setLineWidth(w)
                    ctx.move(to: CGPoint(x: x, y: 5 + length * t))
                    ctx.addLine(to: CGPoint(x: nextX, y: 5 + length * end + 0.15)); ctx.strokePath()
                }
            }
        }
    }

    static let airframe = image(in: airframeBounds) { ctx in
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2.5, color: NSColor.black.withAlphaComponent(0.8).cgColor)
        let jet = CGMutablePath()
        jet.move(to: CGPoint(x: 0, y: -20))
        jet.addQuadCurve(to: CGPoint(x: 2.1, y: -12), control: CGPoint(x: 2.2, y: -18))
        jet.addLine(to: CGPoint(x: 2.2, y: -5))
        jet.addLine(to: CGPoint(x: 16.5, y: 4.8))
        jet.addLine(to: CGPoint(x: 16.8, y: 7.5))
        jet.addLine(to: CGPoint(x: 2.1, y: 3.2))
        jet.addLine(to: CGPoint(x: 1.5, y: 11))
        jet.addLine(to: CGPoint(x: 6.4, y: 15))
        jet.addLine(to: CGPoint(x: 6.5, y: 16.7))
        jet.addLine(to: CGPoint(x: 0.6, y: 15.3))
        jet.addLine(to: CGPoint(x: 0, y: 17.3))
        jet.addLine(to: CGPoint(x: -0.6, y: 15.3))
        jet.addLine(to: CGPoint(x: -6.5, y: 16.7))
        jet.addLine(to: CGPoint(x: -6.4, y: 15))
        jet.addLine(to: CGPoint(x: -1.5, y: 11))
        jet.addLine(to: CGPoint(x: -2.1, y: 3.2))
        jet.addLine(to: CGPoint(x: -16.8, y: 7.5))
        jet.addLine(to: CGPoint(x: -16.5, y: 4.8))
        jet.addLine(to: CGPoint(x: -2.2, y: -5))
        jet.addLine(to: CGPoint(x: -2.1, y: -12))
        jet.addQuadCurve(to: CGPoint(x: 0, y: -20), control: CGPoint(x: -2.2, y: -18))
        jet.closeSubpath()
        ctx.setFillColor(NSColor(white: 0.985, alpha: 1).cgColor); ctx.addPath(jet); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0)
        for x in [-7.2, 7.2] {
            ctx.addPath(CGPath(roundedRect: CGRect(x: x - 1.25, y: -3, width: 2.5, height: 6.8), cornerWidth: 1.2, cornerHeight: 1.2, transform: nil))
            ctx.fillPath()
        }
        ctx.setFillColor(NSColor(white: 0.52, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: -1.25, y: -15.5, width: 2.5, height: 1.6))
    }
}

func drawJet(_ ctx: CGContext, at point: CGPoint, angle: CGFloat, metersPerPoint: Double, wakeMeters: Double) {
    ctx.saveGState()
    ctx.translateBy(x: point.x, y: point.y)
    ctx.rotate(by: angle)
    let scale = 1 - 0.42 * flightOverviewWeight(metersPerPoint: metersPerPoint)
    ctx.scaleBy(x: scale, y: scale)
    ctx.interpolationQuality = .high
    let wakePoints = max(0, wakeMeters) / max(0.001, metersPerPoint)
    let growth = min(1, wakePoints / (JetArtwork.wakeBounds.height * scale))
    if growth > 0.003, let wake = JetArtwork.wake {
        var bounds = JetArtwork.wakeBounds
        bounds.size.height *= growth
        ctx.setAlpha(min(1, growth * 3))
        ctx.draw(wake, in: bounds)
        ctx.setAlpha(1)
    }
    if let airframe = JetArtwork.airframe {
        ctx.draw(airframe, in: JetArtwork.airframeBounds)
    }
    ctx.restoreGState()
}

func globeVector(_ c: CLLocationCoordinate2D) -> SIMD3<Double> {
    let lat = c.latitude * .pi / 180, lon = c.longitude * .pi / 180
    return SIMD3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))
}

/// MapKit's overlays and annotation views follow the rendered surface of its 3-D globe.
/// Its public coordinate conversion can still describe a flat Mercator map at the same zoom.
private final class NativeFlightTrack {
    private final class Anchor: NSObject, MKAnnotation {
        @objc dynamic var coordinate: CLLocationCoordinate2D
        init(_ coordinate: CLLocationCoordinate2D) { self.coordinate = coordinate }
        func move(to point: CLLocationCoordinate2D) {
            if coordinate.latitude != point.latitude || coordinate.longitude != point.longitude { coordinate = point }
        }
    }

    private struct Section {
        let outline: MKPolyline
        let remaining: MKPolyline
        let flown: MKPolyline
        let fractions: [Double]
        var lines: [MKPolyline] { [outline, remaining, flown] }

        init(_ points: [CLLocationCoordinate2D], _ fractions: [Double]) {
            outline = MKPolyline(coordinates: points, count: points.count)
            remaining = MKPolyline(coordinates: points, count: points.count)
            flown = MKPolyline(coordinates: points, count: points.count)
            self.fractions = fractions
        }

        func location(_ f: Double) -> CGFloat {
            if f <= fractions[0] { return 0 }
            if f >= fractions.last! { return 1 }
            var low = 0, high = fractions.count - 1
            while low + 1 < high {
                let middle = (low + high) / 2
                if f < fractions[middle] { high = middle } else { low = middle }
            }
            let t = (f - fractions[low]) / (fractions[high] - fractions[low])
            let start = remaining.location(atPointIndex: low)
            return start + (remaining.location(atPointIndex: high) - start) * t
        }

        static func sections(for route: AirRouteGeometry) -> [Section] {
            guard let first = route.overview.first else { return [] }
            var sections: [Section] = []
            var points = [first], fractions = [0.0]
            for index in route.overview.indices.dropFirst() {
                let a = route.overview[index - 1], b = route.overview[index]
                let start = route.fraction(atVertex: index - 1), end = route.fraction(atVertex: index)
                let steps = max(1, Int(ceil((end - start) * route.distanceKm / 3)))
                for step in 1...steps {
                    let t = Double(step) / Double(steps)
                    let next = AirRouteGeometry.between(a, b, t)
                    let f = start + t * (end - start)
                    let last = points.last!
                    if abs(next.longitude - last.longitude) > 180 {
                        // End each native polyline on its own edge of the Mercator world.
                        var low = 0.0, high = 1.0
                        for _ in 0..<30 {
                            let mid = (low + high) / 2
                            if AirRouteGeometry.between(last, next, mid).longitude.sign == last.longitude.sign { low = mid }
                            else { high = mid }
                        }
                        let cut = (low + high) / 2
                        let latitude = AirRouteGeometry.between(last, next, cut).latitude
                        let edge = last.longitude < 0 ? -179.999999999 : 179.999999999
                        let cutFraction = fractions.last! + cut * (f - fractions.last!)
                        points.append(.init(latitude: latitude, longitude: edge))
                        fractions.append(cutFraction)
                        sections.append(Section(points, fractions))
                        points = [.init(latitude: latitude, longitude: -edge)]
                        fractions = [cutFraction]
                    }
                    points.append(next)
                    fractions.append(f)
                }
            }
            if points.count > 1 { sections.append(Section(points, fractions)) }
            return sections
        }
    }

    private var sections: [Section] = []
    private var key: [String] = []
    private var hidesDestination = false
    private var anchors: [Anchor] = [] // Aircraft visibility and four corners on the rendered surface
    private var fraction = 0.0, overview = 1.0
    private var flying = false
    private var metersPerPoint = 1000.0
    private(set) var jet: ScreenJet?
    var installed: Bool { !key.isEmpty }

    func update(map: MKMapView, view: NSView, route: AirRouteGeometry, plan: FlightMap, fraction: Double, enabled: Bool) {
        let newKey = enabled ? [plan.origin.code, plan.destination.code] : []
        let changed = newKey != key || hidesDestination != plan.hideDestination
        if changed {
            map.removeOverlays(sections.flatMap(\.lines))
            sections = []
            key = newKey
            hidesDestination = plan.hideDestination
        }
        let inFlight = enabled && plan.progress != nil
        let camera = map.camera
        let useSurface = inFlight && (plan.hideDestination || plan.mode != .standard || camera.centerCoordinateDistance > 3_000_000 || camera.pitch > 0)
        if !useSurface && !anchors.isEmpty {
            map.removeAnnotations(anchors)
            anchors = []
        }
        jet = nil
        guard enabled else { return }
        let follow = plan.followPlane && inFlight && plan.mode != .globe
        if inFlight {
            let coordinate = route.point(at: fraction), heading = route.heading(at: fraction)
            let projection = FlightProjection(map: map, view: view)
            if useSurface {
                jet = surfaceJet(map: map, view: view, coordinate: coordinate, bearing: heading)
                // A centered follow camera always sees the aircraft, including the first frame
                // before MapKit supplies its globe projection anchors.
                if jet == nil && follow { jet = projection.symbol(at: coordinate, bearing: heading) }
            } else {
                jet = projection.symbol(at: coordinate, bearing: heading)
            }
            jet?.wakeMeters = follow ? min(1700, fraction * route.distanceKm * 1000) : 0
            metersPerPoint = jet?.metersPerPoint ?? projection.nominalMetersPerPoint
        }
        let weight = follow ? max(hidesDestination ? 0.5 : 0, flightOverviewWeight(metersPerPoint: metersPerPoint)) : 1
        let restyle = changed || flying != inFlight || abs(overview - weight) > 0.003
        let movedMeters = abs(self.fraction - fraction) * route.distanceKm * 1000
        let updateTrim = restyle || (self.fraction != fraction && (plan.paused || fraction == 0 || fraction == 1 ||
                                                                   movedMeters >= 0.15 * metersPerPoint))
        if updateTrim { self.fraction = fraction }
        flying = inFlight
        if restyle { overview = weight }
        if changed {
            sections = Section.sections(for: route)
            let lines = hidesDestination ? sections.map(\.flown) : sections.flatMap(\.lines)
            map.addOverlays(lines, level: .aboveLabels)
        } else if updateTrim {
            for section in sections {
                let location = flying ? section.location(self.fraction) : 0
                for line in (restyle ? section.lines : [section.remaining, section.flown]) {
                    if let renderer = map.renderer(for: line) as? MKPolylineRenderer {
                        style(renderer, for: line, section: section, location: location, updateInk: restyle)
                    }
                }
            }
        }
    }

    /// Interpolate inside a fixed geographic cell. MapKit rounds the screen positions of its
    /// annotation views, so asking one moving annotation for the aircraft position produces
    /// visible pauses and jumps at wide zoom. Adjacent cells share both corners on their edge.
    private func surfaceJet(map: MKMapView, view: NSView, coordinate: CLLocationCoordinate2D, bearing: Double) -> ScreenJet? {
        let estimatedScale = max(0.1, map.camera.centerCoordinateDistance * (2 * tan(Double.pi / 12)) / max(1, view.bounds.height))
        let localScale = MKMetersPerMapPointAtLatitude(coordinate.latitude)
        let world = MKMapRect.world.width
        let side = min(world / 64, pow(2, floor(log2(max(1, estimatedScale * 24 / localScale)))))
        let location = MKMapPoint(coordinate)
        let left = floor(location.x / side) * side, top = floor(location.y / side) * side
        let u = (location.x - left) / side, v = (location.y - top) / side
        let coordinates = [coordinate] + [(0.0, 0.0), (1, 0), (0, 1), (1, 1)].map { dx, dy in
            MKMapPoint(x: (left + dx * side + world).truncatingRemainder(dividingBy: world),
                       y: min(world, max(0, top + dy * side))).coordinate
        }
        if anchors.isEmpty {
            anchors = coordinates.map(Anchor.init)
            map.addAnnotations(anchors)
        } else {
            for (anchor, point) in zip(anchors, coordinates) { anchor.move(to: point) }
        }
        let points = anchors.map { anchor -> CGPoint? in
            guard let marker = map.view(for: anchor), marker.superview != nil, !marker.isHiddenOrHasHiddenAncestor else { return nil }
            return marker.convert(CGPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: view)
        }
        guard let center = points[0] else { return nil }
        let fallback = ScreenJet(point: center, angle: (bearing - map.camera.heading) * .pi / 180, metersPerPoint: estimatedScale)
        guard let nw = points[1], let ne = points[2], let sw = points[3], let se = points[4] else { return fallback }
        func mix(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        let west = mix(nw, sw, v), east = mix(ne, se, v)
        let point = mix(west, east, u)
        // At the horizon or world-wrap seam, corners can project to different surfaces.
        guard hypot(point.x - center.x, point.y - center.y) < 2 else { return fallback }
        let north = mix(nw, ne, u), south = mix(sw, se, u)
        let angle = bearing * .pi / 180
        let dx = sin(angle) * (east.x - west.x) - cos(angle) * (south.x - north.x)
        let dy = sin(angle) * (east.y - west.y) - cos(angle) * (south.y - north.y)
        guard hypot(dx, dy) > 0.01 else { return fallback }
        return ScreenJet(point: point, angle: atan2(dx, -dy), metersPerPoint: side * localScale / hypot(dx, dy))
    }

    func annotationView(for annotation: MKAnnotation, map: MKMapView) -> MKAnnotationView? {
        guard let anchor = annotation as? Anchor else { return nil }
        let key = "flight-projection-anchor"
        let marker = map.dequeueReusableAnnotationView(withIdentifier: key) ?? MKAnnotationView(annotation: anchor, reuseIdentifier: key)
        marker.annotation = anchor
        marker.displayPriority = .required
        marker.collisionMode = .none
        marker.zPriority = .min
        marker.isEnabled = false
        marker.image = NSImage(size: NSSize(width: 1, height: 1))
        return marker
    }

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer {
        guard let line = overlay as? MKPolyline,
              let section = sections.first(where: { $0.outline === line || $0.remaining === line || $0.flown === line })
        else { return MKOverlayRenderer(overlay: overlay) }
        let renderer = MKPolylineRenderer(polyline: line)
        renderer.lineCap = .round
        renderer.lineJoin = .round
        if line === section.flown { renderer.lineDashPattern = flownTrackDash.map { NSNumber(value: Double($0)) } }
        style(renderer, for: line, section: section, location: flying ? section.location(fraction) : 0, updateInk: true)
        return renderer
    }

    private func style(_ renderer: MKPolylineRenderer, for line: MKPolyline, section: Section,
                       location: CGFloat, updateInk: Bool) {
        if line === section.outline {
            renderer.strokeColor = NSColor.black.withAlphaComponent(0.45 * overview)
            renderer.lineWidth = 2.8 + 0.7 * overview
        } else if line === section.remaining {
            if renderer.strokeStart != location { renderer.strokeStart = location }
            let alpha: CGFloat = location < 1 ? 1 : 0
            if renderer.alpha != alpha { renderer.alpha = alpha }
            if updateInk {
                renderer.strokeColor = flying ? .white.withAlphaComponent(0.53 + 0.32 * overview) : .white
                renderer.lineWidth = 1.1 + 0.7 * overview
            }
        } else {
            if renderer.strokeEnd != location { renderer.strokeEnd = location }
            let alpha: CGFloat = location > 0 ? 1 : 0
            if renderer.alpha != alpha { renderer.alpha = alpha }
            if updateInk {
                renderer.strokeColor = flownTrackColor.withAlphaComponent(0.95 * overview)
                renderer.lineWidth = 1.8
            }
        }
    }
}
