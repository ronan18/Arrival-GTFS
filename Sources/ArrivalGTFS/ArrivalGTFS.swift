import Foundation

@available(macOS 13.0, *)
@available(iOS 16.0, *)
public class ArrivalGTFSCore {
    private let cachePath = URL(fileURLWithPath: "/Users/ronanfuruta/Desktop/Dev/RonanFuruta/ios/Arrival/Arrival-GTFS/Sources/ArrivalGTFS/db/google_transit_lts.json")
    // private let dbCachePath = Bundle.module.url(forResource: "db", withExtension: "json")!
    private var lastGTFSRTHash: Int? = nil
    public var db: GTFSDB
    
    public var defaultResultLength: Int = 15
    
    public init() {
        
        //    let data = try! Data(contentsOf: dbCachePath)
        //  self.db = try! JSONDecoder().decode(GTFSDB.self, from: data)
        self.db = GTFSDB(from: GTFS())
        
    }
    
    public init(db: GTFSDB) {
        self.db = db
    }
    
    public func readPrebuilt() throws {
        
        do {
            let data = try Data(contentsOf: cachePath)
            let gtfs = try JSONDecoder().decode(GTFS.self, from: data)
            self.db = .init(from: gtfs)
        } catch {
            print(error)
            throw error
        }
    }
    public func build() throws {
        do {
            let gtfs = try GTFS(path: "/Users/ronanfuruta/Desktop/Dev/iOS/Arrival-GTFS/db/google_transit_lts")
            //print("built gtfs", gtfs, gtfs.routes)
            
            let data = try JSONEncoder().encode(gtfs)
            
            do {
                try data.write(to: cachePath)
            }
            catch {
                print("Failed to write JSON data: \(error.localizedDescription)")
            }
            self.db = .init(from: gtfs)
        } catch {
            // print("error", error)
            throw ArrivalGTFSError.failedToBuild
        }
        
        
    }
    
    
    /// How long before the end of a day of service, at 3am, a station's trains can go on with the morning's.
    public static let nightAhead: TimeInterval = 6 * 60 * 60

    /// Trains at a station in the next few hours, soonest first. Overnight, the first ones of the morning.
    /// - Parameter realtime: what is happening now, if known. Late trains are included until they really leave, with
    ///   their delays filled in. Cancelled trains and ones that won't stop here are left out, as are ones that end here.
    /// - Parameter pastNight: whether to go on with the first trains of the morning once the last ones of the night are in there.
    /// - Returns: stops with `serviceDay` set, since they can be on different days.
    public func arrivals(for stop: Stop, at: Date = Date(), realtime: RealtimeUpdates? = nil, pastNight: Bool = false) async -> [StopTime] {
        let today = ServiceDay(containing: at)
        if pastNight, ServiceDay(containing: at.addingTimeInterval(Self.nightAhead)).noon > today.noon {
            let soon = self.arrivals(for: stop, from: at, to: at.addingTimeInterval(4 * 60 * 60), realtime: realtime)
            let all = self.arrivals(for: stop, from: at, to: at.addingTimeInterval(TripPlanner.longestBoardSearch), realtime: realtime)
            // Not while there are more tonight, which are further away than this shows
            let isNightNext = all.dropFirst(soon.count).first?.serviceDay.map { $0 > today.noon } ?? true
            return isNightNext ? all : soon
        }
        for window: TimeInterval in [4 * 60 * 60, TripPlanner.longestBoardSearch] {
            let found = self.arrivals(for: stop, from: at, to: at.addingTimeInterval(window), realtime: realtime)
            if !found.isEmpty { return found }
        }
        return []
    }
    
