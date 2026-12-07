import SwiftUI

struct Arrival: View {
    @ObservedObject var model: FlightModel
    var history: () -> Void
    @AppStorage("flightDistanceUnit") private var unit = FlightDistanceUnit.kilometers
    var body: some View {
        ZStack {
            Palette.night
            VStack(spacing: 0) {
                HStack { Brand(); Spacer() }.padding(.leading, 84).padding(.top, 16).foregroundStyle(.white)
                Spacer()
                VStack(alignment: .leading, spacing: 17) {
                    Image(systemName: "airplane.arrival").font(.system(size: 31))
                    Text("Landed in " + model.destination.displayCity).font(.system(size: 35, weight: .bold)).tracking(-1.4)
                    Text("\(durationText(model.durationMinutes)) of focus time on flight \(model.ticket?.flightNumber ?? "—").")
                        .foregroundStyle(.white.opacity(0.72))
                    Divider()
                    HStack {
                        Text(model.origin.code); Image(systemName: "arrow.right").font(.body).foregroundStyle(.white.opacity(0.72))
                        Text(model.destination.code); Spacer()
                        Text(logDistance(model.distanceKm, unit: unit)).font(.body.monospacedDigit())
                    }.font(.title2.monospaced().bold())
                    PrimaryAction(title: "Choose another route") { model.newFlight() }
                    Button(action: history) { Label("Open flight log", systemImage: "book.closed") }
                        .buttonStyle(.plain)
                }.padding(30).frame(width: 480).foregroundStyle(.white)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
                Spacer()
            }
        }.preferredColorScheme(.dark)
    }
}

struct Logbook: View {
    @ObservedObject var model: FlightModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("flightDistanceUnit") private var unit = FlightDistanceUnit.kilometers
    @State private var showMap = false
    @State private var selected: FlightRecord?
    @State private var status = FlightLogStatus.all
    @State private var summary = FlightLogSummary(records: [])

    var body: some View {
        let current = CurrentLogFlight(model)
        let showCurrent = current.map { status == .all || status == $0.status } ?? false
        VStack(alignment: .leading, spacing: 0) {
            if let entry = selected {
                detail(entry)
            } else {
                SheetTitle(title: "Your flight log") { dismiss() }
                if model.history.isEmpty && current == nil {
                    VStack(spacing: 10) {
                        Image(systemName: "book.closed").font(.system(size: 35, weight: .light))
                            .padding(.bottom, 4).foregroundStyle(Palette.muted)
                        Text("No flights yet").font(.title3.weight(.semibold))
                        Text("Your first flight will appear here after takeoff.")
                            .font(.callout).foregroundStyle(Palette.muted)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        metric("Saved flights", value: model.history.count.formatted(.number.locale(Airport.english)))
                        metric("Focus time", value: logDuration(summary.seconds))
                        metric(summary.includesEstimate ? "Completed distance (est.)" : "Completed distance",
                               value: logDistance(summary.kilometers, unit: unit))
                    }.padding(.vertical, 16)
                    Divider()
                    HStack {
                        Picker("View", selection: $showMap) {
                            Text("Flights").tag(false)
                            Text("Route map").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Spacer()
                        if !showMap {
                            Picker("Status", selection: $status) {
                                ForEach(FlightLogStatus.allCases, id: \.self) { state in
                                    Text(state.rawValue).tag(state)
                                }
                            }.fixedSize()
                        }
                    }.padding(.vertical, 12)
                    if showMap {
                        FlightLogRouteMap(overview: summary.overview)
                    } else if filtered.isEmpty && !showCurrent {
                        VStack(spacing: 8) {
                            Text("No matching flights").font(.headline)
                            Button("Reset filter") { status = .all }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                if let current, showCurrent {
                                    currentRow(current).padding(.bottom, 6)
                                }
                                ForEach(filtered) { entry in
                                    row(entry)
                                    Divider()
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(22).frame(width: 650, height: 475).sheetPaper()
        .onChange(of: model.history.map(\.id), initial: true) {
            summary = FlightLogSummary(records: model.history)
        }
    }

    private var filtered: [FlightRecord] {
        model.history.filter { status == .all || status == ($0.endedEarly ? .endedEarly : .landed) }
    }

    private func currentRow(_ flight: CurrentLogFlight) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(flight.status.rawValue)
                    .font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
                Text(flight.route).font(.system(.headline, design: .monospaced)).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("Time remaining").font(.caption).foregroundStyle(Palette.muted)
                Text(clockText(flight.remaining)).font(.system(.title3, design: .monospaced).weight(.semibold))
            }
        }
        .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.rule, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(Palette.muted)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ entry: FlightRecord) -> some View {
        Button { selected = entry } label: {
            HStack(spacing: 15) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.date, format: .dateTime.day().month(.abbreviated)).font(.callout.bold())
                    Text(entry.date, format: .dateTime.year()).font(.caption).foregroundStyle(Palette.muted)
                }.frame(width: 60, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.origin.code + " → " + entry.destination.code).font(.system(.headline, design: .monospaced))
                    Text(entry.origin.displayCity + " to " + entry.destination.displayCity).font(.caption).foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(logDuration(entry.elapsedSeconds ?? entry.minutes * 60)).font(.callout.weight(.medium)).monospacedDigit()
                    Text(entry.endedEarly ? "Ended early" : "Landed")
                        .font(.caption).foregroundStyle(Palette.muted)
                }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Palette.muted)
            }
            .lineLimit(1).padding(.horizontal, 4).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityHint("Open this flight and its route")
    }

