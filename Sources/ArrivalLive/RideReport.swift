import Foundation

/// Where a train is right now, by a phone on it. The server uses it for a few minutes to improve everyone's times, and keeps it to check how
/// good that was.
public struct RideReport: Codable, Equatable, Sendable {
    /// Made up for this stretch, to tell two phones on a train apart. The next stretch has another one.
    public let id: UUID
    public let trip: String
    /// The day of service, such as "20261225".
    public let day: String
    public let from: String
    public let to: String
    /// A Unix time.
    public let time: Int
    /// Meters from the first station.
    public let along: Int
    /// In m/s.
    public let speed: Int?
    /// Whether it stands still between the two.
    public let isHeld: Bool
    /// How old one can be when it gets to the server, in seconds.
    public static let oldest = 90
    /// How often to send one, in seconds.
    public static let pace = 30

    public init(id: UUID, trip: String, day: String, from: String, to: String, time: Int, along: Int, speed: Int?, isHeld: Bool) {
        (self.id, self.trip, self.day, self.from, self.to) = (id, trip, day, from, to)
        (self.time, self.along, self.speed, self.isHeld) = (time, along, speed, isHeld)
    }
}

/// What one kind of copy of the app does with where people are on their trips.
public struct RideUse: Codable, Equatable, Sendable {
    /// Sends where trains are.
    public var collects: Bool
    /// Shows someone times by where their own phone is.
    public var own: Bool
    /// Shows times by where other people's phones are.
    public var shared: Bool
    public init(collects: Bool, own: Bool, shared: Bool) { (self.collects, self.own, self.shared) = (collects, own, shared) }
    public static let none = RideUse(collects: false, own: false, shared: false)
}

/// What the app gets from the server about that.
public struct RideSettings: Codable, Equatable, Sendable {
    public var use: RideUse
    /// How long trains usually take between two stations, in seconds, such as "ROCK-ORIN".
    public var usual: [String: Int]
    /// How long the app can go by it without hearing from the server, in seconds. After that everything is off.
    public static let lasts = 7 * 24 * 60 * 60
    public init(use: RideUse, usual: [String: Int] = [:]) { (self.use, self.usual) = (use, usual) }
    public static let none = RideSettings(use: .none)
}

/// How much later than expected a train gets to its next stops, by the phones on it.
public struct RideShift: Codable, Equatable, Sendable {
    /// In seconds, by station. Less than 0 when it's sooner.
    public var stops: [String: Int]
    /// How many phones say so.
    public var phones: Int
    /// The most it can be with one phone, either way, and later with more that agree.
    public static let most = 60, mostTogether = 180
    public init(stops: [String: Int], phones: Int) { (self.stops, self.phones) = (stops, phones) }
}

/// What the app expected for one stop of a train, with and without knowing where the phone is. The server knows when the train really was
/// there. Sent for every stop on the way, so that nothing says where someone got off.
public struct RideScore: Codable, Equatable, Sendable {
    public struct Look: Codable, Equatable, Sendable {
        /// When this was, as a Unix time.
        public let made: Int
        /// When the train would get there, without and with the location.
        public let base: Int
        public let own: Int
        /// Whether there was a good location right then. If not, it was carried on from the last one.
        public let isGood: Bool
        public init(made: Int, base: Int, own: Int, isGood: Bool) { (self.made, self.base, self.own, self.isGood) = (made, base, own, isGood) }
    }
    public let id: UUID
    public let trip: String
    public let day: String
    public let station: String
    /// The first look from 3, 2 and 1 minutes ahead.
    public let looks: [Look]
    /// When the app would have said that it's time to get off here.
    public let alertBase: Int?
    public let alertOwn: Int?
    /// Whether the times without this phone's location already had other phones' in them. Then it can't tell what the location is good for.
    public let isShared: Bool?
    /// How far ahead to look, in seconds.
    public static let ahead = [180, 120, 60]
    public init(id: UUID = UUID(), trip: String, day: String, station: String, looks: [Look], alertBase: Int?, alertOwn: Int?, isShared: Bool? = nil) {
        self.isShared = isShared
        (self.id, self.trip, self.day, self.station) = (id, trip, day, station)
        (self.looks, self.alertBase, self.alertOwn) = (looks, alertBase, alertOwn)
    }
}

/// Makes those during a trip, also while the location isn't used for anything that's shown.
public struct RideScorer: Sendable {
    private struct Stop: Sendable {
        var looks: [Int: RideScore.Look] = [:]
        var alertBase: Int?, alertOwn: Int?, isShared = false
        /// Whether there was a location to go by at any time. Without one there's nothing to compare.
        var isLocated = false
        /// When it would say so, for a trip that is over just before.
        var plannedBase = 0, plannedOwn = 0
    }
    public let leg: LiveTripPlan.Leg
    private var stops: [Int: Stop] = [:]
    public init(leg: LiveTripPlan.Leg) { self.leg = leg }

    /// Call every few seconds while riding.
    /// - Parameters:
    ///   - own: with the location, or the same as `base` when there is nothing to go by.
    ///   - isGood: whether there is a good location right now.
    ///   - isLocated: whether `own` goes by a location at all, also by one from before.
    ///   - isShared: whether `base` has what other phones say in it.
    /// - Returns: what is finished, for stops that the train has left.
    public mutating func look(base: [LiveTripPlan.Visit], own: [LiveTripPlan.Visit], isGood: Bool, isLocated: Bool, isShared: Bool = false, at now: Int) -> [RideScore] {
        guard base.count == leg.stops.count, own.count == base.count else { return [] }
        for index in Set([base, own].compactMap { visits in visits.indices.dropFirst().first { !visits[$0].hasLeft } }) where !base[index].isSkipped {
            var stop = stops[index] ?? Stop()
            if isShared { stop.isShared = true }
            if isLocated { stop.isLocated = true }
            for ahead in RideScore.ahead where stop.looks[ahead] == nil && min(base[index].arrives, own[index].arrives) - now <= ahead {
                // Only what was seen coming
                if max(base[index].arrives, own[index].arrives) - now > ahead - 60 { stop.looks[ahead] = .init(made: now, base: base[index].arrives, own: own[index].arrives, isGood: isGood) }
            }
            (stop.plannedBase, stop.plannedOwn) = (LiveTripPlan.arriving(Array(base[...index])), LiveTripPlan.arriving(Array(own[...index])))
            func alert(_ visits: [LiveTripPlan.Visit]) -> Bool { visits[index - 1].hasLeft && now >= LiveTripPlan.arriving(Array(visits[...index])) }
            if stop.alertBase == nil, alert(base) { stop.alertBase = now }
            if stop.alertOwn == nil, alert(own) { stop.alertOwn = now }
            stops[index] = stop
        }
        return take { base[$0].hasLeft && own[$0].hasLeft }
    }
    /// Call when the train or the trip is over.
    public mutating func finish() -> [RideScore] { take { _ in true } }

    private mutating func take(_ isOver: (Int) -> Bool) -> [RideScore] {
        let done = stops.filter { isOver($0.key) }
        for index in done.keys { stops[index] = nil }
        return done.sorted { $0.key < $1.key }.filter { !$0.value.looks.isEmpty && $0.value.isLocated }.map { index, stop in
            RideScore(trip: leg.trip, day: leg.day, station: leg.stops[index].station,
                      looks: RideScore.ahead.compactMap { stop.looks[$0] }, alertBase: stop.alertBase ?? stop.plannedBase, alertOwn: stop.alertOwn ?? stop.plannedOwn, isShared: stop.isShared ? true : nil)
        }
    }
}
