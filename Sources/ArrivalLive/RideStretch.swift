import Foundation

/// How a train went from one station to the next, by a phone that was on it. For checking and improving where trains are thought to be.
///
/// It says where the train was on its track, never where the phone was: whatever isn't on the track or doesn't move like a train is
/// left out. Each stretch is sent by itself, without anything that says who sent it or that two came from the same phone.
public struct RideStretch: Codable, Equatable, Sendable {
    /// Made up for this one, to not count it twice.
    public let id: UUID
    public let trip: String
    /// The day of service, such as "20261225".
    public let day: String
    public let from: String
    public let to: String
    /// A Unix time.
    public let start: Int
    /// Pairs: seconds since `start`, and meters from the first station.
    public let points: [Int]
    public static let limit = 120

    public init(id: UUID = UUID(), trip: String, day: String, from: String, to: String, start: Int, points: [Int]) {
        (self.id, self.trip, self.day, self.from, self.to, self.start, self.points) = (id, trip, day, from, to, start, points)
    }
    public var places: [(time: Int, along: Int)] {
        stride(from: 0, to: points.count - 1, by: 2).map { (start + points[$0], points[$0 + 1]) }
    }
    /// Whether it went far enough, and as fast as only a train does. It can have stood still on the way for any time.
    public func isTrain(length: Double) -> Bool {
        let places = places
        guard points.count % 2 == 0, (5...Self.limit).contains(places.count), let first = places.first, let last = places.last,
              zip(places, places.dropFirst()).allSatisfy({ $0.time <= $1.time && $0.along <= $1.along }),
              first.along >= 0, Double(last.along) <= length + 1, Double(last.along - first.along) >= length / 2,
              let leaves = places.last(where: { $0.along <= first.along + 30 }), let arrives = places.first(where: { $0.along >= last.along - 30 }),
              arrives.time > leaves.time else { return false }
        guard Double(arrives.along - leaves.along) / Double(arrives.time - leaves.time) <= 45 else { return false }
        return places.indices.contains { start in
            guard let end = places[start...].first(where: { $0.time - places[start].time >= 10 }) else { return false }
            return Double(end.along - places[start].along) / Double(end.time - places[start].time) >= 8
        }
    }
    /// When the train came to a stop at the second station, if it was seen standing there.
    public func arrived(length: Double) -> Int? {
        let places = places
        guard let last = places.last, Double(last.along) >= length - 150, let stop = places.first(where: { $0.along >= last.along - 10 }), last.time - stop.time >= 8 else { return nil }
        return stop.time
    }
    /// When the train started to move, if it was seen standing at the first station.
    public var departed: Int? {
        let places = places
        guard let first = places.first, first.along < 200, let moving = places.firstIndex(where: { $0.along > first.along + 30 }), moving > 0 else { return nil }
        let a = places[moving - 1], b = places[moving]
        guard b.time - a.time <= 15 else { return nil }
        // By how it speeds up
        let far = Double(b.along - first.along)
        return b.time - Int((2 * far / TrainMotion.push).squareRoot().rounded())
    }
}

/// Makes stretches out of where a phone is during a trip.
public struct RideFollower: Sendable {
    public let leg: LiveTripPlan.Leg
    private let stretches: [BARTTracks.Stretch?]
    private var current = 0
    private var places: [(time: Int, along: Double)] = []

    public init(leg: LiveTripPlan.Leg, tracks: BARTTracks = .shared) {
        self.leg = leg
        stretches = zip(leg.stops, leg.stops.dropFirst()).map { tracks.stretch(from: $0.station, to: $1.station) }
    }
    /// - Returns: the stretch that this finishes.
    public mutating func add(_ spot: LiveSpot) -> RideStretch? {
        guard (0...65).contains(spot.accuracy), spot.time > places.last?.time ?? 0 else { return nil }
        // The next stations too, because there may be no signal for a while
        var best: (index: Int, along: Double, off: Double)?
        for index in current..<min(current + 4, stretches.count) {
            guard let (along, off) = stretches[index]?.locate(spot.place) else { continue }
            // At a station it's still on the way there
            if best == nil || off + 20 < best!.off { best = (index, along, off) }
        }
        guard let best, best.off <= 60 + spot.accuracy else { return nil }
        var finished: RideStretch?
        if best.index != current {
            // It stood at the station between the two, which says when it left
            let stop = best.index == current + 1 ? places.last.flatMap { last in stretches[current].flatMap { last.along > $0.length - 100 ? last : nil } } : nil
            finished = finish()
            current = best.index
            if let stop { places = [(stop.time, 0)] }
        }
        // Wherever it goes back is the phone being wrong
        if let last = places.last, best.along < last.along - 100 { return finished }
        let along = max(best.along, places.last?.along ?? 0)
        if places.count > 1, along - places[places.count - 2].along < 5 {
            // Standing still. Only the first and last moment of that matter
            places[places.count - 1] = (spot.time, along)
        } else {
            places.append((spot.time, along))
        }
        return finished
    }
    /// What there is of the current stretch, if that's enough to be of use.
    public mutating func finish() -> RideStretch? {
        defer { places = [] }
        guard stretches.indices.contains(current), let track = stretches[current], let start = places.first?.time else { return nil }
        // Evenly fewer of them when there are too many, but always the first ones, which say when it left
        while places.count > RideStretch.limit {
            places = places.enumerated().filter { $0.offset < 20 || $0.offset % 2 == 0 || $0.offset == places.count - 1 }.map(\.element)
        }
        let ride = RideStretch(trip: leg.trip, day: leg.day, from: track.from, to: track.to, start: start,
                               points: places.flatMap { [$0.time - start, Int($0.along)] })
        return ride.isTrain(length: track.length) ? ride : nil
    }
}
