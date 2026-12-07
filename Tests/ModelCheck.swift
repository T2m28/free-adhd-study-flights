import Foundation
import CoreLocation

@main
enum ModelCheck {
    static func main() throws {
        let suite = "de.lockedinflight.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        var time = epoch
        var mediaTime: TimeInterval = 10_000
        func load() -> FlightModel {
            FlightModel(defaults: defaults, now: { time }, liveClock: false, mediaNow: { mediaTime })
        }
        let model = load()
        precondition(model.airports.count > 4_000, "The bundled catalog must be present.")
        precondition(Set(model.airports.map(\.code)).count == model.airports.count)
        precondition(model.origin.code == "STR" && model.destination.code == "INN")
        precondition(model.search("münchen").first?.code == "MUC" && model.search("zurich").first?.code == "ZRH")
        precondition(model.origin.country == "Germany" && model.destination.country == "Austria")
        precondition(model.search("Munich").first?.code == "MUC")
        precondition(FlightDistanceUnit.nauticalMiles.rawValue == "nauticalMiles"
                     && FlightDistanceUnit.nauticalMiles.symbol == "nmi")
        let englishProfile = FlightProfile(distanceKm: 500)
        let stages = (0...1000).map { englishProfile.position(at: englishProfile.duration * Double($0) / 1000).stage }
        precondition(Set(stages) == Set(["Takeoff roll", "Climb", "Cruise", "Descent", "Landing", "Landed"]))
        precondition(model.search("egll").first?.code == "LHR")
        precondition(model.search("STr").first?.code == "STR")
        precondition(model.nearestAirports(to: model.origin.coordinate).first?.code == "STR")
        print(String(format: "STR → INN  %.1f km, %d min", model.distanceKm, model.durationMinutes))
        precondition((30...37).contains(model.durationMinutes))
        precondition((220...235).contains(model.distanceKm))
        let route = AirRouteGeometry(from: model.origin, to: model.destination)
        precondition(route.overview.count >= 35 && route.distanceKm == model.distanceKm)
        let geoOrigin = route.point(at: 0)
        let geoDest = route.point(at: 1)
        precondition(model.origin.distanceKm(to: geoOrigin) < 4)
        precondition(model.destination.distanceKm(to: geoDest) < 4)
        precondition(route.heading(at: 0).isFinite && route.heading(at: 1).isFinite)
        let dateline = AirRouteGeometry(from: model.search("NRT")[0], to: model.search("HNL")[0])
        precondition((6000...6500).contains(dateline.distanceKm))
        for i in 0...1000 {
            precondition(CLLocationCoordinate2DIsValid(dateline.point(at: Double(i) / 1000)))
        }

        for km in [0, 0.01, 3, 35, 222, 1_000, 18_600] {
            let profile = FlightProfile(distanceKm: km)
            var previous = 0.0
            for i in 0...1_000 {
                let p = profile.position(at: profile.duration * Double(i) / 1_000)
                precondition(p.km + 1e-9 >= previous && p.km <= km + 1e-9)
                precondition((0...865).contains(p.speed) && (0...11_300).contains(p.altitude))
                previous = p.km
            }
            precondition(abs(previous - km) < 1e-7)
        }

        model.swapRoute()
        precondition(model.origin.code == "INN" && model.destination.code == "STR")
        model.setOrigin(model.destination)
        precondition(model.origin.code == "STR" && model.destination.code == "INN")
        let takeoff = time
        model.depart()
        let ticket = model.ticket!
        precondition(model.phase == .flying && load().ticket?.id == ticket.id)
        model.depart()
        precondition(model.ticket?.id == ticket.id)
        model.setOrigin(model.search("BER")[0])
        precondition(model.origin.code == "STR")
        let initialTime = model.remainingSeconds
        let startClock = model.motionClock
        let profile = FlightProfile(distanceKm: model.distanceKm)
        var previousFraction = 0.0
        for frame in 1...120 {
            let seconds = Double(frame) / 30
            let fraction = startClock.fraction(at: mediaTime + seconds)
            precondition(fraction > previousFraction, "Each successive frame must move before the next HUD tick.")
            precondition(abs(fraction * model.distanceKm - profile.position(at: seconds).km) < 1e-9)
            previousFraction = fraction
        }
        time.addTimeInterval(8)
        mediaTime += 8
        model.tick()
        precondition(model.elapsedSeconds == 8 && initialTime - model.remainingSeconds == 8)
        precondition(model.speedKmh > 0 && model.progress > 0)
        precondition(model.motionClock.mediaAnchor == startClock.mediaAnchor)
        precondition(abs(model.motionClock.fraction(at: mediaTime) - model.progress) < 1e-10)
        // macOS wall time can advance while the display's monotonic clock sleeps.
        time.addTimeInterval(320)
        mediaTime += 4
        model.tick()
        precondition(abs(model.motionClock.fraction(at: mediaTime) - model.progress) < 1e-10)
        let beforeCorrection = model.progress
        time.addTimeInterval(-60)
        mediaTime += 0.25
        model.tick()
        precondition(model.progress >= beforeCorrection && model.elapsedSeconds == 328)
        let recovered = load()
        precondition(recovered.phase == .flying && recovered.elapsedSeconds == 328)
        precondition(abs(recovered.motionClock.fraction(at: mediaTime) - model.progress) < 1e-10)
        precondition(recovered.remainingKm < recovered.distanceKm && recovered.altitudeMeters > 0)
        recovered.pause()
        let pausedTime = recovered.remainingSeconds
        let frozen = recovered.motionClock
        precondition(frozen.fraction(at: mediaTime) == frozen.fraction(at: mediaTime + 1800))
        time.addTimeInterval(9_000)
        mediaTime += 9_000
        let resumed = load()
        precondition(resumed.phase == .paused && resumed.speedKmh == 0 && pausedTime == resumed.remainingSeconds)
        resumed.resume()
        precondition(resumed.motionClock.fraction(at: mediaTime) == frozen.fraction(at: mediaTime))
        precondition(resumed.motionClock.fraction(at: mediaTime + 1.0 / 30) > frozen.fraction(at: mediaTime))
        time.addTimeInterval(TimeInterval(pausedTime) + 3600)
        let landed = load()
        precondition(landed.phase == .arrived && landed.remainingSeconds == 0 && landed.progress == 1)
        precondition(landed.motionClock.fraction(at: mediaTime) == 1)
        let record = landed.history[0]
        precondition(record.id == ticket.id && record.seat == nil && record.activity == nil)
        precondition(!record.endedEarly && record.flightNumber == ticket.flightNumber && record.departedAt == takeoff)
        precondition(record.distanceKm == landed.distanceKm && record.flownFraction == 1)
        precondition(record.elapsedSeconds == Int(profile.duration.rounded()) && landed.scheduledLandingDate == nil)
        precondition(record.date.timeIntervalSince(time) < -3599)
        precondition(landed.history.count == 1 && load().history.count == 1)
        landed.newFlight()
        precondition(landed.phase == .planning && landed.ticket == nil)
        landed.depart()
        time.addTimeInterval(80)
        landed.cancelFlight()
        precondition(load().phase == .planning && load().history.count == 2)
        let partial = load().history[0]
        precondition(partial.endedEarly && partial.elapsedSeconds == 80)
        precondition(partial.distanceKm! > 0 && partial.distanceKm! < landed.distanceKm)
        precondition(load().elapsedSeconds == 0 && load().ticket == nil)

        // A ticket issued by an older release waits for a deliberate departure. Changing the
        // route discards that ticket. Starting its original route retains the existing flight ID.
        let key = "flight_state_v1"
        var pending = try JSONSerialization.jsonObject(with: defaults.data(forKey: key)!) as! [String: Any]
        let previousTicket = UUID()
        pending["phase"] = "ticket"
        pending["destination"] = "BER"
        pending["destinationBeforeSurprise"] = "INN"
        pending["seat"] = "8F"
        pending["activity"] = "Lesen"
        pending["ticket"] = ["id": previousTicket.uuidString, "flightNumber": "LF 101",
                             "gate": "B7", "issuedAt": time.timeIntervalSinceReferenceDate]
        let pendingData = try JSONSerialization.data(withJSONObject: pending)
        defaults.set(pendingData, forKey: key)
        let edited = load()
        precondition(edited.phase == .ticket && edited.isSurpriseFlight && edited.scheduledLandingDate == nil)
        edited.setDestination(edited.search("CDG")[0])
        precondition(edited.phase == .planning && !edited.isSurpriseFlight && edited.ticket == nil)
        defaults.set(pendingData, forKey: key)
        let direct = load()
        direct.depart()
        precondition(direct.ticket?.id == previousTicket && direct.isSurpriseFlight && direct.phase == .flying)
        time.addTimeInterval(31)
        mediaTime += 31
        direct.pause()
        precondition(load().isSurpriseFlight && load().scheduledLandingDate == nil)
        time.addTimeInterval(120)
        direct.resume()
        time = direct.scheduledLandingDate!.addingTimeInterval(1)
        let revealed = load()
        precondition(revealed.phase == .arrived && !revealed.isSurpriseFlight && revealed.history.count == 3)
        precondition(revealed.history[0].destination.code == "BER" && revealed.history[0].activity == "Lesen")
        revealed.newFlight()
        let priorOrigin = revealed.origin.code
        revealed.pickRandomOrigin()
        precondition(revealed.origin.code != priorOrigin && revealed.origin.code != revealed.destination.code)
        precondition(FlightDistanceUnit.nauticalMiles.value(kilometers: 1.852) == 1)

        // Previous releases stored completed flights without ticket, takeoff or distance fields.
        var legacy = try JSONSerialization.jsonObject(with: defaults.data(forKey: key)!) as! [String: Any]
        var legacyEntry = (legacy["history"] as! [[String: Any]])[0]
        for field in ["flightNumber", "distanceKm", "departedAt", "elapsedSeconds", "flownFraction"] {
            legacyEntry.removeValue(forKey: field)
        }
        let tokyo = model.airports.first { $0.code == "HND" }!
        precondition(tokyo.city == "Tokyo" && tokyo.localCity == "Tokio")
        precondition(model.search("Tokio").contains { $0.code == "HND" })
        var oldAirport = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tokyo)) as! [String: Any]
        oldAirport["city"] = "Tokio"
        oldAirport.removeValue(forKey: "localCity")
        legacyEntry["destination"] = oldAirport
        legacy["history"] = [legacyEntry]
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: key)
        let storedBeforeDisplay = defaults.data(forKey: key)
        let old = load().history
        precondition(old.count == 1 && old[0].id == revealed.history[0].id && !old[0].endedEarly)
        precondition(old[0].destination.city == "Tokio" && old[0].destination.displayCity == "Tokyo")
        precondition(defaults.data(forKey: key) == storedBeforeDisplay)
        precondition(old[0].flightNumber == nil && old[0].departedAt == nil && old[0].distanceKm == nil)
        print("OK   " + String(model.airports.count) + " airports, flight profile, runway geometry, search, nearest, ticket, 30 Hz positions, clock recovery, direct departure, legacy ticket migration, pause, arrival history, cancellation")
    }
}
