import Foundation

/// What is known about a train someone is following. All times are Unix times.
public struct LiveTrain: Codable, Hashable, Sendable {
    public struct Stop: Codable, Hashable, Sendable {
        /// When the train is expected, as BART said last.
        public var arrives: Int?
        public var departs: Int?
        /// Whether that is from BART's latest predictions. Once a train has left, BART says nothing more about the stop.
        public var isLive: Bool
        public var hasLeft: Bool
        public var isSkipped: Bool
        /// The platform's number.
        public var platform: String?

        public init(arrives: Int? = nil, departs: Int? = nil, isLive: Bool = false, hasLeft: Bool = false,
                    isSkipped: Bool = false, platform: String? = nil) {
            self.arrives = arrives
            self.departs = departs
            self.isLive = isLive
            self.hasLeft = hasLeft
            self.isSkipped = isSkipped
            self.platform = platform
        }
    }

    /// By station, such as "ROCK".
    public var stops: [String: Stop]
    public var isCanceled: Bool
    /// When BART said this. Nil if it isn't known.
    public var asOf: Int?
    /// When someone's phone last knew for sure where the train is, where these times go by that. Nil if they don't.
    public var seen: Int?

    public init(stops: [String: Stop] = [:], isCanceled: Bool = false, asOf: Int? = nil) {
        self.stops = stops
        self.isCanceled = isCanceled
        self.asOf = asOf
    }
    /// Whether BART would have said by now that a train left. There's often no signal to hear it with in a tunnel, and then
    /// the last predictions have to do.
    func isUpToDate(at now: Int) -> Bool { asOf.map { now - $0 < 75 } ?? true }

    /// Adds newer predictions, and keeps the last ones for stops that aren't in them.
    public func updated(with newer: LiveTrain) -> LiveTrain {
        var stops = self.stops.mapValues { stop -> Stop in
            var stop = stop
            stop.isLive = false
            return stop
        }
        stops.merge(newer.stops) { old, new in
            var new = new
            new.platform = new.platform ?? old.platform
            // BART can go on listing a stop that a train just left. Only believe that it's still coming if that takes a while
            if old.hasLeft, !new.hasLeft { new.hasLeft = (new.departs ?? new.arrives ?? 0) <= (newer.asOf ?? .max - 60) + 60 }
            return new
        }
        return LiveTrain(stops: stops, isCanceled: newer.isCanceled, asOf: newer.asOf ?? asOf)
    }
    /// Only takes from newer predictions that the train is canceled or skips stops. For when these times are by where someone's phone is, which
    /// is better than anything BART says about when the train gets somewhere.
    public func keepingTimes(with newer: LiveTrain) -> LiveTrain {
        var train = self
        train.isCanceled = newer.isCanceled
        for (station, stop) in newer.stops where train.stops[station]?.hasLeft != true {
            if train.stops[station] != nil || stop.isSkipped { train.stops[station, default: stop].isSkipped = stop.isSkipped }
        }
        return train
    }
}

/// Names shown for trains.
public enum LiveNames {
    /// Where a train is going, such as "SFO Airport". BART's name for it can list places on the way first.
    public static func destination(headsign: String?) -> String {
        let destination = place((headsign ?? "").components(separatedBy: " / ").last ?? "")
        switch destination {
        case "San Francisco International Airport", "San Francisco Int'l Airport":
            return "SFO Airport"
        case "Oakland Airport", "Oakland International Airport":
            return "OAK Airport"
        default:
            return destination
        }
    }
    /// A place without what BART adds in parentheses, such as "Millbrae" for "Millbrae (Caltrain Transfer Platform)".
    public static func place(_ name: String) -> String {
        guard let note = name.firstIndex(of: "("), note > name.startIndex else { return name }
        return name[..<note].trimmingCharacters(in: .whitespaces)
    }
    /// A station's name where there isn't much room, such as "SFO Airport".
    public static func station(_ id: String, name: String) -> String {
        switch id {
        case "SFIA": "SFO Airport"
        case "OAKL": "OAK Airport"
        default: place(name)
        }
    }
    /// The number of a platform such as "M16-2". Nil if BART lists it some other way.
    public static func platform(_ id: String) -> String? {
        guard let number = id.split(separator: "-").last, id.contains("-"), number.count <= 2, number.allSatisfy(\.isNumber) else {
            return nil
        }
        return String(number)
    }
}
