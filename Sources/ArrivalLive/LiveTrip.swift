import Foundation

/// A trip someone is taking, with the scheduled times. All times are Unix times.
public struct LiveTripPlan: Codable, Hashable, Sendable {
    public struct Stop: Codable, Hashable, Sendable {
        /// The station, such as "ROCK".
        public let station: String
        public let name: String
        /// Its place in the train's list of stops.
        public let sequence: Int
        public let arrives: Int
        public let departs: Int
        /// The platform's number in the schedule.
        public let platform: String?

        public init(station: String, name: String, sequence: Int, arrives: Int, departs: Int, platform: String? = nil) {
            self.station = station
            self.name = name
            self.sequence = sequence
            self.arrives = arrives
            self.departs = departs
            self.platform = platform
        }
    }
    /// One train, from where someone gets on to where they get off.
    public struct Leg: Codable, Hashable, Sendable {
        /// BART's number for the train in its schedule.
        public let trip: String
        /// The day of service as GTFS writes it, such as "20261225". BART uses the same numbers every day.
        public let day: String
        public let destination: String
        /// The line's color, such as "FFFF33".
        public let color: String?
        /// Whether this is the smaller train to or from Antioch that meets the one before it. The schedule counts them as
        /// one train.
        public let isConnector: Bool
        public let stops: [Stop]

        public init(trip: String, day: String, destination: String, color: String?, isConnector: Bool = false, stops: [Stop]) {
            self.trip = trip
            self.day = day
            self.destination = destination
            self.color = color
            self.isConnector = isConnector
            self.stops = stops
        }
        public var from: Stop { stops[0] }
        public var to: Stop { stops[stops.count - 1] }
    }

    public let legs: [Leg]

    /// Nil unless there is somewhere to go on every train.
    public init?(legs: [Leg]) {
        guard !legs.isEmpty, legs.allSatisfy({ $0.stops.count >= 2 }) else { return nil }
        self.legs = legs
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let plan = LiveTripPlan(legs: try values.decode([Leg].self, forKey: .legs)) else {
            throw DecodingError.dataCorruptedError(forKey: .legs, in: values, debugDescription: "Every train needs two stops")
        }
        self = plan
    }
    public var from: Stop { legs[0].from }
    public var to: Stop { legs[legs.count - 1].to }
}

/// How far along a trip is. This is what a trip's Live Activity shows, so it has to stay small.
public struct LiveTripStatus: Codable, Hashable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// Before the first train.
        case waiting
        case riding
        /// Between trains.
        case changing
        case arrived
    }
    public enum Problem: String, Codable, Sendable {
        case canceled
        /// A train won't stop where someone gets on or off.
        case skipped
        /// A train gets in after the next one leaves.
        case missed
    }

    public var phase: Phase
    /// The train someone is on, or waiting for.
    public var leg: Int
    /// When that train leaves, and when it gets to where someone gets off.
    public var departs: Int
    public var arrives: Int
    /// When the whole trip is over.
    public var finishes: Int
    /// How many seconds late the train is where it matters next.
    public var late: Int
    /// The next stop while riding.
    public var nextStop: String?
    /// Counting the one to get off at.
    public var stopsLeft: Int
    /// Where the train to wait for leaves from.
    public var platform: String?
    public var problem: Problem?
    /// Whether BART is predicting this, rather than it only being in the schedule.
    public var isLive: Bool

    public init(phase: Phase, leg: Int, departs: Int, arrives: Int, finishes: Int, late: Int = 0, nextStop: String? = nil,
                stopsLeft: Int = 0, platform: String? = nil, problem: Problem? = nil, isLive: Bool = false) {
        self.phase = phase
        self.leg = leg
        self.departs = departs
        self.arrives = arrives
        self.finishes = finishes
        self.late = late
        self.nextStop = nextStop
        self.stopsLeft = stopsLeft
        self.platform = platform
        self.problem = problem
        self.isLive = isLive
    }
}

extension LiveTripPlan {
    /// When a train is expected at one of its stops.
    public struct Visit: Hashable, Sendable {
        public let arrives: Int
        public let departs: Int
        public let hasLeft: Bool
        public let isLive: Bool
        public let isSkipped: Bool
    }

    /// When a train is expected at each stop of a leg. A delay lasts until BART says otherwise.
    public func visits(leg index: Int, train: LiveTrain?, at now: Int) -> [Visit] {
        let leg = legs[index]
        let known = leg.stops.map { train?.stops[$0.station] }
        let lastLeft = known.lastIndex { $0?.hasLeft == true } ?? -1
        let lastLive = known.lastIndex { $0?.isLive == true } ?? -1
        var delay = 0
        return leg.stops.enumerated().map { position, stop in
            let live = known[position]
            let arrives = live?.arrives ?? live?.departs.map { min($0, stop.arrives + delay) } ?? stop.arrives + delay
            let departs = max(arrives, live?.departs ?? live?.arrives.map { $0 + stop.departs - stop.arrives } ?? stop.departs + delay)
            if live?.departs != nil || live?.arrives != nil { delay = departs - stop.departs }
            let isLive = live?.isLive == true
            // BART drops a stop once the train has left it. A train it still lists may just be running a little later
            let hasLeft = position <= lastLeft || (!isLive && position < lastLive && now >= arrives - 60)
                || now >= departs + (isLive ? 60 : 0)
            return Visit(arrives: arrives, departs: departs, hasLeft: hasLeft, isLive: isLive, isSkipped: live?.isSkipped == true)
        }
    }

