import SwiftUI

struct DepartureBar: View {
    @ObservedObject var model: FlightModel
    let choose: (AirportEnd) -> Void

    var body: some View {
        HStack(spacing: 14) {
            airportButton(code: model.origin.code, city: model.origin.city, end: .origin)
            Button(action: model.swapRoute) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Palette.rule.opacity(0.65), in: Circle())
            }
            .buttonStyle(.plain).help("Abflug und Ziel tauschen").accessibilityLabel("Abflug und Ziel tauschen")
            airportButton(code: model.isSurpriseFlight ? "???" : model.destination.code,
                          city: model.isSurpriseFlight ? "Überraschungsziel" : model.destination.city,
                          end: .destination)
            Divider().frame(height: 37)
            VStack(alignment: .leading, spacing: 5) {
                Kicker(text: "Flugzeit")
                Text(durationText(model.durationMinutes))
                    .font(.system(size: 14, weight: .semibold)).monospacedDigit()
            }
            .fixedSize().accessibilityElement(children: .combine)
            PrimaryAction(title: "Flug starten", action: model.depart)
                .frame(width: 149).keyboardShortcut(.return, modifiers: [])
        }
        .padding(.horizontal, 22).padding(.vertical, 15)
        .foregroundStyle(Palette.ink).background(Palette.paper)
        .environment(\.colorScheme, .light)
    }

    private func airportButton(code: String, city: String, end: AirportEnd) -> some View {
        let title = end == .origin ? "Abflug" : "Ziel"
        return Button { choose(end) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Kicker(text: title)
                HStack(spacing: 7) {
                    Text(code).font(.system(size: 21, weight: .bold, design: .monospaced))
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                        .foregroundStyle(Palette.muted)
                }
                Text(city).font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title + " wählen, " + city + ", " + code)
    }
}

struct AirportChooser: View {
    @ObservedObject var model: FlightModel
    let end: AirportEnd
    @Environment(\.dismiss) var dismiss
    @State private var query = ""
    @AppStorage("flightDistanceUnit") private var unit = FlightDistanceUnit.kilometers
    @FocusState private var searching: Bool

    private var entries: [Airport] {
        let excluded = end == .origin ? model.destination.code : model.origin.code
        let results: [Airport]
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let preferred = end == .origin ? model.nearbyAirports : []
            let hubs = ["STR", "FRA", "LHR", "BER", "MUC", "HAM", "ZRH", "VIE", "CDG", "AMS", "JFK", "SFO", "DXB", "SIN", "HND", "SYD"]
            let first = preferred + hubs.compactMap { code in model.airports.first { $0.code == code } }
            var seen = Set<String>()
            results = (first + model.airports).filter { seen.insert($0.code).inserted }
        } else { results = model.search(query) }
        return results.filter { $0.code != excluded }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetTitle(title: end == .origin ? "Abflughafen wählen" : "Reiseziel wählen") { dismiss() }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                TextField("Stadt, Flughafen oder IATA-Code", text: $query)
                    .textFieldStyle(.plain).focused($searching)
            }.padding(12).background(.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.rule))
            if end == .origin {
                HStack {
                    Button { model.locate() } label: {
                        Label(model.isLocating ? "Standort wird ermittelt …" : "Flughäfen in meiner Nähe", systemImage: "location")
                    }.disabled(model.isLocating)
                    Spacer()
                    Button { model.pickRandomOrigin(); dismiss() } label: {
                        Label("Zufälliger Startort", systemImage: "shuffle")
                    }
                }.buttonStyle(.plain)
                if let message = model.locationStatus(in: unit) {
                    Text(message).font(.caption).foregroundStyle(Palette.muted)
                }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    let items = entries
                    if items.isEmpty {
                        Text("Kein passender Flughafen gefunden.").foregroundStyle(Palette.muted).padding(.vertical, 34)
                    }
                    ForEach(items, id: \.code) { airport in
                        Button {
                            if end == .origin { model.setOrigin(airport) } else { model.setDestination(airport) }
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Text(airport.code).font(.system(size: 15, weight: .bold, design: .monospaced))
                                    .frame(width: 47, height: 34).background(Palette.ink.opacity(0.065), in: RoundedRectangle(cornerRadius: 5))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(airport.city).font(.system(size: 14, weight: .semibold))
                                    Text(airport.name + " · " + airport.country).font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
                                }
                                Spacer()
                            }.padding(.vertical, 8).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }.padding(22).frame(width: 510, height: 480).sheetPaper().onAppear { searching = true }
    }
}