    private func arrivals(for stop: Stop, from at: Date, to end: Date, realtime: RealtimeUpdates?) -> [StopTime] {
        let liveDay = realtime.map { ServiceDay(containing: $0.day).gtfsDate }
        let planner = TripPlanner(db: self.db, realtime: realtime)
        let stopTimes = self.db.stopTimes.byStopID(stop.stopId) ?? []
        var upcoming: [(stopTime: StopTime, departure: Date)] = []
        for day in ServiceDay.days(from: at, to: end) {
            let services = self.db.activeServices(on: day)
            let live = day.gtfsDate == liveDay ? realtime : nil
            // Look back far enough to find any late trains that are still coming
            let start = live == nil ? at : at.addingTimeInterval(-TripPlanner.longestDelay)
            for var stopTime in stopTimes {
                guard var departure = day.date(at: stopTime.departureTime), departure >= start, departure < end,
                      self.canBoard(stopTime), self.isRunning(stopTime, in: services) else {
                    continue
                }
                if let live {
                    let stops = self.db.stopTimes.byTripID(stopTime.tripId) ?? []
                    // A train that skips the rest of its stops ends here too
                    guard !live.cancelledTrips.contains(stopTime.tripId),
                          let visit = planner.visits(stops, on: day, live: live).dropLast().first(where: { $0.stop.id == stopTime.id }) else {
                        continue
                    }
                    if visit.isLive {
                        stopTime.arrivalDelay = visit.arrivalDelay
                        stopTime.departureDelay = visit.departureDelay
                    }
                    departure = Date(timeIntervalSinceReferenceDate: visit.departure)
                }
                guard departure >= at else { continue }
                stopTime.serviceDay = day.noon
                upcoming.append((stopTime, departure))
            }
        }
        return upcoming.sorted { $0.departure < $1.departure }.prefix(defaultResultLength).map(\.stopTime)
    }
    
    /// The trips scheduled to leave a platform within a few minutes of a time.
    public func departures(from platformId: String, around time: Date) -> [(tripId: String, departs: Date)] {
        let day = ServiceDay(containing: time)
        let services = self.db.activeServices(on: day)
        return (self.db.stopTimes.byStopID(self.db.stations.stationID(forStop: platformId)) ?? []).compactMap { stopTime in
            guard stopTime.platformId == platformId, let departs = day.date(at: stopTime.departureTime), abs(departs.timeIntervalSince(time)) <= 5 * 60,
                  self.canBoard(stopTime), self.isRunning(stopTime, in: services) else {
                return nil
            }
            return (stopTime.tripId, departs)
        }
    }
    
    private func canBoard(_ stopTime: StopTime) -> Bool {
        stopTime.pickupType != .noPickupAvailable && !self.db.stopTimes.isLastStop(stopTime) && !self.isTurning(stopTime)
    }
    
    /// Whether a train only turns around here, as some do at SFO. The schedule has that as two stops, and it leaves from the second.
    private func isTurning(_ stopTime: StopTime) -> Bool {
        self.db.stopTimes.byStopTimeID(stopTime.tripId + stopTime.stopId + String(stopTime.stopSequence + 1)) != nil
    }
    
    private func isRunning(_ stopTime: StopTime, in services: Set<String>) -> Bool {
        guard let trip = self.db.trips.byTripID(stopTime.tripId) else {
            return false
        }
        return services.contains(trip.serviceId)
    }
    
    public func directRoutes(from: Stop, to: Stop) -> [Route] {
        let fromStationRoutes: [Route] = self.db.routes.byStopID(from.stopId) ?? []
        let toStationRoutes: [Route] = self.db.routes.byStopID(to.stopId) ?? []
        var similarRoutes: [Route] = []
        fromStationRoutes.forEach({ route in
            if (toStationRoutes.contains(route)) {
                similarRoutes.append(route)
            }
        })
        similarRoutes = similarRoutes.filter({route in
            let trips = (self.db.trips.byRouteID(route.id) ?? [])
            guard !trips.isEmpty else {
                return false
            }
            let stopTimes = (self.db.stopTimes.byTripID(trips.first!.id) ?? [])
            
            //print("\(trips.count) trips for route, \(stopTimes.count) stop times")
            let startIndex = stopTimes.first(where: {stopTime in
                stopTime.stopId == from.stopId
            })?.stopSequence ?? 0
            let stopIndex = stopTimes.first(where: {stopTime in
                stopTime.stopId == to.stopId
            })?.stopSequence ?? 0
            //print(startIndex,stopIndex, route.routeShortName,  stopIndex > startIndex)
            return stopIndex > startIndex
        })
        return similarRoutes
    }
    public func arrivals(for routes: [Route], stop: Stop, at: Date = Date()) async -> [StopTime] {
        let stopArrivals = await self.arrivals(for: stop, at: at)
        return stopArrivals.filter({stopTime in
            return routes.contains(where: {route in
                route.routeId == self.db.trips.byTripID(stopTime.tripId)?.routeId
            })
        })
        
    }
    /// The next trips leaving at or after a time, in time order.
    /// - Parameter realtime: delays to plan around, if there are any.
    /// - Parameter extraTimeToChange: more time to get to another platform, except across the same island.
    public func findPaths(from: Stop, to: Stop, at: Date = Date(), count: Int = 5, realtime: RealtimeUpdates? = nil, extraTimeToChange: TimeInterval = 0) async -> [[Connection]] {
        TripPlanner(db: self.db, realtime: realtime, extraTimeToChange: extraTimeToChange).trips(from: from.stopId, to: to.stopId, at: at, backwards: false, count: count)
    }
    
