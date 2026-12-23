import Foundation

/// Departures sorted by station and service, saved next to a schedule so that one station's trains can be shown
/// right away. Reading the whole schedule takes much longer, because it has every stop of every train.
struct StationBoards {
    private struct Index: Codable {
        let headsigns: [String]
        /// The ids of the routes at each station.
        let routes: [String: [String]]
        /// Where each part of the departures file starts and how long it is, by station and then service.
        let parts: [String: [String: [Int]]]
    }

    // The number changes when the format does, so old files are left alone
    private static let indexFile = "boards_2.json"
    private static let departuresFile = "boards_2.csv"
    private static let columns = ["trip_id", "route_id", "headsign", "direction_id", "arrival_time", "departure_time", "stop_id",
                                  "stop_sequence", "pickup_type", "last_stop_id", "last_time", "last_sequence"]

    private let index: Data
    private let departures: Data

    static func exist(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(indexFile).path)
    }

    init(db: GTFSDB) throws {
        var headsigns: [String] = []
        var headsignNumbers: [String: Int] = [:]
        var parts: [String: [String: [Int]]] = [:]
        var departures = Data()
        var routes: [String: [String]] = [:]

        for station in db.stations.all {
            routes[station.stopId] = (db.routes.byStopID(station.stopId) ?? []).map(\.routeId)
            var rows: [String: String] = [:]
            for stopTime in db.stopTimes.byStopID(station.stopId) ?? [] {
                // Trains that end here can't be boarded
                guard let trip = db.trips.byTripID(stopTime.tripId), let last = db.stopTimes.lastStop(ofTrip: stopTime.tripId),
                      last.stopSequence != stopTime.stopSequence else { continue }
                let headsign = trip.tripHeadsign ?? ""
                let number = headsignNumbers[headsign] ?? headsigns.count
                if number == headsigns.count {
                    headsignNumbers[headsign] = number
                    headsigns.append(headsign)
                }
                let row = [trip.tripId, trip.routeId, String(number), trip.directionId.map { String($0.rawValue) } ?? "",
                           stopTime.arrivalTime, stopTime.departureTime, stopTime.platformId, String(stopTime.stopSequence),
                           stopTime.pickupType.map { String($0.rawValue) } ?? "", last.platformId, last.arrivalTime,
                           String(last.stopSequence)]
                rows[trip.serviceId, default: ""] += row.map(Self.quoted).joined(separator: ",") + "\n"
            }
            for (service, text) in rows {
                let data = Data(text.utf8)
                parts[station.stopId, default: [:]][service] = [departures.count, data.count]
                departures.append(data)
            }
        }
        self.departures = departures
        self.index = try JSONEncoder().encode(Index(headsigns: headsigns, routes: routes, parts: parts))
    }

    private static func quoted(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    func write(to folder: URL) throws {
        // The index goes last, so there is never one without its departures
        try departures.write(to: folder.appendingPathComponent(Self.departuresFile), options: .atomic)
        try index.write(to: folder.appendingPathComponent(Self.indexFile), options: .atomic)
    }

    /// Reads one station's departures around a time.
    /// - Returns: a schedule with every station and its routes, but only the trains that leave from the chosen station, and
    ///   only where they stop there and where they end. Nil if there is nothing saved or it can't be read.
    static func read(from folder: URL, at time: Date, choosing station: ([Stop]) -> Stop?) -> GTFSDB? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(indexFile)),
              let index = try? JSONDecoder().decode(Index.self, from: data),
              let stops: [Stop] = try? initializeFile(folder.appendingPathComponent("stops.txt")),
              let routes: [Route] = try? initializeFile(folder.appendingPathComponent("routes.txt")),
              let station = station(StationsDB(from: stops).all), let parts = index.parts[station.stopId],
              let file = try? FileHandle(forReadingFrom: folder.appendingPathComponent(departuresFile)) else { return nil }
        defer { try? file.close() }
        let calendar: [GTFSCalendar] = initializeOptionalFile(folder.appendingPathComponent("calendar.txt")) ?? []
        let changes: [CalendarDate] = initializeOptionalFile(folder.appendingPathComponent("calendar_dates.txt")) ?? []

        // As far as the board ever looks ahead
        let days = ServiceDay.days(from: time, to: time.addingTimeInterval(TripPlanner.longestBoardSearch))
        let services = days.reduce(into: Set<String>()) {
            $0.formUnion($1.activeServices(calendar: calendar, changes: changes))
        }
        var trips: [Trip] = []
        var stopTimes: [StopTime] = []
        for service in services.sorted() {
            guard let part = parts[service] else { continue }
            guard part.count == 2, (try? file.seek(toOffset: UInt64(part[0]))) != nil,
                  let data = try? file.read(upToCount: part[1]), data.count == part[1],
                  let table = try? CSVTable(data: Data((columns.joined(separator: ",") + "\n").utf8) + data) else { return nil }
            for row in table.rows {
                let values = row.values
                guard values.count == columns.count, let headsign = Int(values[2]), index.headsigns.indices.contains(headsign) else {
                    return nil
                }
                trips.append(Trip(line: CSVLine(keys: ["route_id", "service_id", "trip_id", "trip_headsign", "direction_id"],
                                                values: [values[1], service, values[0], index.headsigns[headsign], values[3]])))
                let keys = ["trip_id", "arrival_time", "departure_time", "stop_id", "stop_sequence", "pickup_type"]
                stopTimes.append(StopTime(line: CSVLine(keys: keys, values: [values[0], values[4], values[5], values[6], values[7], values[8]])))
                stopTimes.append(StopTime(line: CSVLine(keys: keys, values: [values[0], values[10], values[10], values[9], values[11], "0"])))
            }
        }
        guard !trips.isEmpty else { return nil }
        return GTFSDB(from: GTFS(stops: stops, routes: routes, trips: trips, stopTimes: stopTimes, calendar: calendar, calendarDates: changes),
                      stationRoutes: index.routes)
    }
}
