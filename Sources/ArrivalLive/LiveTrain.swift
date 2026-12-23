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

    public init(stops: [String: Stop] = [:], isCanceled: Bool = false) {
        self.stops = stops
        self.isCanceled = isCanceled
    }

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
            return new
        }
        return LiveTrain(stops: stops, isCanceled: newer.isCanceled)
    }
}

/// Names shown for trains.
public enum LiveNames {
    /// Where a train is going, such as "SFO Airport". BART's name for it can list places on the way first.
    public static func destination(headsign: String?) -> String {
        let destination = (headsign ?? "").components(separatedBy: " / ").last ?? ""
        switch destination {
        case "San Francisco International Airport", "San Francisco Int'l Airport":
            return "SFO Airport"
        case "Oakland Airport", "Oakland International Airport":
            return "OAK Airport"
        default:
            return destination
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
