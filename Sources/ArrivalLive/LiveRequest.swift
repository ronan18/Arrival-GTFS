import Foundation

/// Asks the server to keep a Live Activity up to date. Exactly one of `trip` and `station` is set.
public struct LiveRequest: Codable, Hashable, Sendable {
    public struct Station: Codable, Hashable, Sendable {
        /// Such as "ROCK".
        public let station: String
        /// Nil for both.
        public let direction: LiveDirection?
        public init(station: String, direction: LiveDirection?) {
            self.station = station
            self.direction = direction
        }
    }
    /// Where Apple delivers updates to this one Live Activity.
    public var token: String
    /// Whether the app came from Xcode, which Apple has a separate push server for.
    public var isDevelopment: Bool
    public var trip: LiveTripPlan?
    public var station: Station?

    public init(token: String, isDevelopment: Bool, trip: LiveTripPlan) {
        self.token = token
        self.isDevelopment = isDevelopment
        self.trip = trip
    }
    public init(token: String, isDevelopment: Bool, station: Station) {
        self.token = token
        self.isDevelopment = isDevelopment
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