    private func detail(_ entry: FlightRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { selected = nil } label: {
                    Image(systemName: "chevron.left").frame(width: 28, height: 28)
                        .background(.black.opacity(0.07), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("Back to flight log").help("Back to flight log")
                SheetTitle(title: entry.origin.code + " → " + entry.destination.code) { dismiss() }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(entry.origin.displayCity + " to " + entry.destination.displayCity)
                    .font(.headline).lineLimit(2)
                Spacer()
                if let number = entry.flightNumber {
                    Text(number).font(.system(.callout, design: .monospaced).weight(.semibold))
                        .fixedSize()
                }
            }.padding(.vertical, 10)
            if entry.endedEarly {
                Label("Ended early · Planned route", systemImage: "stop.circle")
                    .font(.caption.weight(.medium)).padding(.bottom, 7)
            }
            FlightMap(origin: entry.origin, destination: entry.destination, airports: [],
                      progress: nil, mode: .standard, followPlane: false, resetID: 0, onAirport: { _ in })
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel("Flight route from " + entry.origin.displayCity + " to " + entry.destination.displayCity)
            HStack(alignment: .top, spacing: 20) {
                if let start = entry.departedAt {
                    field("Departure", start.formatted(Self.dateFormat))
                }
                field(entry.endedEarly ? "Ended" : "Landing", entry.date.formatted(Self.dateFormat))
            }.padding(.top, 12)
            HStack(alignment: .top, spacing: 16) {
                field("Focus time", logDuration(entry.elapsedSeconds ?? entry.minutes * 60))
                field(entry.distanceKm == nil ? "Estimated distance flown" : "Distance flown",
                      logDistance(entry.distanceKm ?? (entry.flownFraction ?? 1) * AirRouteGeometry(from: entry.origin, to: entry.destination).distanceKm, unit: unit))
            }.padding(.top, 10)
        }
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).foregroundStyle(Palette.muted).font(.caption)
            Text(value).font(.callout.weight(.medium)).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let dateFormat = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Airport.english)
}

private struct FlightLogSummary {
    let seconds: Int
    let kilometers: Double
    let includesEstimate: Bool
    let overview: FlightLogRouteMap.Overview

    init(records: [FlightRecord]) {
        seconds = records.reduce(0) { $0 + ($1.elapsedSeconds ?? $1.minutes * 60) }
        let landed = records.filter { !$0.endedEarly }
        includesEstimate = landed.contains { $0.distanceKm == nil }
        let grouped = FlightLogRouteMap.Overview(records: landed)
        overview = grouped
        kilometers = landed.reduce(0) { total, entry in
            total + (entry.distanceKm ?? grouped.routeDistance(from: entry.origin, to: entry.destination))
        }
    }
}

private enum FlightLogStatus: String, CaseIterable {
    case all = "All flights"
    case flying = "In flight"
    case paused = "Paused"
    case landed = "Landed"
    case endedEarly = "Ended early"
}

private struct CurrentLogFlight {
    let status: FlightLogStatus
    let route: String
    let remaining: Int

    init?(_ model: FlightModel) {
        switch model.phase {
        case .flying: status = .flying
        case .paused: status = .paused
        case .planning, .ticket, .arrived: return nil
        }
        guard let ticket = model.ticket, model.history.first?.id != ticket.id else { return nil }
        let destination = model.isSurpriseFlight ? "Mystery destination" : model.destination.code
        route = model.origin.code + " → " + destination
        remaining = model.remainingSeconds
    }
}

private func logDuration(_ seconds: Int) -> String {
    seconds < 60 ? "\(seconds) sec" : durationText(seconds / 60)
}

private func logDistance(_ kilometers: Double, unit: FlightDistanceUnit) -> String {
    let value = unit.value(kilometers: kilometers).formatted(.number.precision(.fractionLength(0)).locale(Airport.english))
    return value + " " + unit.symbol
}
