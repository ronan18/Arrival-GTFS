import Foundation

/// The next trains at a station. This is what a station's Live Activity shows, so it has to stay small.
public struct LiveStationStatus: Codable, Hashable, Sendable {
    public struct Train: Codable, Hashable, Sendable {
        public let destination: String
        /// The line's color, such as "FFFF33".
        public let color: String?
        /// A Unix time.
        public let departs: Int
        /// Whether BART is predicting it, rather than it only being in the schedule.
        public let isLive: Bool
        /// How many seconds late that is. Nil from something older than this.
        public let late: Int?

        public init(destination: String, color: String?, departs: Int, isLive: Bool, late: Int? = nil) {
            self.destination = destination
            self.color = color
            self.departs = departs
            self.isLive = isLive
            self.late = late
        }
    }
    /// How many trains fit, and a few more for when there are no updates.
    public static let shown = 3
    public static let kept = 8

    /// Soonest first.
    public let trains: [Train]

    public init(trains: [Train]) {
        self.trains = Array(trains.sorted { $0.departs < $1.departs }.prefix(Self.kept))
    }
    /// The trains that haven't left yet.
    public func upcoming(at now: Int) -> [Train] { trains.filter { $0.departs > now - 30 } }

    /// Whether the trains on screen are different enough to show again.
    public func isChanged(from old: LiveStationStatus) -> Bool {
        let new = trains.prefix(Self.shown), old = old.trains.prefix(Self.shown)
        return new.count != old.count || zip(new, old).contains {
            $0.destination != $1.destination || $0.color != $1.color || $0.isLive != $1.isLive || abs($0.departs - $1.departs) >= 30
        }
    }
}

public enum LiveDirection: String, Codable, Sendable {
    case north, south

    /// BART names each route for its direction, such as "Yellow-N".
    public init?(route name: String) {
        if name.hasSuffix("-N") {
            self = .north
        } else if name.hasSuffix("-S") {
            self = .south
        } else {
            return nil
        }
    }
}
