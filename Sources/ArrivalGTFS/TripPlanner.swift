import Foundation

/// What BART says is happening now, for planning around delays.
public struct RealtimeUpdates: Sendable {
    public struct Delay: Equatable, Sendable {
        public let arrival: TimeInterval
        public let departure: TimeInterval
        public init(arrival: TimeInterval, departure: TimeInterval) {
            self.arrival = arrival
            self.departure = departure
        }
    }

    /// Any time on the day of service these are for. BART uses the same trip ids every day.
    public var day: Date
    /// By `StopTime.id`. A delay also counts for the stops after it that have none of their own.
    public var delays: [String: Delay]
    /// `StopTime.id`s of stops that trains will pass without stopping.
    public var skippedStops: Set<String>
    public var cancelledTrips: Set<String>
    /// The platforms trains are really using, by `StopTime.id`. Changing trains can take longer because of one.
    public var platforms: [String: String]

    public init(day: Date = Date(), delays: [String: Delay] = [:], skippedStops: Set<String> = [],
                cancelledTrips: Set<String> = [], platforms: [String: String] = [:]) {
        self.day = day
        self.delays = delays
        self.skippedStops = skippedStops
        self.cancelledTrips = cancelledTrips
        self.platforms = platforms
    }
}

/// Finds trips with the connection scan algorithm: go through every hop between two stations in time
/// order, keeping the best ways to reach each station so far.
///
/// More than one way is kept for each station, because the first train to get there isn't always the best one
/// to arrive on: how long it takes to change depends on the trains and platforms.
///
/// "Arrive by" trips are found by the same scan run backwards in time, from the destination to the origin.
struct TripPlanner {
    /// A train going from one station to the next.
    ///
    /// There are thousands of these to sort and go through, so what they share stays in `run`.
    struct Hop {
        let run: Run
        /// Where in the run's visits this starts. It ends at the one after.
        let position: Int
        let tripKey: Int
        let isLive: Bool
        // As the scan sees it. When arriving by a time, stations are swapped and times are negated.
        let from: String
        let to: String
        let canBoard: Bool
        let canAlight: Bool
        let departure: TimeInterval
        let arrival: TimeInterval
        let order: Int

        var start: StopTime { run.visits[position].stop }
        var end: StopTime { run.visits[position + 1].stop }
        var startDelay: TimeInterval { run.visits[position].departureDelay }
        var endDelay: TimeInterval { run.visits[position + 1].arrivalDelay }
        var startPlatform: String { run.visits[position].platform }
        var endPlatform: String { run.visits[position + 1].platform }
        var routeID: String { run.routeID }
        var day: ServiceDay { run.day }
    }

    /// The hops for searches that start at different times during a ride. Finding and sorting them takes most of the time
    /// of a search, so they are only looked up once.
    final class Timetable {
        private let planner: TripPlanner
        private let start: Date
        private let length: TimeInterval
        private var known: [TimeInterval: [Hop]] = [:]

        /// - Parameter start: the earliest that any of the searches starts, and `end` is the latest.
        init(_ planner: TripPlanner, from start: Date, to end: Date) {
            self.planner = planner
            self.start = start
            self.length = max(0, end.timeIntervalSince(start))
        }

        /// Every hop within `window` of any of the searches.
        func hops(window: TimeInterval) -> [Hop] {
            if let hops = known[window] { return hops }
            let hops = planner.hops(around: start, backwards: false, window: length + window)
            known[window] = hops
            return hops
        }
    }

    /// A train running on a day.
    final class Run {
        let day: ServiceDay
        let routeID: String
        let visits: [Visit]

        init(day: ServiceDay, routeID: String, visits: [Visit]) {
            self.day = day
            self.routeID = routeID
            self.visits = visits
        }
    }

    /// A way to reach a station: one ride, and how its first station was reached.
    private struct Reached {
        let arrival: TimeInterval
        let rides: Int
        let slack: TimeInterval
        let board: Int
        let alight: Int
        let previous: Int?
    }

