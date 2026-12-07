import Foundation
import Combine
import CoreLocation
import QuartzCore

struct Airport: Codable, Identifiable, Hashable {
    let code: String
    let city: String
    let name: String
    let countryCode: String
    let latitude: Double
    let longitude: Double
    var icao: String? = nil
    // Published field elevation, or the mean of the reported runway ends if available (OurAirports).
    var elevationMeters: Double? = nil
    var localCity: String? = nil

    // Older flight records contain the city label that was current at takeoff.
    // Translate known labels for display only. Keep the saved snapshot and coordinates intact.
    var displayCity: String {
        if let renamed = AirportCatalog.cityAliases[code], city == renamed.previous { return renamed.english }
        return city
    }

    var id: String { code }
    var country: String { Self.english.localizedString(forRegionCode: countryCode) ?? countryCode }
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    static let english = Locale(identifier: "en_US")
    private static let earthRadiusKm = 6_371.0088

    func distanceKm(to point: CLLocationCoordinate2D) -> Double {
        let radians = Double.pi / 180
        let a = sin((point.latitude - latitude) * radians / 2)
        let b = sin((point.longitude - longitude) * radians / 2)
        let h = a * a + cos(latitude * radians) * cos(point.latitude * radians) * b * b
        return 2 * Self.earthRadiusKm * asin(sqrt(min(1, max(0, h))))
    }

    static let stuttgart = Airport(code: "STR", city: "Stuttgart", name: "Stuttgart Airport", countryCode: "DE", latitude: 48.689899, longitude: 9.22196, icao: "EDDS", elevationMeters: 388.9)
    static let innsbruck = Airport(code: "INN", city: "Innsbruck", name: "Innsbruck Airport", countryCode: "AT", latitude: 47.260201, longitude: 11.343964, icao: "LOWI", elevationMeters: 581.3)
}

enum AirportCatalog {
    static let cityAliases: [String: (previous: String, english: String)] = Dictionary(
        uniqueKeysWithValues: airports.compactMap { airport in
            airport.localCity.map { (airport.code, (previous: $0, english: airport.city)) }
        }
    )
    static let airports: [Airport] = {
        var file = Bundle.main.url(forResource: "airports", withExtension: "json")
        #if SWIFT_PACKAGE
        if file == nil { file = Bundle.module.url(forResource: "airports", withExtension: "json") }
        #endif
        if let file, let data = try? Data(contentsOf: file),
           let records = try? JSONDecoder().decode([Airport].self, from: data), !records.isEmpty {
            return records
        }
        return [.stuttgart, .innsbruck]
    }()
}

enum FlightPhase: String, Codable {
    case planning, ticket, flying, paused, arrived
}

enum FlightDistanceUnit: String, CaseIterable {
    case kilometers, miles, nauticalMiles

    var symbol: String {
        switch self { case .kilometers: "km"; case .miles: "mi"; case .nauticalMiles: "nmi" }
    }

    var label: String {
        switch self { case .kilometers: "Kilometers"; case .miles: "Miles"; case .nauticalMiles: "Nautical miles" }
    }

    func value(kilometers: Double) -> Double {
        switch self {
        case .kilometers: kilometers
        case .miles: kilometers / 1.609344
        case .nauticalMiles: kilometers / 1.852
        }
    }
}

/// Independent ground-speed simulation. Times are seconds, distances are kilometers.
struct FlightProfile {
    private struct Segment {
        let start: Double
        let duration: Double
        let initialKm: Double
        let startSpeed: Double
        let endSpeed: Double
        let label: String

        func speed(at fraction: Double) -> Double { startSpeed + (endSpeed - startSpeed) * fraction }
        func distance(at fraction: Double) -> Double {
            initialKm + (startSpeed + speed(at: fraction)) / 2 * duration * fraction / 3_600
        }
    }
    let distanceKm: Double
    let duration: TimeInterval
    private let segments: [Segment]
    private let cruiseAltitude: Double

