import Foundation

/// How to read BART's schedule and predictions where they are odd. The app and the server both go by this, so that they show the same.
public enum TrainRules {
    // MARK: Turning around at SFO

    /// The schedule has two stops in a row where a train turns around at SFO: when it gets there, and when it leaves again. Someone on
    /// it only stops there once.
    /// - Parameter merge: makes one stop that has the arrival of the first and the rest of the second.
    public static func mergingTurnArounds<Stop>(_ stops: [Stop], station: (Stop) -> String, merge: (Stop, Stop) -> Stop) -> [Stop] {
        stops.reduce(into: []) { merged, stop in
            if let before = merged.last, station(before) == station(stop) {
                merged[merged.count - 1] = merge(before, stop)
            } else {
                merged.append(stop)
            }
        }
    }

    // MARK: Stops that BART says nothing about

    /// What is known about the closest stop before one that BART says nothing about. It never lists SFO for the trains that go on to
    /// Millbrae, for example. A delay lasts until BART says otherwise.
    /// - Parameter known: what it says about a stop, by its place in the train's list of stops.
    public static func lastKnown<Value>(before index: Int, _ known: (Int) -> Value?) -> Value? {
        for earlier in stride(from: index - 1, through: 0, by: -1) {
            if let value = known(earlier) { return value }
        }
        return nil
    }

    // MARK: Trains that aren't in the schedule

    /// The stations that only the train between Pittsburg/Bay Point and Antioch serves.
    public static let shuttleStations: Set<String> = ["PCTR", "ANTC"]

    /// How far apart a train in BART's predictions and one in the schedule can be to still be the same, in seconds.
    public static let mostApart = 150

    /// Finds the train in the schedule for one that BART reports under a number that isn't in there. It does that for the trains between
    /// Pittsburg Center and Antioch, which the schedule has as part of the trips to and from San Francisco.
    ///
    /// When they leave is the only way to tell which is which. Not when they arrive, because in Antioch BART says that's about 4 minutes
    /// before the time in the schedule.
    /// - Parameter stops: the platforms where it stops, and when it would leave them if it was on time.
    /// - Parameter departures: the trains in the schedule that leave a platform around a time, in the same kind of time.
    public static func scheduledTrain(for stops: [(platform: String, leaves: Int)], departures: (String, Int) -> [(trip: String, leaves: Int)]) -> String? {
        stops.flatMap { stop in departures(stop.platform, stop.leaves).map { (trip: $0.trip, apart: abs($0.leaves - stop.leaves)) } }
            .filter { $0.apart <= mostApart }.min { ($0.apart, $0.trip) < ($1.apart, $1.trip) }?.trip
    }
}

extension CorrectedTrain {
    /// When a train gets to its next stop and leaves it, the way that is shown. All times are Unix times.
    /// - Parameters:
    ///   - made: when BART said it.
    ///   - isFirst: whether the train starts there.
    ///   - isShuttle: whether it's a train that BART reports under a number that isn't in the schedule.
    public mutating func times(arrives: Int?, departs: Int?, made: Int, station: String?, isFirst: Bool, isShuttle: Bool) -> (arrives: Int?, departs: Int?) {
        if isShuttle { return (arrives, departs) }
        // BART's arrival there is when the train gets there to wait
        if isFirst { return (departs ?? arrives, departs ?? arrives) }
        let arrival = arrives.map { $0 + seconds(ahead: $0 - made, station: station) }
        return (arrival, departs.map { $0 + seconds(ahead: $0 - made, station: station) })
    }
}

extension LiveTrain.Stop {
    /// A stop that BART says nothing about, for a train that was this late at the one before.
    public init(arrives: Int, departs: Int, late: Int, isLive: Bool, hasLeft: Bool = false) {
        self.init(arrives: arrives + late, departs: departs + late, isLive: isLive, hasLeft: hasLeft)
    }
}