    /// The best way found to be on a train.
    private struct Aboard {
        let board: Int
        let previous: Int?
        let rides: Int
        /// Time to spare at the tightest change so far.
        let slack: TimeInterval
    }

    private struct Change: Hashable {
        let fromPlatform: String
        let toPlatform: String
        let fromRoute: String
        let toRoute: String
    }

    /// Someone getting off a train, who still has to get to the next one.
    struct Arriving {
        let tripId: String
        let day: ServiceDay
        let routeID: String
        let visit: Visit
    }

    /// Platforms on the same island, where changing trains is only a walk across. Going between any others can mean
    /// taking the stairs down and up again. BART's schedule doesn't say which these are.
    private static let islands: [String: Int] = {
        let islands = [["K10-1", "K10-3"], ["K20-1", "K20-3"], ["K30-1", "K30-3"], ["K30-2", "K30-4"],
                       ["A10-1", "A10-2"], ["A30-1", "A30-2"], ["A50-1", "A50-2"], ["Y10-1", "Y10-2", "Y10-3"]]
        return Dictionary(uniqueKeysWithValues: islands.enumerated().flatMap { index, platforms in platforms.map { ($0, index) } })
    }()
    /// The least time to get to a platform that isn't on the same island.
    static let timeBetweenIslands: TimeInterval = 2 * 60

    /// No trip on BART needs this many. It keeps odd data from producing absurd ones.
    static let maximumRides = 5
    /// Trains that are later than this aren't looked for.
    static let longestDelay: TimeInterval = 3 * 60 * 60
    /// How far ahead a station's board looks. Less than a day, so the same train can't be listed twice.
    static let longestBoardSearch: TimeInterval = 14 * 60 * 60
    /// Time to spare beyond this makes a change no safer.
    private static let ampleSlack: TimeInterval = 5 * 60

    let db: GTFSDB
    let realtime: RealtimeUpdates?
    /// Added to how long it takes to get to a platform that isn't on the same island, for someone who needs longer.
    let extraTimeToChange: TimeInterval
    private let changes: [Change: TimeInterval]

    init(db: GTFSDB, realtime: RealtimeUpdates? = nil, extraTimeToChange: TimeInterval = 0) {
        self.db = db
        self.realtime = realtime
        self.extraTimeToChange = max(0, extraTimeToChange)
        self.changes = Dictionary(db.transfers.all.map { transfer in
            (Change(fromPlatform: transfer.fromPlatformId, toPlatform: transfer.toPlatformId,
                    fromRoute: transfer.fromRouteID, toRoute: transfer.toRouteID),
             transfer.transferType == .transferNotPossible ? .infinity : TimeInterval(transfer.minTransferTime ?? 0))
        }, uniquingKeysWith: max)
    }

    /// - Parameter backwards: find trips that arrive by `time`, latest first, instead of ones that leave after it.
    /// - Parameter arriving: the train someone gets off at `from`, to leave enough time to change. Only when not `backwards`.
    /// - Parameter timetable: hops to use again, if it covers `time`. Only when not `backwards`.
    /// - Returns: up to `count` trips in time order. None is beaten by another that leaves no sooner, arrives no
    ///   later and has no more changes.
    func trips(from: String, to: String, at time: Date, backwards: Bool, count: Int,
               arriving: Arriving? = nil, timetable: Timetable? = nil) -> [[Connection]] {
        guard from != to, count > 0 else { return [] }
        // Usually a few hours is enough. Overnight or on a day without service, the next train can be much further away.
        for window in [4.0, 12.0, 36.0] {
            let hops = timetable?.hops(window: window * 3600) ?? self.hops(around: time, backwards: backwards, window: window * 3600)
            let found = trips(in: hops, from: from, to: to, at: time, backwards: backwards, count: count, arriving: arriving)
            if !found.isEmpty { return found }
        }
        return []
    }

