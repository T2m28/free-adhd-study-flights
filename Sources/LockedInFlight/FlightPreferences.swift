import SwiftUI
import UserNotifications

final class FlightDisplayActivity: ObservableObject {
    private var assertion: NSObjectProtocol?

    func keepAwake(_ enabled: Bool) {
        if enabled, assertion == nil {
            assertion = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Fokusflug läuft")
        } else if !enabled, let assertion {
            ProcessInfo.processInfo.endActivity(assertion)
            self.assertion = nil
        }
    }

    deinit { if let assertion { ProcessInfo.processInfo.endActivity(assertion) } }
}

enum LandingNoticeState: Equatable {
    case inactive
    case flying(id: UUID, destination: String, arrival: Date)
    case arrived(id: UUID)

    init(model: FlightModel) {
        if let ticket = model.ticket, let arrival = model.scheduledLandingDate {
            self = .flying(id: ticket.id, destination: model.destination.city, arrival: arrival)
        } else if model.phase == .arrived, let ticket = model.ticket {
            self = .arrived(id: ticket.id)
        } else {
            self = .inactive
        }
    }
}

protocol FlightNotificationCenter {
    func authorization() async -> UNAuthorizationStatus
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func pendingNotificationRequests() async -> [UNNotificationRequest]
    func add(_ request: UNNotificationRequest) async throws
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
}

extension UNUserNotificationCenter: FlightNotificationCenter {
    func authorization() async -> UNAuthorizationStatus { await notificationSettings().authorizationStatus }
}

@MainActor
final class FlightNotifications: ObservableObject {
    @Published private(set) var daily: Bool
    @Published private(set) var landing: Bool
    @Published private(set) var minuteOfDay: Int
    @Published private(set) var authorization: UNAuthorizationStatus?
    @Published private(set) var errorMessage: String?
    private let defaults: UserDefaults
    private let center: () -> FlightNotificationCenter
    private let now: () -> Date
    private let dailyID = "flight.daily-reminder"
    private let landingID = "flight.landing"
    private var flight: LandingNoticeState?
    private var needsSync = false
    private var allowPrompt = false
    private var syncing = false

    init(defaults: UserDefaults = .standard,
         center: @escaping () -> FlightNotificationCenter = { UNUserNotificationCenter.current() },
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.center = center
        self.now = now
        daily = defaults.bool(forKey: "flightDailyReminder")
        landing = defaults.bool(forKey: "flightLandingNotification")
        minuteOfDay = min(1439, max(0, defaults.object(forKey: "flightReminderMinute") as? Int ?? 540))
    }

    func setDaily(_ enabled: Bool) {
        daily = enabled
        defaults.set(enabled, forKey: "flightDailyReminder")
        synchronize(requestAccess: enabled)
    }

    func setLanding(_ enabled: Bool) {
        landing = enabled
        defaults.set(enabled, forKey: "flightLandingNotification")
        synchronize(requestAccess: enabled)
    }

    func setTime(_ date: Date) {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        guard let hour = parts.hour, let minute = parts.minute else { return }
        minuteOfDay = hour * 60 + minute
        defaults.set(minuteOfDay, forKey: "flightReminderMinute")
        if daily { synchronize() }
    }

    func updateFlight(_ state: LandingNoticeState) {
        let initial = flight == nil
        guard flight != state else { return }
        flight = state
        if landing || (initial && (daily || defaults.object(forKey: "flightLandingNotification") != nil
                                       || defaults.object(forKey: "flightDailyReminder") != nil)) {
            synchronize()
        }
    }

    func refresh() { if daily || landing { synchronize() } }