    /// Works out how far along the trip is.
    /// - Parameter trains: what is known about each leg's train, in the same order.
    public func status(trains: [LiveTrain?], at now: Int) -> LiveTripStatus {
        let visits = legs.indices.map { self.visits(leg: $0, train: trains.indices.contains($0) ? trains[$0] : nil, at: now) }
        let finishes = visits[visits.count - 1].last!.arrives
        // A train at its last stop is on time to the second in BART's feed, and it takes a moment to get out
        func isOver(_ leg: Int) -> Bool {
            let last = visits[leg].last!
            return last.hasLeft || (now >= last.arrives + 15 && visits[leg][0].hasLeft)
        }
        guard let current = legs.indices.first(where: { !isOver($0) }) else {
            let last = visits[visits.count - 1]
            return LiveTripStatus(phase: .arrived, leg: legs.count - 1, departs: last[0].departs, arrives: finishes, finishes: finishes,
                                  late: finishes - to.arrives)
        }
        let leg = legs[current], stops = visits[current]
        let isRiding = stops[0].hasLeft
        var status = LiveTripStatus(phase: isRiding ? .riding : current == 0 ? .waiting : .changing, leg: current,
                                    departs: stops[0].departs, arrives: stops.last!.arrives, finishes: finishes)
        if isRiding {
            let next = stops.indices.dropFirst().first { !stops[$0].hasLeft && !stops[$0].isSkipped } ?? stops.count - 1
            status.nextStop = leg.stops[next].name
            status.stopsLeft = stops[next...].filter { !$0.isSkipped }.count
            status.late = stops.last!.arrives - leg.to.arrives
            status.isLive = stops[next...].contains(where: \.isLive)
        } else {
            status.stopsLeft = stops.dropFirst().filter { !$0.isSkipped }.count
            status.late = stops[0].departs - leg.from.departs
            status.platform = (trains.indices.contains(current) ? trains[current]?.stops[leg.from.station]?.platform : nil) ?? leg.from.platform
            status.isLive = stops[0].isLive
        }
        status.problem = problem(from: current, isRiding: isRiding, trains: trains, visits: visits)
        return status
    }

    private func problem(from current: Int, isRiding: Bool, trains: [LiveTrain?], visits: [[Visit]]) -> LiveTripStatus.Problem? {
        for index in legs.indices[current...] {
            let isOnBoard = index == current && isRiding
            if !isOnBoard, trains.indices.contains(index), trains[index]?.isCanceled == true { return .canceled }
            if (!isOnBoard && visits[index][0].isSkipped) || visits[index].last!.isSkipped { return .skipped }
            // The Antioch trains wait for each other
            if index > 0, !legs[index].isConnector, visits[index - 1].last!.arrives > visits[index][0].departs { return .missed }
        }
        return nil
    }
}

/// Something worth interrupting someone for.
public struct LiveNotice: Hashable, Sendable {
    public let title: String
    public let body: String
}

extension LiveTripPlan {
    /// What to tell someone about when the trip changes, if anything.
    public func notice(from old: LiveTripStatus, to new: LiveTripStatus) -> LiveNotice? {
        let leg = legs[new.leg]
        if let problem = new.problem, problem != old.problem {
            let next = "Open Arrival to find another way."
            switch problem {
            case .canceled: return LiveNotice(title: "Your train was canceled", body: next)
            case .skipped: return LiveNotice(title: "Your train is skipping a stop you need", body: next)
            case .missed: return LiveNotice(title: "You may miss your next train", body: next)
            }
        }
        switch new.phase {
        case .arrived:
            return nil
        case .riding:
            guard new.stopsLeft == 1, old.leg != new.leg || old.phase != .riding || old.stopsLeft > 1 else { return nil }
            guard new.leg + 1 < legs.count else {
                return LiveNotice(title: "Next stop: \(leg.to.name)", body: "This is where you get off.")
            }
            return LiveNotice(title: "Next stop: \(leg.to.name)", body: "Change to the \(legs[new.leg + 1].destination) train.")
        case .waiting, .changing:
            guard old.leg == new.leg, old.phase == new.phase else { return nil }
            if let platform = new.platform, let before = old.platform, platform != before {
                return LiveNotice(title: "Platform change", body: "The \(leg.destination) train now leaves from platform \(platform).")
            }
            // Once for every few minutes it slips, not for every change
            if new.late / 300 > max(0, old.late) / 300 {
                return LiveNotice(title: "Your train is \(new.late / 60) min late", body: "The \(leg.destination) train from \(leg.from.name).")
            }
            return nil
        }
    }
}

extension LiveTripStatus {
    public enum Change: Sendable {
        case none
        /// Only the times or the next stop.
        case small
        /// Another part of the trip, or a problem.
        case big
    }
    /// How different this is from what is on screen. Half a minute isn't worth an update.
    public func change(from old: LiveTripStatus) -> Change {
        if phase != old.phase || leg != old.leg || problem != old.problem || platform != old.platform { return .big }
        let times = [(departs, old.departs), (arrives, old.arrives), (finishes, old.finishes)]
        if times.contains(where: { abs($0 - $1) >= 30 }) || nextStop != old.nextStop || stopsLeft != old.stopsLeft || isLive != old.isLive {
            return .small
        }
        return .none
    }
}