    private func trips(in hops: [Hop], from: String, to: String, at time: Date, backwards: Bool,
                       count: Int, arriving: Arriving?) -> [[Connection]] {
        let origin = backwards ? to : from
        let destination = backwards ? from : to
        var earliest = (backwards ? -1 : 1) * time.timeIntervalSinceReferenceDate

        var found: [(arrival: TimeInterval, rides: [ClosedRange<Int>])] = []
        while true {
            guard let trip = bestTrip(in: hops, from: origin, to: destination, at: earliest, backwards: backwards, arriving: arriving) else {
                break
            }
            // Any that arrive no sooner are pointless if this one leaves later without more changes
            while let last = found.last, last.arrival >= trip.arrival, last.rides.count >= trip.rides.count {
                found.removeLast()
            }
            if found.count == count { break }
            found.append(trip)
            earliest = hops[trip.rides[0].lowerBound].departure + 1
        }

        let trips = found.map { trip in
            let connections = trip.rides.flatMap { ride -> [Connection] in
                let key = hops[ride.lowerBound].tripKey
                return ride.filter { hops[$0].tripKey == key }.map { index in
                    let hop = hops[index]
                    return Connection(start: hop.start, end: hop.end, tripId: hop.start.tripId, routeId: hop.routeID,
                                      day: hop.day, startDelay: hop.startDelay, endDelay: hop.endDelay)
                }
            }
            return backwards ? connections.reversed() : connections
        }
        return backwards ? trips.reversed() : trips
    }

    /// The trip that arrives soonest when leaving at or after `earliest`. Of those, the one with the fewest
    /// changes, then the one whose tightest change has the most time to spare.
    private func bestTrip(in hops: [Hop], from origin: String, to destination: String, at earliest: TimeInterval,
                          backwards: Bool, arriving: Arriving?) -> (arrival: TimeInterval, rides: [ClosedRange<Int>])? {
        var reached: [Reached] = []
        var ways: [String: [Int]] = [:]
        var aboard: [Int: Aboard] = [:]
        var best: Int?

        // Hops are sorted, so skip straight to the first that hasn't left
        var low = 0, high = hops.count
        while low < high {
            let middle = (low + high) / 2
            if hops[middle].departure < earliest { low = middle + 1 } else { high = middle }
        }

        for index in low..<hops.count {
            let hop = hops[index]
            if let best, hop.departure > reached[best].arrival { break }

            if hop.canBoard {
                if hop.from == origin {
                    let spare = arriving.map { spareTime(from: $0, to: hop) } ?? Self.ampleSlack
                    // Waiting for a train beats going to meet it somewhere else first
                    if aboard[hop.tripKey].map({ $0.rides > 1 }) ?? true, spare >= 0 {
                        aboard[hop.tripKey] = Aboard(board: index, previous: nil, rides: 1, slack: min(spare, Self.ampleSlack))
                    }
                } else {
                    // Even when already aboard, getting on here instead can mean fewer changes or a safer one
                    for way in ways[hop.from] ?? [] {
                        let here = reached[way]
                        let ride = aboard[hop.tripKey]
                        guard here.rides < Self.maximumRides, hop.departure > here.arrival,
                              ride.map({ (here.rides + 1, -here.slack) < ($0.rides, -$0.slack) }) ?? true else { continue }
                        let arriving = hops[here.alight]
                        let spare = hop.departure - here.arrival
                            - (backwards ? timeToChange(from: hop, to: arriving) : timeToChange(from: arriving, to: hop))
                        let slack = min(spare, here.slack)
                        guard spare >= 0, Self.isSameNight(arriving.day, hop.day),
                              ride.map({ (here.rides + 1, -slack) < ($0.rides, -$0.slack) }) ?? true else { continue }
                        aboard[hop.tripKey] = Aboard(board: index, previous: way, rides: here.rides + 1, slack: slack)
                    }
                }
            }
            guard hop.canAlight, hop.to != origin, let ride = aboard[hop.tripKey] else { continue }

            let new = Reached(arrival: hop.arrival, rides: ride.rides, slack: ride.slack, board: ride.board,
                              alight: index, previous: ride.previous)
            if hop.to == destination {
                if let best, (reached[best].arrival, reached[best].rides, -reached[best].slack)
                    <= (new.arrival, new.rides, -new.slack) { continue }
                best = reached.count
                reached.append(new)
            } else {
                // Only another arrival by the same line at the same platform can make this one pointless
                let isBeaten = (ways[hop.to] ?? []).contains { way in
                    let other = reached[way], arriving = hops[other.alight]
                    return other.arrival <= new.arrival && other.rides <= new.rides && other.slack >= new.slack
                        && arriving.routeID == hop.routeID && arriving.isLive == hop.isLive && Self.isSameNight(arriving.day, hop.day)
                        && platform(of: arriving, backwards) == platform(of: hop, backwards)
                }
                if isBeaten { continue }
                ways[hop.to, default: []].append(reached.count)
                reached.append(new)
            }
        }

        guard let best else { return nil }
        var rides: [ClosedRange<Int>] = []
        var next: Int? = best
        while let step = next {
            rides.insert(reached[step].board...reached[step].alight, at: 0)
            next = reached[step].previous
        }
        return (reached[best].arrival, rides)
    }