    init(distanceKm: Double) {
        self.distanceKm = max(0, distanceKm)
        // Short sectors use lower cruise speeds and flight levels than long-haul sectors.
        let cruise = min(865, 440 + 0.27 * self.distanceKm, 155 + 8 * self.distanceKm)
        let rotation = min(225.0, cruise * 0.58)
        let approach = min(235.0, cruise * 0.60)
        let climbSeconds = min(19 * 60, 435 + self.distanceKm * 0.21)
        let descentSeconds = min(22 * 60, 536 + self.distanceKm * 0.26)
        let rollSeconds = 55.0
        let landingSeconds = 70.0
        let rampKm = (rollSeconds * rotation + climbSeconds * (rotation + cruise)
                      + descentSeconds * (cruise + approach) + landingSeconds * approach) / 7_200
        let scale = min(1, self.distanceKm * 0.90 / rampKm)
        let cruiseSeconds = max(0, self.distanceKm - rampKm * scale) / cruise * 3_600
        cruiseAltitude = min(11_300, 200 + self.distanceKm * 27)
        let legs = [
            (rollSeconds * scale, 0.0, rotation, "Takeoff roll"),
            (climbSeconds * scale, rotation, cruise, "Climb"),
            (cruiseSeconds, cruise, cruise, "Cruise"),
            (descentSeconds * scale, cruise, approach, "Descent"),
            (landingSeconds * scale, approach, 0.0, "Landing")
        ]
        var built: [Segment] = []
        var time = 0.0
        var km = 0.0
        for (length, from, to, label) in legs {
            let leg = Segment(start: time, duration: length, initialKm: km, startSpeed: from, endSpeed: to, label: label)
            built.append(leg)
            time += length
            km = leg.distance(at: 1)
        }
        segments = built
        duration = time
    }

    func position(at elapsed: TimeInterval) -> (km: Double, speed: Double, altitude: Double, stage: String) {
        guard let segment = segments.first(where: { elapsed < $0.start + $0.duration && $0.duration > 0 }) else {
            return (distanceKm, 0, 0, "Landed")
        }
        let f = min(1, max(0, (elapsed - segment.start) / segment.duration))
        let altitude: Double
        switch segment.label {
        case "Climb": altitude = cruiseAltitude * f
        case "Cruise": altitude = cruiseAltitude
        case "Descent": altitude = cruiseAltitude * (1 - f)
        default: altitude = 0
        }
        return (segment.distance(at: f), segment.speed(at: f), altitude, segment.label)
    }
}

/// Maps a display frame's monotonic timestamp to distance along the flight profile.
struct FlightMotionClock {
    let profile: FlightProfile
    let elapsedAtAnchor: TimeInterval
    let mediaAnchor: TimeInterval?

    func sample(at mediaTime: TimeInterval) -> (fraction: Double, altitude: Double) {
        guard profile.distanceKm > 0 else { return (0, 0) }
        let elapsed = elapsedAtAnchor + (mediaAnchor.map { max(0, mediaTime - $0) } ?? 0)
        let position = profile.position(at: elapsed)
        return (min(1, max(0, position.km / profile.distanceKm)), position.altitude)
    }

    func fraction(at mediaTime: TimeInterval) -> Double {
        sample(at: mediaTime).fraction
    }
}

struct FlightTicket: Identifiable, Codable {
    let id: UUID
    let flightNumber: String
    var gate: String?
    var issuedAt: Date?
}

struct FlightRecord: Identifiable, Codable {
    let id: UUID
    let origin: Airport
    let destination: Airport
    let date: Date
    let minutes: Int
    let seat: String?
    let activity: String?
    var flightNumber: String?
    var distanceKm: Double?
    var departedAt: Date?
    var elapsedSeconds: Int?
    var flownFraction: Double?

    var endedEarly: Bool { (flownFraction ?? 1) < 1 }
}

private struct FlightState: Codable {
    var origin = Airport.stuttgart.code
    var destination = Airport.innsbruck.code
    // Earlier versions stored these two onboarding choices. Keep them on existing flights.
    var seat: String?
    var activity: String?
    var phase = FlightPhase.planning
    var ticket: FlightTicket?
    var destinationBeforeSurprise: String?
    // Persist the timer inputs on every transition. Ticks never write to disk.
    var elapsedBeforeRun: TimeInterval = 0
    var resumedAt: Date?
    var departedAt: Date?
    var history: [FlightRecord] = []
}

