import Foundation

/// Which part of a ride is shared, so that what is sent doesn't say where someone got on and off.
///
/// There is often only one phone on a train, and then everything about that train is from the same person. So up to two stretches at each end are
/// left out, a different number every time. Where it starts and ends only says that it was one of a few stations.
public struct RideCover: Codable, Equatable, Sendable {
    /// The most stretches to leave out at each end.
    public static let most = 2

    private let trip: String
    private let day: String
    private let stations: [String]
    /// The stretches to share, by their first stop.
    private let shared: Range<Int>

    public init(leg: LiveTripPlan.Leg) {
        var random = SystemRandomNumberGenerator()
        self.init(leg: leg, using: &random)
    }
    public init(leg: LiveTripPlan.Leg, using random: inout some RandomNumberGenerator) {
        (trip, day, stations) = (leg.trip, leg.day, leg.stops.map(\.station))
        let first = Int.random(in: 0...Self.most, using: &random), last = max(stations.count - 1, 0) - Int.random(in: 0...Self.most, using: &random)
        shared = first..<max(first, last)
    }
    public func isFor(_ leg: LiveTripPlan.Leg) -> Bool { trip == leg.trip && day == leg.day && stations == leg.stops.map(\.station) }

    /// Whether to share the stretch that ends at a station, and what was expected there.
    public func shares(to station: String) -> Bool {
        stations.indices.dropFirst().contains { stations[$0] == station && shared.contains($0 - 1) }
    }
}