    /// The platform where the scan gets off.
    private func platform(of hop: Hop, _ backwards: Bool) -> String {
        backwards ? hop.startPlatform : hop.endPlatform
    }

    /// Time left over when changing to a train. Negative if there isn't enough, or it is the same train.
    private func spareTime(from: Arriving, to: Hop) -> TimeInterval {
        guard to.start.tripId != from.tripId, Self.isSameNight(from.day, to.day) else { return -.infinity }
        return to.departure - from.visit.arrival
            - timeToChange(from: from.visit.platform, of: from.routeID, to: to.startPlatform, of: to.routeID, isLive: from.visit.isLive || to.isLive)
    }

    /// Whether someone can wait for a train at the station where another one took them. BART closes its stations between two
    /// days of service, so nobody can change to a train in the morning.
    private static func isSameNight(_ a: ServiceDay, _ b: ServiceDay) -> Bool { a.noon == b.noon }

    func timeToChange(from: Hop, to: Hop) -> TimeInterval {
        timeToChange(from: from.endPlatform, of: from.routeID, to: to.startPlatform, of: to.routeID, isLive: from.isLive || to.isLive)
    }

    /// How long it takes to change trains: BART's published time plus a margin, and enough to take the stairs if the
    /// platforms aren't next to each other. Infinite if it isn't possible.
    private func timeToChange(from fromPlatform: String, of fromRoute: String, to toPlatform: String, of toRoute: String,
                              isLive: Bool) -> TimeInterval {
        let published = changes[Change(fromPlatform: fromPlatform, toPlatform: toPlatform, fromRoute: fromRoute, toRoute: toRoute)]
            ?? changes[Change(fromPlatform: fromPlatform, toPlatform: toPlatform, fromRoute: "", toRoute: "")]
            ?? 60
        // Where BART lists 0, trains are scheduled to meet a minute apart. Live times move by a few seconds, which
        // doesn't break that
        let time = published + (isLive ? 30 : 60)
        // It also lists 0 between platforms that are on different levels or islands
        return Self.isSameIsland(fromPlatform, toPlatform) ? time : max(time, Self.timeBetweenIslands) + extraTimeToChange
    }

    private static func isSameIsland(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let island = islands[a] else { return false }
        return island == islands[b]
    }