    // Serialize changes while permission sheets or the notification daemon are busy.
    // The final pass always reconciles the latest preferences and flight.
    func synchronize(requestAccess: Bool = false) {
        allowPrompt = allowPrompt || requestAccess
        needsSync = true
        guard !syncing else { return }
        syncing = true
        Task {
            let service = center()
            while needsSync {
                needsSync = false
                let prompt = allowPrompt
                allowPrompt = false
                var failure: String?
                var status = await service.authorization()
                if prompt && (daily || landing) && status == .notDetermined {
                    do { _ = try await service.requestAuthorization(options: [.alert, .sound]) }
                    catch { failure = "Die Freigabe konnte nicht abgefragt werden. " + error.localizedDescription }
                    status = await service.authorization()
                }
                authorization = status
                let allowed = status == .authorized || status == .provisional
                let pending = await service.pendingNotificationRequests()
                let requests = pending.filter { $0.identifier == self.dailyID || $0.identifier == self.landingID }
                for id in [dailyID, landingID] {
                    let date = now()
                    let existing = requests.first { $0.identifier == id }
                    // Arrival and the system's delivery timer can fire in either order.
                    // Leave a just-due notice to macOS. Never reissue an arrived flight.
                    if id == landingID, allowed, landing, case .arrived(let ticket) = flight,
                       let info = existing?.content.userInfo, info["ticket"] as? String == ticket.uuidString,
                       let eta = info["eta"] as? Double, abs(eta - date.timeIntervalSince1970) < 5 { continue }
                    let desired = allowed ? request(id: id, at: date) : nil
                    if let desired {
                        if let existing, desired.content.userInfo as NSDictionary == existing.content.userInfo as NSDictionary {
                            continue
                        }
                        do { try await service.add(desired) }
                        catch { failure = "Die Mitteilung konnte nicht geplant werden. " + error.localizedDescription }
                    } else if existing != nil {
                        service.removePendingNotificationRequests(withIdentifiers: [id])
                    }
                }
                errorMessage = failure
            }
            syncing = false
        }
    }

    private func request(id: String, at date: Date) -> UNNotificationRequest? {
        let content = UNMutableNotificationContent()
        content.sound = .default
        if id == dailyID && daily {
            content.title = "Zeit für deinen Fokusflug"
            content.body = "Wähle eine Route und starte deine Fokuszeit."
            content.userInfo = ["minute": minuteOfDay]
            let time = DateComponents(hour: minuteOfDay / 60, minute: minuteOfDay % 60)
            return UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: true))
        }
        if id == landingID, landing, case let .flying(ticket, destination, arrival) = flight {
            let seconds = arrival.timeIntervalSince(date)
            guard seconds > 0 else { return nil }
            content.title = "Gelandet in " + destination
            content.body = "Dein Fokusflug ist abgeschlossen."
            content.userInfo = ["ticket": ticket.uuidString, "eta": arrival.timeIntervalSince1970]
            return UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false))
        }
        return nil
    }
}

struct FlightPreferences: View {
    @ObservedObject var notifications: FlightNotifications
    @AppStorage(FlightMapPreference.key) private var useAppleMaps = FlightMapPreference.defaultValue
    @AppStorage("flightKeepDisplayAwake") private var keepAwake = false
    @AppStorage("flightDistanceUnit") private var unit = FlightDistanceUnit.kilometers

    var body: some View {
        Form {
            Section("Karten") {
                Toggle("Apple Karten online verwenden", isOn: $useAppleMaps)
                Text("Apple Karten lädt die Karten und Satellitenbilder für die angezeigte Region. Wenn du die Option ausschaltest, nutzt die App den mitgelieferten Offline-Globus. Dein Flugbuch bleibt auf diesem Mac.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Während des Flugs") {
                Toggle("Bildschirm während des Flugs wach halten", isOn: $keepAwake)
                Picker("Entfernungseinheit", selection: $unit) {
                    ForEach(FlightDistanceUnit.allCases, id: \.self) { value in
                        Text(value.label + " (" + value.symbol + ")").tag(value)
                    }
                }
            }
            Section("Mitteilungen") {
                Toggle("Landung melden", isOn: Binding(get: { notifications.landing }, set: notifications.setLanding))
                Toggle("Täglich an einen Fokusflug erinnern", isOn: Binding(get: { notifications.daily }, set: notifications.setDaily))
                if notifications.daily {
                    DatePicker("Ortszeit", selection: Binding(get: {
                        var date = DateComponents(year: 2001, month: 1, day: 15)
                        date.hour = notifications.minuteOfDay / 60
                        date.minute = notifications.minuteOfDay % 60
                        return Calendar.current.date(from: date) ?? Date()
                    }, set: notifications.setTime), displayedComponents: .hourAndMinute)
                }
                if notifications.daily || notifications.landing {
                    if notifications.authorization == .denied {
                        Text("macOS hat Mitteilungen für Locked In Flight deaktiviert.").font(.callout)
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            Link("Mitteilungseinstellungen öffnen", destination: url)
                        }
                    } else if notifications.authorization == .notDetermined {
                        Button("Mitteilungen erlauben") { notifications.synchronize(requestAccess: true) }
                    }
                    if let message = notifications.errorMessage {
                        Text(message).font(.callout)
                        Button("Erneut versuchen") { notifications.synchronize(requestAccess: true) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { notifications.refresh() }
    }
}
