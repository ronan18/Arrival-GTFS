import Foundation

/// Somewhere on Earth.
public struct LivePlace: Codable, Hashable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
    /// Meters east and north of another place. The Bay Area is small enough to be flat.
    func offset(from origin: LivePlace) -> (x: Double, y: Double) {
        ((longitude - origin.longitude) * 111_320 * cos(origin.latitude * .pi / 180), (latitude - origin.latitude) * 110_574)
    }
    public func distance(to other: LivePlace) -> Double {
        let (x, y) = other.offset(from: self)
        return (x * x + y * y).squareRoot()
    }
}

/// Where a phone was. This never leaves it. See `RideReport` and `RideStretch` for what can.
public struct LiveSpot: Codable, Equatable, Sendable {
    public let place: LivePlace
    /// In meters.
    public let accuracy: Double
    /// A Unix time.
    public let time: Int
    /// In m/s. Nil if the phone doesn't know.
    public let speed: Double?
    public init(place: LivePlace, accuracy: Double, time: Int, speed: Double? = nil) {
        self.speed = speed
        self.place = place
        self.accuracy = accuracy
        self.time = time
    }
}

/// A train that someone could be on, from the station they left to its last stop.
public struct LiveRun: Sendable {
    public let leg: LiveTripPlan.Leg
    public let train: LiveTrain?
    public init(leg: LiveTripPlan.Leg, train: LiveTrain?) {
        self.leg = leg
        self.train = train
    }
    /// The first station where someone on it can still get off, or nil if it hasn't left yet.
    public func nextStation(at now: Int) -> String? {
        let visits = leg.visits(train: train, at: now)
        guard visits[0].hasLeft else { return nil }
        return visits.firstIndex { !$0.hasLeft }.map { leg.stops[$0].station }
    }
}

/// Works out which train someone got on, by comparing where they are with where each train should be by now.
///
/// It would rather say nothing than be wrong, because phones rarely know where they are in BART's tunnels: the location is
/// vague, old, or stuck at the last station. So it has to see the same thing twice, some time apart, and the more it matters
/// the more exact the location has to be. Seeing nothing for a while in between is fine.
public struct TripFollower: Sendable {
    public enum Finding: Hashable, Sendable {
        /// On the train that was planned.
        case boarded
        /// Still at the station, although the train is well on its way.
        case missed
        /// On another train.
        case other(trip: String, day: String)
    }

    /// Whether they have been at the station since starting to wait. Without that, someone driving there along the tracks
    /// could look like they're on a train.
    public private(set) var wasAtStation = false
    /// Whether they could have been, going by a vague location. Underground that can be all there is.
    private var maybeAtStation = false
    private var suspected: Finding?
    private var since = 0
    /// The first location that said so.
    private var first: LiveSpot?

    public init() {}

    /// - Parameter run: the planned train, from the station to its last stop.
    /// - Parameter others: every other train that left the station recently, or will soon.
    public mutating func look(_ spot: LiveSpot, planned run: LiveRun, others: [LiveRun], places: [String: LivePlace], at now: Int) -> Finding? {
        guard spot.accuracy >= 0, spot.accuracy <= 2000, now - spot.time <= 45, let station = places[run.leg.from.station] else { return nil }
        let away = spot.place.distance(to: station)
        if away <= 300 + spot.accuracy { maybeAtStation = true }
        guard spot.accuracy <= 1000 else { return nil }
        guard let found = find(spot, away: away, run: run, others: others, places: places, at: now) else {
            suspected = nil
            return nil
        }
        if found != suspected {
            (suspected, since, first) = (found, now, spot)
            return nil
        }
        // Being on the planned train changes nothing, but the rest is worse to get wrong
        guard now - since >= (found == .boarded ? 15 : wasAtStation ? 40 : 90) else { return nil }
        // The same location can come in again and again. That's still only one
        if found != .boarded, let first {
            guard spot.time - first.time >= 20 else { return nil }
            // Underground, phones can also go on saying the last place they knew as if it was new. One that is really there moves by a meter now and then
            if found == .missed, run.leg.stops.count > 1, BARTTracks.isTunnel(from: run.leg.stops[0].station, to: run.leg.stops[1].station), spot.place == first.place { return nil }
        }
        return found
    }