    /// Every hop within `window` of `time`, in the order the scan needs.
    func hops(around time: Date, backwards: Bool, window: TimeInterval) -> [Hop] {
        let start = backwards ? time.addingTimeInterval(-window) : time
        let end = backwards ? time : time.addingTimeInterval(window)
        let liveDay = realtime.map { ServiceDay(containing: $0.day).gtfsDate }

        var hops: [Hop] = []
        var tripKey = 0
        for day in ServiceDay.days(from: start, to: end) {
            let services = db.activeServices(on: day)
            let live = day.gtfsDate == liveDay ? realtime : nil
            for trip in db.trips.all where services.contains(trip.serviceId) {
                tripKey += 1
                if live?.cancelledTrips.contains(trip.tripId) == true { continue }
                // Most trips are outside the window, so check the ends before every stop. Late trains may still be coming
                let leeway: TimeInterval = live == nil ? 0 : Self.longestDelay
                guard let ends = db.stopTimes.ends(ofTrip: trip.tripId),
                      let begins = day.date(at: ends.departure), begins <= end + leeway,
                      let finishes = day.date(at: ends.arrival), finishes >= start - leeway else {
                    continue
                }
                let run = Run(day: day, routeID: trip.routeId,
                              visits: self.visits(db.stopTimes.byTripID(trip.tripId) ?? [], on: day, live: live))
                for order in run.visits.indices.dropLast() {
                    let a = run.visits[order], b = run.visits[order + 1]
                    guard a.departure >= start.timeIntervalSinceReferenceDate,
                          b.arrival <= end.timeIntervalSinceReferenceDate else { continue }
                    // Trains that turn around at SFO have two stops there. People get off at the first and on at the second
                    let isTurning = a.stop.stopId == b.stop.stopId
                    let canBoard = !isTurning && a.stop.pickupType != .noPickupAvailable
                    let canAlight = !isTurning && b.stop.dropOffType != .noDropOffAvailable
                    hops.append(Hop(run: run, position: order, tripKey: tripKey, isLive: a.isLive || b.isLive,
                                    from: backwards ? b.stop.stopId : a.stop.stopId,
                                    to: backwards ? a.stop.stopId : b.stop.stopId,
                                    canBoard: backwards ? canAlight : canBoard, canAlight: backwards ? canBoard : canAlight,
                                    departure: backwards ? -b.arrival : a.departure,
                                    arrival: backwards ? -a.departure : b.arrival,
                                    order: backwards ? -order : order))
                }
            }
        }
        return hops.sorted { ($0.departure, $0.arrival, $0.order) < ($1.departure, $1.arrival, $1.order) }
    }

    /// A train stopping at a station, when it is expected to.
    struct Visit {
        let stop: StopTime
        /// The one the train really uses, if that is known.
        let platform: String
        let arrival: TimeInterval
        let departure: TimeInterval
        let arrivalDelay: TimeInterval
        let departureDelay: TimeInterval
        let isLive: Bool
    }

    /// The stops a train makes. Leaves out ones without a time, which GTFS allows, and ones it skips.
    /// - Parameter stops: a trip's stops in order.
    func visits(_ stops: [StopTime], on day: ServiceDay, live: RealtimeUpdates?) -> [Visit] {
        var visits: [Visit] = []
        var delay: TimeInterval?
        visits.reserveCapacity(stops.count)
        for stop in stops {
            let update = live?.delays[stop.id]
            let arrivalDelay = update?.arrival ?? delay ?? 0
            let departureDelay = update?.departure ?? delay ?? 0
            delay = update?.departure ?? delay
            guard live?.skippedStops.contains(stop.id) != true,
                  let arrives = day.date(at: stop.arrivalTime)?.timeIntervalSinceReferenceDate,
                  let departs = day.date(at: stop.departureTime)?.timeIntervalSinceReferenceDate else { continue }
            // Predictions for different stops can disagree, but a train can't go back in time
            let arrival = max(arrives + arrivalDelay, visits.last?.departure ?? -.infinity)
            let departure = max(departs + departureDelay, arrival)
            // A station on its own doesn't say which platform
            let platform = live?.platforms[stop.id].flatMap { $0 == stop.stopId ? nil : $0 } ?? stop.platformId
            visits.append(Visit(stop: stop, platform: platform, arrival: arrival, departure: departure, arrivalDelay: arrival - arrives,
                                departureDelay: departure - departs, isLive: delay != nil))
        }
        return visits
    }
}