final class FlightModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    let airports: [Airport]
    private let byCode: [String: Airport]
    private let defaults: UserDefaults
    private let now: () -> Date
    private let mediaNow: () -> TimeInterval
    private var mediaAnchor: TimeInterval
    private let liveClock: Bool
    private static let storageKey = "flight_state_v1"
    private var ticker: Timer?
    private var locationManager: CLLocationManager?
    private var locationTimeout: Timer?
    private var searchIndex: [String] = []
    @Published private var state: FlightState
    @Published private var clockDate: Date
    private var route: AirRouteGeometry
    private var profile: FlightProfile

    @Published private(set) var nearbyAirports: [Airport] = []
    @Published private(set) var locationMessage: String?
    @Published private var nearestDistanceKm: Double?
    @Published private(set) var isLocating = false

    var origin: Airport { byCode[state.origin] ?? .stuttgart }
    var destination: Airport { byCode[state.destination] ?? .innsbruck }
    var legacySeat: String? { state.seat }
    private var canChooseRoute: Bool { phase == .planning || phase == .ticket }
    var phase: FlightPhase { state.phase }
    var ticket: FlightTicket? { state.ticket }
    var isSurpriseFlight: Bool {
        state.destinationBeforeSurprise != nil && (phase == .ticket || phase == .flying || phase == .paused)
    }
    var history: [FlightRecord] { state.history }
    var distanceKm: Double { profile.distanceKm }
    var durationMinutes: Int { Self.minutes(profile.duration) }
    var elapsedSeconds: Int { Int(min(elapsed(at: clockDate), profile.duration)) }
    var remainingSeconds: Int { Int(ceil(max(0, profile.duration - elapsed(at: clockDate)))) }
    var scheduledLandingDate: Date? {
        guard phase == .flying, let resumedAt = state.resumedAt else { return nil }
        return resumedAt.addingTimeInterval(max(0, profile.duration - state.elapsedBeforeRun))
    }
    private var position: (km: Double, speed: Double, altitude: Double, stage: String) {
        profile.position(at: elapsed(at: clockDate))
    }
    var remainingKm: Double { max(0, distanceKm - position.km) }
    var speedKmh: Double { phase == .flying ? position.speed : 0 }
    var altitudeMeters: Double { position.altitude }
    var heading: Double { route.heading(at: progress) }
    var flightStage: String { position.stage }
    var progress: Double { distanceKm > 0 ? min(1, max(0, position.km / distanceKm)) : 0 }
    var motionClock: FlightMotionClock {
        FlightMotionClock(profile: profile, elapsedAtAnchor: state.elapsedBeforeRun,
                          mediaAnchor: phase == .flying ? mediaAnchor : nil)
    }

    init(defaults: UserDefaults = .standard, airports: [Airport] = AirportCatalog.airports,
         now: @escaping () -> Date = Date.init, liveClock: Bool = true,
         mediaNow: @escaping () -> TimeInterval = CACurrentMediaTime) {
        self.defaults = defaults
        self.now = now
        self.mediaNow = mediaNow
        self.liveClock = liveClock
        self.airports = airports
        let lookup = Dictionary(uniqueKeysWithValues: airports.map { ($0.code, $0) })
        byCode = lookup
        var saved = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode(FlightState.self, from: $0) } ?? FlightState()
        if lookup[saved.origin] == nil || lookup[saved.destination] == nil || saved.origin == saved.destination {
            let history = saved.history
            saved = FlightState()
            saved.history = history
        }
        state = saved
        let departure = lookup[saved.origin] ?? .stuttgart
        let arrival = lookup[saved.destination] ?? .innsbruck
        let track = AirRouteGeometry(from: departure, to: arrival)
        route = track
        profile = FlightProfile(distanceKm: track.distanceKm)
        let date = now()
        clockDate = date
        mediaAnchor = mediaNow() - (saved.resumedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0)
        super.init()
        if phase == .flying {
            tick()
            startTickerIfNeeded()
        }
    }

    deinit {
        ticker?.invalidate()
        locationTimeout?.invalidate()
    }

    private static func minutes(_ seconds: TimeInterval) -> Int { max(1, Int(ceil(seconds / 60))) }

    func setOrigin(_ airport: Airport) {
        guard canChooseRoute, byCode[airport.code] != nil, airport.code != state.origin else { return }
        endLocationSearch()
        if airport.code == state.destination { state.destination = state.origin }
        state.origin = airport.code
        updateRoute()
    }

    func pickRandomOrigin() {
        guard canChooseRoute,
              let airport = airports.filter({ $0.code != state.origin && $0.code != state.destination }).randomElement()
        else { return }
        endLocationSearch()
        locationMessage = nil
        setOrigin(airport)
    }

    func setDestination(_ airport: Airport) {
        guard canChooseRoute, byCode[airport.code] != nil, airport.code != state.destination else { return }
        if airport.code == state.origin { state.origin = state.destination }
        state.destination = airport.code
        updateRoute()
    }

    func swapRoute() {
        guard canChooseRoute else { return }
        (state.origin, state.destination) = (state.destination, state.origin)
        updateRoute()
    }

    private func updateRoute() {
        if phase == .ticket {
            state.ticket = nil
            state.destinationBeforeSurprise = nil
            state.seat = nil
            state.activity = nil
            state.phase = .planning
        }
        recalculateRoute()
        persist()
    }

    private func recalculateRoute() {
        route = AirRouteGeometry(from: origin, to: destination)
        profile = FlightProfile(distanceKm: route.distanceKm)
    }

    func depart() {
        guard canChooseRoute, origin.code != destination.code else { return }
        endLocationSearch()
        if phase == .planning || state.ticket == nil {
            state.ticket = FlightTicket(id: UUID(), flightNumber: "LF " + String(Int.random(in: 100...999)))
            state.seat = nil
            state.activity = nil
            state.destinationBeforeSurprise = nil
        }
        beginRun(departing: true)
    }

    func pause() {
        guard phase == .flying else { return }
        tick()
        guard phase == .flying else { return }
        state.elapsedBeforeRun = elapsed(at: clockDate)
        state.resumedAt = nil
        state.phase = .paused
        stopTicker()
        persist()
    }

    func resume() {
        guard phase == .paused else { return }
        beginRun()
    }

    private func beginRun(departing: Bool = false) {
        clockDate = now()
        if departing { state.departedAt = clockDate }
        mediaAnchor = mediaNow()
        state.resumedAt = clockDate
        state.phase = .flying
        persist()
        startTickerIfNeeded()
    }

    private func elapsed(at date: Date) -> TimeInterval {
        let running = state.resumedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0
        return min(profile.duration, max(0, state.elapsedBeforeRun + running))
    }

    func tick() {
        guard phase == .flying else { return }
        let date = now()
        if let resumedAt = state.resumedAt {
            let mediaTime = mediaNow()
            let mediaSeconds = max(0, mediaTime - mediaAnchor)
            let wallSeconds = date.timeIntervalSince(resumedAt)
            if wallSeconds - mediaSeconds > 0.5 {
                // mach_absolute_time can stop during sleep. Catch up once on wake.
                mediaAnchor = mediaTime - wallSeconds
            } else if mediaSeconds - wallSeconds > 0.5 {
                // A backwards wall-clock adjustment must not send the aircraft backwards.
                state.resumedAt = date.addingTimeInterval(-mediaSeconds)
                persist()
            }
        }
        clockDate = date
        guard elapsed(at: clockDate) >= profile.duration, let landing = scheduledLandingDate else { return }
        // Save the time of landing even if the app slept through it.
        saveRecord(at: landing, seconds: profile.duration, km: distanceKm, fraction: 1)
        state.elapsedBeforeRun = profile.duration
        state.resumedAt = nil
        state.phase = .arrived
        stopTicker()
        persist()
    }

    func cancelFlight() {
        if phase == .flying { tick() }
        guard phase == .flying || phase == .paused || phase == .ticket else { return }
        if phase != .ticket {
            saveRecord(at: now(), seconds: elapsed(at: clockDate), km: position.km, fraction: progress)
        }
        reset()
    }

    private func saveRecord(at end: Date, seconds: TimeInterval, km: Double, fraction: Double) {
        guard let ticket, !history.contains(where: { $0.id == ticket.id }) else { return }
        let entry = FlightRecord(id: ticket.id, origin: origin, destination: destination, date: end,
                                 minutes: Int(ceil(seconds / 60)), seat: state.seat, activity: state.activity,
                                 flightNumber: ticket.flightNumber, distanceKm: km, departedAt: state.departedAt,
                                 elapsedSeconds: Int(seconds.rounded()), flownFraction: fraction)
        state.history.insert(entry, at: 0)
    }

    func newFlight() {
        guard phase == .arrived else { return }
        reset()
    }

    private func reset() {
        stopTicker()
        if phase == .ticket, let original = state.destinationBeforeSurprise, byCode[original] != nil {
            state.destination = original
            recalculateRoute()
        }
        state.ticket = nil
        state.seat = nil
        state.activity = nil
        state.destinationBeforeSurprise = nil
        state.departedAt = nil
        state.resumedAt = nil
        state.elapsedBeforeRun = 0
        state.phase = .planning
        clockDate = now()
        persist()
    }

    private func startTickerIfNeeded() {
        guard liveClock, phase == .flying, ticker == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Self.storageKey) }
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Airport.english)
    }

    func search(_ query: String) -> [Airport] {
        let term = Self.folded(query.trimmingCharacters(in: .whitespacesAndNewlines))
        if term.isEmpty { return airports }
        if searchIndex.isEmpty {
            searchIndex = airports.map { Self.folded([$0.code, $0.icao ?? "", $0.city, $0.localCity ?? "", $0.name, $0.country].joined(separator: " ")) }
        }
        let tokens = term.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var matches = zip(airports, searchIndex).compactMap { airport, indexed in
            tokens.allSatisfy(indexed.contains) ? airport : nil
        }
        if let exact = matches.firstIndex(where: { Self.folded($0.code) == term || Self.folded($0.icao ?? "") == term }) {
            let airport = matches.remove(at: exact)
            matches.insert(airport, at: 0)
        }
        return matches
    }

    func nearestAirports(to coordinate: CLLocationCoordinate2D, limit: Int = 6) -> [Airport] {
        airports.map { ($0, $0.distanceKm(to: coordinate)) }
            .sorted { $0.1 < $1.1 }.prefix(max(0, limit)).map(\.0)
    }

    func locationStatus(in unit: FlightDistanceUnit) -> String? {
        guard let message = locationMessage else { return nil }
        guard let km = nearestDistanceKm else { return message }
        return message + " · " + String(Int(unit.value(kilometers: km).rounded())) + " " + unit.symbol
    }

    func locate() {
        guard canChooseRoute, !isLocating else { return }
        isLocating = true
        nearestDistanceKm = nil
        locationMessage = "Finding your location…"
        let manager = CLLocationManager()
        locationManager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        requestLocation(using: manager)
    }

    private func requestLocation(using manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .restricted, .denied:
            locationMessage = "Location access is off. Choose an airport or allow access in System Settings."
            endLocationSearch()
        default:
            guard locationTimeout == nil else { return }
            manager.requestLocation()
            let timeout = Timer(timeInterval: 25, repeats: false) { [weak self] _ in
                self?.locationMessage = "Your location could not be found. Choose an airport or try again."
                self?.endLocationSearch()
            }
            RunLoop.main.add(timeout, forMode: .common)
            locationTimeout = timeout
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === locationManager, isLocating, manager.authorizationStatus != .notDetermined else { return }
        requestLocation(using: manager)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === locationManager, isLocating, canChooseRoute,
              let location = locations.last(where: { $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) < 300 }) else { return }
        nearbyAirports = nearestAirports(to: location.coordinate)
        if let nearest = nearbyAirports.first {
            setOrigin(nearest)
            nearestDistanceKm = nearest.distanceKm(to: location.coordinate)
            locationMessage = "Nearest airport: " + nearest.code
        }
        endLocationSearch()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === locationManager, isLocating else { return }
        locationMessage = "Location unavailable. Check Location Services or choose a departure airport on the map."
        endLocationSearch()
    }

    private func endLocationSearch() {
        locationTimeout?.invalidate()
        locationTimeout = nil
        locationManager?.stopUpdatingLocation()
        locationManager?.delegate = nil
        locationManager = nil
        isLocating = false
    }
}
