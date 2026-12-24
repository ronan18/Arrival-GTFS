import Foundation

/// How close times were on one day, with and without knowing where phones were. Next to when phones above ground saw the train stop, or else when
/// BART's feed says that it was there.
public struct RideDay: Codable, Equatable, Sendable {
    /// How far off arrivals were in seconds, all added up.
    public struct Tally: Codable, Equatable, Sendable {
        public var count = 0, base = 0, own = 0
        /// How often the train was there over 30 seconds before the time given with the location.
        public var early = 0
        /// How often each of them was off by over `far`. An average can hide those.
        public var baseFar = 0, ownFar = 0
        /// In seconds.
        public static let far = 120
        public init() {}
        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            (count, base, own) = (try values.decode(Int.self, forKey: .count), try values.decode(Int.self, forKey: .base), try values.decode(Int.self, forKey: .own))
            early = try values.decode(Int.self, forKey: .early)
            // The first days didn't have these
            (baseFar, ownFar) = (try values.decodeIfPresent(Int.self, forKey: .baseFar) ?? 0, try values.decodeIfPresent(Int.self, forKey: .ownFar) ?? 0)
        }
        public mutating func add(base: Int, own: Int, actual: Int) {
            count += 1
            self.base += abs(base - actual)
            self.own += abs(own - actual)
            if own - actual > 30 { early += 1 }
            if abs(base - actual) > Self.far { baseFar += 1 }
            if abs(own - actual) > Self.far { ownFar += 1 }
        }
        public static func + (a: Tally, b: Tally) -> Tally {
            var sum = a
            (sum.count, sum.base, sum.own, sum.early) = (a.count + b.count, a.base + b.base, a.own + b.own, a.early + b.early)
            (sum.baseFar, sum.ownFar) = (a.baseFar + b.baseFar, a.ownFar + b.ownFar)
            return sum
        }
        /// How much closer it was with the location, as a share. Less than 0 when it was further off.
        public var gain: Double { base > 0 ? 1 - Double(own) / Double(base) : 0 }
    }
    /// How often the app said in time that it's time to get off, and how often too late or never.
    public struct Alerts: Codable, Equatable, Sendable {
        public var count = 0, baseGood = 0, ownGood = 0, baseLate = 0, ownLate = 0
        /// How long before the train gets in is right, in seconds.
        public static let right = 20...75
        public init() {}
        public mutating func add(base: Int?, own: Int?, actual: Int) {
            count += 1
            if base.map({ Self.right.contains(actual - $0) }) == true { baseGood += 1 }
            if own.map({ Self.right.contains(actual - $0) }) == true { ownGood += 1 }
            if base ?? .max > actual { baseLate += 1 }
            if own ?? .max > actual { ownLate += 1 }
        }
        public static func + (a: Alerts, b: Alerts) -> Alerts {
            var sum = a
            (sum.count, sum.baseGood, sum.ownGood) = (a.count + b.count, a.baseGood + b.baseGood, a.ownGood + b.ownGood)
            (sum.baseLate, sum.ownLate) = (a.baseLate + b.baseLate, a.ownLate + b.ownLate)
            return sum
        }
    }
    /// For whoever has the phone, apart for trains above ground and in tunnels.
    public struct Own: Codable, Equatable, Sendable {
        public var times = Tally(), alerts = Alerts()
        /// How many trains that is from. One ride gives many numbers, which are all good or bad together.
        public var trains = 0
        public init() {}
        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            (times, alerts) = (try values.decode(Tally.self, forKey: .times), try values.decode(Alerts.self, forKey: .alerts))
            trains = try values.decodeIfPresent(Int.self, forKey: .trains) ?? 0
        }
        public static func + (a: Own, b: Own) -> Own {
            var sum = Own()
            (sum.times, sum.alerts, sum.trains) = (a.times + b.times, a.alerts + b.alerts, a.trains + b.trains)
            return sum
        }
    }
    /// Such as "20261225".
    public let day: String
    /// How many stretches between two stations phones saw, and of how many trains.
    public var stretches = 0, trains = 0
    public var above = Own(), tunnels = Own()
    /// For everyone else, by the reports of phones on a train: what someone waiting at any of its next stops would have seen, for each of `ahead`.
    /// Only where it changes something.
    public var waiting = ahead.map { _ in Tally() }
    /// How many trains `waiting` is from.
    public var sharedTrains = 0
    /// How many arrivals phones saw above ground, and how much later than BART's they were in seconds, all added up. Those count instead of BART's.
    public var seen = 0, seenLater = 0
    /// How long before the train gets there, in seconds.
    public static let ahead = [60, 180, 300, 600]
    public var shared: Tally { waiting.reduce(.init()) { $0 + $1 } }
    public init(day: String) { self.day = day }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        day = try values.decode(String.self, forKey: .day)
        (stretches, trains) = (try values.decode(Int.self, forKey: .stretches), try values.decode(Int.self, forKey: .trains))
        (above, tunnels) = (try values.decode(Own.self, forKey: .above), try values.decode(Own.self, forKey: .tunnels))
        sharedTrains = try values.decodeIfPresent(Int.self, forKey: .sharedTrains) ?? 0
        (seen, seenLater) = (try values.decodeIfPresent(Int.self, forKey: .seen) ?? 0, try values.decodeIfPresent(Int.self, forKey: .seenLater) ?? 0)
        // The first days only had it for the next stop, which says nothing about people further away
        if let known = try values.decodeIfPresent([Tally].self, forKey: .waiting), known.count == Self.ahead.count { waiting = known }
    }
}

