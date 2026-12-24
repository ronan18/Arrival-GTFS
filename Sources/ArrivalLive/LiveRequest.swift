import Foundation

/// Asks the server to keep a Live Activity up to date. Exactly one of `trip` and `station` is set.
public struct LiveRequest: Codable, Hashable, Sendable {
    public struct Station: Codable, Hashable, Sendable {
        /// Such as "ROCK".
        public let station: String
        /// Nil for both.
        public let direction: LiveDirection?
        /// Only these trains, for someone going somewhere in particular. Nil for every train.
        public let trains: [String]?
        public init(station: String, direction: LiveDirection?, trains: [String]? = nil) {
            self.station = station
            self.direction = direction
            self.trains = trains
        }
        /// How `trains` names a train. The day of service is as GTFS writes it, such as "20261225".
        public static func train(_ trip: String, on day: String) -> String { "\(day)_\(trip)" }
    }
    /// Where Apple delivers updates to this one Live Activity. Empty for a trip without one, which then only gets the
    /// notifications that `delays` has a token for.
    public var token: String
    /// Whether the app came from Xcode, which Apple has a separate push server for.
    public var isDevelopment: Bool
    /// Nil from an app that is older than this. Those don't add anything to BART's times themselves.
    public var channel: UsageChannel?
    public var trip: LiveTripPlan?
    public var station: Station?
    /// Whether the phone says itself when the next stop is the one to get off at. Then the Live Activity only has to change.
    public var isAlertedByApp: Bool?
    /// Until when the phone keeps its Live Activity up to date by itself, as a Unix time, because it knows better where the train is. The server's times
    /// would only change it back and forth. The phone moves this on while it runs, so the server takes over soon after it stops.
    public var timedByAppUntil: Int?
    /// The furthest ahead that can be, in seconds.
    public static let longestTimedByApp = 4 * 60
    /// How to say that a train on the trip is late. Nil from an app that is older than this.
    public var delays: LiveDelayAlerts?

    public init(token: String, isDevelopment: Bool, channel: UsageChannel? = nil, trip: LiveTripPlan, isAlertedByApp: Bool? = nil, timedByAppUntil: Int? = nil, delays: LiveDelayAlerts? = nil) {
        self.timedByAppUntil = timedByAppUntil
        self.delays = delays
        self.isAlertedByApp = isAlertedByApp
        self.token = token
        self.isDevelopment = isDevelopment
        self.channel = channel
        self.trip = trip
    }
    public init(token: String, isDevelopment: Bool, channel: UsageChannel? = nil, station: Station) {
        self.token = token
        self.isDevelopment = isDevelopment
        self.channel = channel
        self.station = station
    }
}

/// The server's answer. The id can't be guessed, and is needed to change or stop the updates.
public struct LiveRegistration: Codable, Hashable, Sendable {
    public let id: String
    public init(id: String) { self.id = id }
}

/// A new push token for the same Live Activity.
public struct LiveTokenChange: Codable, Hashable, Sendable {
    public let token: String
    public init(token: String) { self.token = token }
}