    /// The best way to a station for someone on a train, or about to get on it: staying on if it goes there, and
    /// otherwise wherever changing trains gets them there soonest.
    /// - Parameter tripId: the train, and `day` is any time on its day of service.
    /// - Parameter station: where they get on.
    /// - Parameter next: the first station where they can still get off. Nil for the one after `station`.
    /// - Returns: every hop from `station` on. Nil if there is no way from this train, or it was canceled before they got on.
    public func findPath(aboard tripId: String, on day: Date, from station: String, next: String? = nil, to destination: String, realtime: RealtimeUpdates? = nil, extraTimeToChange: TimeInterval = 0) async -> [Connection]? {
        let day = ServiceDay(containing: day)
        let live = realtime.flatMap { ServiceDay(containing: $0.day).gtfsDate == day.gtfsDate ? $0 : nil }
        guard let trip = self.db.trips.byTripID(tripId) else { return nil }
        // Someone who is on it already can only stay on
        if next == nil, live?.cancelledTrips.contains(tripId) == true { return nil }
        let planner = TripPlanner(db: self.db, realtime: realtime, extraTimeToChange: extraTimeToChange)
        let stops = self.db.stopTimes.byTripID(tripId) ?? []
        let visits = planner.visits(stops, on: day, live: live)
        // The last one, because a train that turns around at SFO stops there twice and leaves from the second
        guard let start = visits.lastIndex(where: { $0.stop.stopId == station }), start + 1 < visits.count else { return nil }
        func ride(to end: Int) -> [Connection] {
            (start..<end).map { index in
                Connection(start: visits[index].stop, end: visits[index + 1].stop, tripId: tripId, routeId: trip.routeId, day: day,
                           startDelay: visits[index].departureDelay, endDelay: visits[index + 1].arrivalDelay)
            }
        }
        // The train may skip that station, and then it is the one after. Not one that it has already been to
        let earliest = next.flatMap { next in stops.first { $0.stopId == next && $0.stopSequence > visits[start].stop.stopSequence } }?.stopSequence ?? 0
        guard let first = visits.indices.first(where: { $0 > start && visits[$0].stop.stopSequence >= earliest }) else { return nil }
        if let end = visits.indices[first...].first(where: { visits[$0].stop.stopId == destination }) { return ride(to: end) }
        
        let timetable = TripPlanner.Timetable(planner, from: Date(timeIntervalSinceReferenceDate: visits[first].arrival),
                                              to: Date(timeIntervalSinceReferenceDate: visits[visits.count - 1].arrival))
        var best: [Connection]?
        for index in visits.indices[first...] where visits[index].stop.dropOffType != .noDropOffAvailable {
            let arrival = Date(timeIntervalSinceReferenceDate: visits[index].arrival)
            // Every other way takes longer from here on
            if let end = best?.last?.expectedEndTime, arrival >= end { break }
            let onward = planner.trips(from: visits[index].stop.stopId, to: destination, at: arrival, backwards: false, count: 1,
                                       arriving: .init(tripId: tripId, day: day, routeID: trip.routeId, visit: visits[index]), timetable: timetable)
            guard let rest = onward.first, let end = rest.last?.expectedEndTime else { continue }
            if end < best?.last?.expectedEndTime ?? .distantFuture { best = ride(to: index) + rest }
        }
        return best
    }
    
    /// The last trips that arrive by a time, in time order.
    public func findPaths(from: Stop, to: Stop, arriveBy: Date, count: Int = 5, realtime: RealtimeUpdates? = nil, extraTimeToChange: TimeInterval = 0) async -> [[Connection]] {
        TripPlanner(db: self.db, realtime: realtime, extraTimeToChange: extraTimeToChange).trips(from: from.stopId, to: to.stopId, at: arriveBy, backwards: true, count: count)
    }
}

public enum ArrivalGTFSError: Error {
    case failedToBuild
    case failedToReadPrebuiltData
}
public func print(trip: [Connection]) {
    guard trip.count >= 1 else {
        return
    }
    print("-------STARTING TRIP at \(trip.first!.startTime.bayTime) with \(trip.count) LEGS arrives at \(trip.last!.endTime.bayTime)--------")
    trip.forEach({con in
        print(con.description)
    })
    print("-------ENDING TRIP with \(trip.count) LEGS--------")
}