/// Whether that is good enough for the App Store.
public struct RideReview: Equatable, Sendable {
    /// How many days and stretches it takes to say anything, and how many days back count.
    public static let days = 7, enough = 300, window = 14
    /// How many different trains it takes, so that it isn't about the rides of one person. Own trips need half of that above ground, and half in tunnels.
    public static let trains = 100
    /// How many times it takes for each of `RideDay.ahead`.
    public static let enoughEach = 50
    /// How much closer it has to be.
    public static let own = 0.1, shared = 0.03

    public let above: RideDay.Own, tunnels: RideDay.Own, shared: RideDay.Tally
    /// `shared` for each of `RideDay.ahead`.
    public let waiting: [RideDay.Tally]
    public let ownPasses: Bool, sharedPasses: Bool

    public init(_ days: [RideDay]) {
        let days = days.sorted { $0.day < $1.day }.suffix(Self.window)
        above = days.reduce(.init()) { $0 + $1.above }
        tunnels = days.reduce(.init()) { $0 + $1.tunnels }
        shared = days.reduce(.init()) { $0 + $1.shared }
        waiting = RideDay.ahead.indices.map { index in days.reduce(.init()) { $0 + ($1.waiting.indices.contains(index) ? $1.waiting[index] : .init()) } }
        ownPasses = days.count { $0.above.times.count + $0.tunnels.times.count > 0 } >= Self.days && [above, tunnels].allSatisfy {
            $0.alerts.count >= Self.enough / 2 && $0.trains >= Self.trains / 2 && $0.times.ownFar <= $0.times.baseFar && $0.times.gain >= Self.own && $0.alerts.ownGood > $0.alerts.baseGood && $0.alerts.ownLate <= $0.alerts.baseLate
        }
        let used = days.filter { $0.shared.count > 0 }
        sharedPasses = used.count >= Self.days && shared.count >= Self.enough && days.reduce(0, { $0 + $1.sharedTrains }) >= Self.trains && shared.ownFar <= shared.baseFar && shared.gain >= Self.shared
            // Closer to the train can't make up for being worse further away
            && waiting.allSatisfy { $0.count >= Self.enoughEach && $0.gain >= 0 }
            && used.count { $0.shared.gain > 0 } * 3 >= used.count * 2 && Double(shared.early) <= Double(shared.count) * PredictionReview.earliest
    }
}

/// What the admin app shows about that.
public struct RideStatus: Codable, Equatable, Sendable {
    /// By channel, such as "testflight": what is turned on, and what the app is really told. In the App Store that's less until it's good enough.
    public var asked: [String: RideUse]
    public var used: [String: RideUse]
    /// The server's settings turn it off for everyone.
    public var isStopped: Bool
    /// Trains that phones are reporting right now, and how many of those have other times because of that.
    public var trainsNow: Int
    public var shiftedNow: Int
    public var days: [RideDay]
    public init(asked: [String: RideUse], used: [String: RideUse], isStopped: Bool, trainsNow: Int, shiftedNow: Int, days: [RideDay]) {
        (self.asked, self.used, self.isStopped, self.trainsNow, self.shiftedNow, self.days) = (asked, used, isStopped, trainsNow, shiftedNow, days)
    }
}
public struct RideSwitch: Codable, Equatable, Sendable {
    public var channel: UsageChannel
    public var use: RideUse
    public init(channel: UsageChannel, use: RideUse) { (self.channel, self.use) = (channel, use) }
}
