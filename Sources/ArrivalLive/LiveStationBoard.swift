import Foundation

/// The next trains at a station in both directions, for the watch. It comes from the phone, or from the server when the phone
/// doesn't answer.
public struct LiveStationBoard: Codable, Hashable, Sendable {
    /// Such as "ROCK".
    public let station: String
    /// When this was put together, as a Unix time.
    public let made: Int
    public let north: LiveStationStatus
    public let south: LiveStationStatus
    /// The direction someone usually takes from here. Only the phone knows that.
    public var likely: LiveDirection?

    public init(station: String, made: Int, north: LiveStationStatus, south: LiveStationStatus, likely: LiveDirection? = nil) {
        self.station = station
        self.made = made
        self.north = north
        self.south = south
        self.likely = likely
    }
    public func status(_ direction: LiveDirection) -> LiveStationStatus { direction == .north ? north : south }

    /// Predictions older than this aren't live anymore.
    public static let liveLasts = 2 * 60
    public func isLive(at now: Int) -> Bool { now - made < Self.liveLasts }

    /// The directions that still have trains. The likely one comes first, or else the one with the next train.
    public func directions(at now: Int) -> [LiveDirection] {
        func next(_ direction: LiveDirection) -> Int { status(direction).upcoming(at: now).first?.departs ?? .max }
        let known = [LiveDirection.south, .north].filter { next($0) != .max }.sorted { next($0) < next($1) }
        guard let likely, known.contains(likely) else { return known }
        return [likely] + known.filter { $0 != likely }
    }
}

/// Asks the server how the trains of a trip are doing, for a watch without its phone. The server doesn't keep any of it.
public struct LiveTrainsRequest: Codable, Hashable, Sendable {
    public let trip: LiveTripPlan
    public let channel: UsageChannel?
    public init(trip: LiveTripPlan, channel: UsageChannel?) {
        self.trip = trip
        self.channel = channel
    }
}

/// What is known about each train of the trip, in the same order.
public struct LiveTrains: Codable, Hashable, Sendable {
    public let trains: [LiveTrain?]
    public init(trains: [LiveTrain?]) { self.trains = trains }
}