    private mutating func find(_ spot: LiveSpot, away: Double, run: LiveRun, others: [LiveRun], places: [String: LivePlace], at now: Int) -> Finding? {
        if away <= 300 + min(spot.accuracy, 150) {
            // A phone that lost its location in a tunnel can seem to still be at the station
            guard spot.accuracy <= 100 else { return nil }
            wasAtStation = true
            // Only if BART said when it would leave. Going by the schedule alone, it could just be late
            guard run.train?.stops[run.leg.from.station]?.departs != nil, run.leg.visits(train: run.train, at: now)[0].hasLeft,
                  let train = Track(run, places: places).place(at: now), let station = places[run.leg.from.station],
                  train.distance(to: station) > 900 else { return nil }
            return .missed
        }
        guard wasAtStation || maybeAtStation, away > 800 + spot.accuracy else { return nil }
        // How many seconds each train would be from here
        let planned = Track(run, places: places).difference(from: spot, at: now) ?? .infinity
        let fits = others.compactMap { run in Track(run, places: places).difference(from: spot, at: now).map { (run.leg, $0) } }.sorted { $0.1 < $1.1 }
        guard let best = fits.first, best.1 < min(120, planned - 90) else { return planned < 180 ? .boarded : nil }
        // Two trains close together can't be told apart
        guard spot.accuracy <= 300, fits.count < 2 || fits[1].1 - best.1 >= 45 else { return nil }
        return .other(trip: best.0.trip, day: best.0.day)
    }

    /// A train's way, as straight lines between its stations.
    private struct Track {
        let points: [(place: LivePlace, arrives: Double, departs: Double)]

        init(_ run: LiveRun, places: [String: LivePlace]) {
            let stops = run.leg.stops, train = run.train
            // BART says nothing more about the stops a train has left, so what it says about the next one has to do for them
            let first = stops.firstIndex { train?.stops[$0.station]?.arrives != nil || train?.stops[$0.station]?.departs != nil }
            let early = first.map { index -> Int in
                let live = train?.stops[stops[index].station]
                return live?.arrives.map { $0 - stops[index].arrives } ?? (live?.departs ?? stops[index].departs) - stops[index].departs
            } ?? 0
            let visits = run.leg.visits(train: train, at: 0)
            points = stops.indices.compactMap { index in
                guard let place = places[stops[index].station] else { return nil }
                let shift = index < first ?? 0 ? early : 0
                return (place, Double(visits[index].arrives + shift), Double(visits[index].departs + shift))
            }
        }
        /// Where the train should be. Nil once it has got to its last stop.
        func place(at now: Int) -> LivePlace? {
            let now = Double(now)
            guard let first = points.first, now > first.departs else { return points.first?.place }
            for (a, b) in zip(points, points.dropFirst()) where now < b.departs {
                let part = min(1, max(0, (now - a.departs) / max(1, b.arrives - a.departs)))
                return LivePlace(latitude: a.place.latitude + (b.place.latitude - a.place.latitude) * part,
                                 longitude: a.place.longitude + (b.place.longitude - a.place.longitude) * part)
            }
            return points.last?.place
        }
        /// How many seconds before or after now the train is at a spot. Nil if it doesn't go there, or hasn't left yet.
        func difference(from spot: LiveSpot, at now: Int) -> Double? {
            guard let first = points.first, first.departs <= Double(now) + 60 else { return nil }
            var best: Double?
            for (index, (a, b)) in zip(points, points.dropFirst()).enumerated() {
                let (bx, by) = b.place.offset(from: a.place), (x, y) = spot.place.offset(from: a.place)
                let length = max(1, bx * bx + by * by)
                let part = min(1, max(0, (x * bx + y * by) / length))
                let (dx, dy) = (x - bx * part, y - by * part)
                let aside = (dx * dx + dy * dy).squareRoot()
                // The tracks curve between stations
                guard aside < 1500 + spot.accuracy else { continue }
                // Leaving the station some other way than along the tracks isn't being on a train
                if index == 0, aside > part * length.squareRoot() { continue }
                let time = a.departs + (b.arrives - a.departs) * part
                let difference = abs(Double(spot.time) - time) + aside / 25
                best = min(best ?? .infinity, difference)
            }
            return best
        }
    }
}
