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
        /// Whether someone is known to be on this train, instead of that only being likely because it has left.
        public var isBoarded: Bool?
        /// Whether BART schedules this train to meet the one before it. The operator often waits when that one is a little late.
        public var isTimed: Bool?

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

    public private(set) var legs: [Leg]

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
    /// The same trip, now that someone is known to be on one of its trains.
    public func boarding(_ leg: Int) -> LiveTripPlan {
        var plan = self
        plan.legs[leg].isBoarded = true
        return plan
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
    /// How many seconds late the whole trip is over. Nil from a server that is older than this.
    public var finishesLate: Int?
    /// The next stop while riding.
    public var nextStop: String?
    /// Counting the one to get off at.
    public var stopsLeft: Int
    /// While riding, when the train is at each stop between where someone gets on and off. Nil from a server that is older than
    /// this.
    public var between: [Int]?
    /// How many of those it has passed.
    public var passed: Int { max(0, (between?.count ?? 0) - max(0, stopsLeft - 1)) }
    /// Where the train to wait for leaves from.
    public var platform: String?
    public var problem: Problem?
    /// Whether BART is predicting this, rather than it only being in the schedule.
    public var isLive: Bool
    /// The train someone is on or waiting for. A Live Activity can't change what it was started with, but trips change
    /// trains. Nil from a server that is older than this.
    public var trip: String?
    public var destination: String?
    public var color: String?
    public var from: String?
    public var to: String?
    /// Whether the train only just left, and nobody has said or noticed that someone is on it.
    public var isUnsure: Bool?
    /// Whether the train is about to leave, so that someone can say they're on it.
    public var isBoarding: Bool?
    /// Whether the train is about to get to where someone gets off. Nil from a server that is older than this.
    public var isArriving: Bool?
    /// When anything was last heard about the train someone is on, from BART or from where their phone is. Only when that's a while ago, so that
    /// the times are an estimate. Nil otherwise, and from a server that is older than this.
    public var heard: Int?
    /// The change of trains that is next while riding, or going on.
    public var connection: Connection?

    /// Getting from one train to the next.
    public struct Connection: Codable, Hashable, Sendable {
        /// Where the next train goes.
        public let destination: String
        /// When the train before gets in, and when the next one leaves.
        public let arrives: Int
        public let departs: Int
        /// Where the next one leaves from.
        public let platform: String?
        /// Whether that is where the train before gets in. Nil if BART doesn't say.
        public let isSamePlatform: Bool?
        /// Whether there may not be enough time. Never for the Antioch trains, because those wait for each other.
        public let isTight: Bool
        /// Whether the next train should leave before the one before gets in, but may wait because they're scheduled to meet.
        public var mayWait: Bool?

        /// For example "same platform" or "platform 2".
        public var place: String? { isSamePlatform == true ? "same platform" : platform.map { "platform \($0)" } }
        public var minutes: Int { max(0, departs - arrives) / 60 }
    }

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
    public func visits(leg index: Int, train: LiveTrain?, at now: Int) -> [Visit] { legs[index].visits(train: train, at: now) }

    /// What is known about each train, with the stops it has left by now marked, so that it doesn't go back to them.
    /// - Parameter shown: the same trains by where someone's phone is, if that's known. A train that is held hasn't left just because it should have.
    public func remembering(_ trains: [LiveTrain?], shown: [LiveTrain?]? = nil, at now: Int) -> [LiveTrain?] {
        legs.indices.map { index in
            let leg = legs[index]
            guard trains.indices.contains(index), var train = trains[index] else { return nil }
            let seen = shown.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? train
            for (stop, visit) in zip(leg.stops, leg.visits(train: seen, at: now)) where visit.hasLeft { train.stops[stop.station]?.hasLeft = true }
            return train
        }
    }

    /// What is known about each train, with newer predictions added. Where there are none, nothing is live anymore.
    /// - Parameter latest: the newest for each leg's train, in the same order.
    public func updating(_ trains: [LiveTrain?], with latest: [LiveTrain?]) -> [LiveTrain?] {
        legs.indices.map { index in
            let known = trains.indices.contains(index) ? trains[index] : nil
            guard let newer = latest.indices.contains(index) ? latest[index] : nil else {
                return known.map { $0.updated(with: LiveTrain(isCanceled: $0.isCanceled)) }
            }
            return known?.updated(with: newer) ?? newer
        }
    }

    /// Works out how far along the trip is.
    /// - Parameter trains: what is known about each leg's train, in the same order.
    public func status(trains: [LiveTrain?], at now: Int) -> LiveTripStatus {
        var status = progress(trains: trains, at: now)
        let leg = legs[status.leg]
        status.trip = leg.trip
        status.destination = leg.destination
        status.color = leg.color
        status.from = leg.from.name
        status.to = leg.to.name
        if status.phase == .riding {
            status.connection = connection(after: status.leg, trains: trains, at: now)
        } else if status.phase == .changing {
            status.connection = connection(after: status.leg - 1, trains: trains, at: now)
        }
        if status.phase == .waiting || status.phase == .changing, !leg.isConnector, status.problem == nil, now >= status.departs - Self.boardingFor { status.isBoarding = true }
        // The Antioch trains wait for each other, so nobody misses those
        if status.phase == .riding, leg.isBoarded != true, !leg.isConnector, now < status.departs + Self.unsureFor { status.isUnsure = true }
        if status.phase == .riding, trains.indices.contains(status.leg), let train = trains[status.leg], let heard = [train.asOf, train.seen].compactMap({ $0 }).max(), now - heard > Self.roughAfter { status.heard = heard }
        return status
    }
    /// How old the news about a train has to be to call its times an estimate, in seconds. Short tunnels don't count.
    static let roughAfter = 150
    /// How long after a train leaves to ask whether someone is on it.
    static let unsureFor = 5 * 60
    /// How long before a train gets in to say so: enough to get up and to the doors.
    static let arrivingFor = 45
    /// From when a train counts as arriving where someone gets off. Where stops are close together that is later, to not come right
    /// after saying that the stop is next.
    public static func arriving(_ visits: [Visit]) -> Int {
        let arrives = visits[visits.count - 1].arrives
        return arrives - min(arrivingFor, max(0, arrives - visits[visits.count - 2].departs) / 2)
    }
    /// How long before a train leaves someone could be getting on.
    static let boardingFor = 90

    /// The change of trains after a leg. Nil after the last one.
    public func connection(after index: Int, trains: [LiveTrain?], at now: Int) -> LiveTripStatus.Connection? {
        guard index >= 0, index + 1 < legs.count else { return nil }
        func train(_ index: Int) -> LiveTrain? { trains.indices.contains(index) ? trains[index] : nil }
        let before = legs[index], next = legs[index + 1]
        let from = train(index)?.stops[before.to.station]?.platform ?? before.to.platform
        let platform = train(index + 1)?.stops[next.from.station]?.platform ?? next.from.platform
        let isSame = from.flatMap { from in platform.map { $0 == from } }
        let arrives = visits(leg: index, train: train(index), at: now).last!.arrives, leaving = visits(leg: index + 1, train: train(index + 1), at: now)[0]
        let departs = leaving.departs
        return .init(destination: next.destination, arrives: arrives, departs: departs, platform: platform, isSamePlatform: isSame,
                     isTight: !next.isConnector && departs - arrives < (isSame == true ? 60 : 120),
                     mayWait: arrives > departs && next.mayWait(for: arrives - departs, hasLeft: leaving.hasLeft) ? true : nil)
    }

    private func progress(trains: [LiveTrain?], at now: Int) -> LiveTripStatus {
        let visits = legs.indices.map { self.visits(leg: $0, train: trains.indices.contains($0) ? trains[$0] : nil, at: now) }
        let finishes = visits[visits.count - 1].last!.arrives
        // A train at its last stop is on time to the second in BART's feed, and it takes a moment to get out
        func isOver(_ leg: Int) -> Bool {
            let last = visits[leg].last!
            return last.hasLeft || (now >= last.arrives + 15 && visits[leg][0].hasLeft)
        }
        guard let current = legs.indices.first(where: { !isOver($0) }) else {
            let last = visits[visits.count - 1]
            var status = LiveTripStatus(phase: .arrived, leg: legs.count - 1, departs: last[0].departs, arrives: finishes, finishes: finishes,
                                        late: finishes - to.arrives)
            status.finishesLate = finishes - to.arrives
            return status
        }
        let leg = legs[current], stops = visits[current]
        // Someone can say they're on it while it is still at the platform
        let isRiding = stops[0].hasLeft || leg.isBoarded == true
        var status = LiveTripStatus(phase: isRiding ? .riding : current == 0 ? .waiting : .changing, leg: current,
                                    departs: stops[0].departs, arrives: stops.last!.arrives, finishes: finishes)
        status.finishesLate = finishes - to.arrives
        if isRiding {
            let next = stops.indices.dropFirst().first { !stops[$0].hasLeft && !stops[$0].isSkipped } ?? stops.count - 1
            status.nextStop = leg.stops[next].name
            status.between = stops.dropFirst().dropLast().filter { !$0.isSkipped }.map(\.arrives)
            status.stopsLeft = stops[next...].filter { !$0.isSkipped }.count
            status.late = stops.last!.arrives - leg.to.arrives
            status.isLive = stops[next...].contains(where: \.isLive)
            if status.stopsLeft == 1, !stops.last!.isSkipped, now >= Self.arriving(stops) { status.isArriving = true }
        } else {
            status.stopsLeft = stops.dropFirst().filter { !$0.isSkipped }.count
            status.late = stops[0].departs - leg.from.departs
            status.platform = (trains.indices.contains(current) ? trains[current]?.stops[leg.from.station]?.platform : nil) ?? leg.from.platform
            status.isLive = stops[0].isLive
        }
        status.problem = problem(from: current, isRiding: isRiding, trains: trains, visits: visits, at: now)
        return status
    }

    /// Whether the train that should meet the one from Antioch left without it. Only when BART shows that it did, because it usually waits.
    private func hasLeftShuttleBehind(_ index: Int, trains: [LiveTrain?], visits: [[Visit]], at now: Int) -> Bool {
        guard index > 0, legs[index].isConnector, legs[index].isBoarded != true, legs[index - 1].isShuttleIn,
              trains.indices.contains(index), let train = trains[index], train.isUpToDate(at: now) else { return false }
        // BART stops listing where a train has been, and goes on with the rest
        let hasLeft = now >= visits[index][0].departs && train.stops[legs[index].from.station]?.isLive != true
            && legs[index].stops.dropFirst().contains { train.stops[$0.station]?.isLive == true }
        return hasLeft && visits[index - 1].last!.arrives - visits[index][0].departs > Leg.waitsFor
    }
    /// The train to replace when the one from Antioch gets in too late for it. Both can have the same number, so staying on isn't a way
    /// to get there. Nil if that isn't the problem.
    /// - Returns: which leg that is, and when someone gets to where it leaves from.
    public func missedAfterShuttle(from current: Int, trains: [LiveTrain?], at now: Int) -> (leg: Int, arrives: Int)? {
        let visits = legs.indices.map { self.visits(leg: $0, train: trains.indices.contains($0) ? trains[$0] : nil, at: now) }
        for index in legs.indices.dropFirst() where index >= current && legs[index - 1].isShuttleIn {
            let arrives = visits[index - 1].last!.arrives, short = arrives - visits[index][0].departs
            let isMissed = legs[index].isConnector ? hasLeftShuttleBehind(index, trains: trains, visits: visits, at: now)
                : index > current && short > 0 && !legs[index].mayWait(for: short, hasLeft: visits[index][0].hasLeft)
            if isMissed { return (index, arrives) }
        }
        return nil
    }

    private func problem(from current: Int, isRiding: Bool, trains: [LiveTrain?], visits: [[Visit]], at now: Int) -> LiveTripStatus.Problem? {
        for index in legs.indices[current...] {
            let isOnBoard = index == current && isRiding
            if !isOnBoard, trains.indices.contains(index), trains[index]?.isCanceled == true { return .canceled }
            if (!isOnBoard && visits[index][0].isSkipped) || visits[index].last!.isSkipped { return .skipped }
            // The Antioch trains wait for each other, mostly. Nobody misses a train they are on
            if hasLeftShuttleBehind(index, trains: trains, visits: visits, at: now) { return .missed }
            guard index > 0, !legs[index].isConnector, !(isOnBoard && legs[index].isBoarded == true) else { continue }
            let short = visits[index - 1].last!.arrives - visits[index][0].departs
            // A train that waited can have left later than BART expected. Whether someone is on it is asked anyway
            if short > 0, !legs[index].mayWait(for: short, hasLeft: visits[index][0].hasLeft && !isOnBoard) { return .missed }
        }
        return nil
    }
}

extension LiveTripPlan.Leg {
    /// How late the train before can be for this one to still wait. BART doesn't say how long it does, so this is a guess. If it
    /// leaves after all, there is another way to find then.
    static let waitsFor = 3 * 60
    /// Whether this train may wait for one that gets in after this should leave.
    func mayWait(for seconds: Int, hasLeft: Bool) -> Bool { isTimed == true && !hasLeft && seconds <= Self.waitsFor }

    /// How late a train from Antioch has to be to not trust the clock once BART stops mentioning it, and how much longer it then takes to
    /// say that the last stop is next. BART can drop one that stands still. Getting there takes 11 minutes, and everyone gets off.
    static let heldFrom = 5 * 60, heldFor = 5 * 60
    /// Whether this is the train from Antioch, to where it ends at Pittsburg/Bay Point.
    var isShuttleIn: Bool { TrainRules.shuttleStations.contains(stops[stops.count - 2].station) && to.station == "PITT" }
    /// Whether this is the last stop before that.
    private func isBeforeShuttleEnds(_ position: Int) -> Bool { position == stops.count - 2 && isShuttleIn }

    /// When the train is expected at each stop. A delay lasts until BART says otherwise.
    public func visits(train: LiveTrain?, at now: Int) -> [LiveTripPlan.Visit] {
        let known = stops.map { train?.stops[$0.station] }
        let isUpToDate = train?.isUpToDate(at: now) ?? false
        let lastLeft = known.lastIndex { $0?.hasLeft == true } ?? -1
        let lastLive = known.lastIndex { $0?.isLive == true } ?? -1
        var delay = 0
        // When it left the stop before, and when that was planned
        var before: (departs: Int, planned: Int)?
        return stops.enumerated().map { position, stop in
            let live = known[position]
            var arrives = live?.arrives ?? live?.departs.map { min($0, stop.arrives + delay) } ?? stop.arrives + delay
            // When a train runs late, BART can expect it seconds after it leaves the stop before
            if let before { arrives = max(arrives, before.departs + max(0, stop.arrives - before.planned) / 2) }
            let departs = max(arrives, live?.departs ?? live?.arrives.map { $0 + stop.departs - stop.arrives } ?? stop.departs + delay)
            if live?.departs != nil || live?.arrives != nil { delay = departs - stop.departs }
            let isLive = live?.isLive == true
            // BART drops a stop once the train has left it. A train it still lists may just be running a little later
            let isShort = position + 1 < stops.count && stops[position + 1].arrives - stop.departs < 90
            let isHeld = !isLive && live?.departs != nil && departs - stop.departs >= Self.heldFrom && isBeforeShuttleEnds(position)
            let hasLeft = position <= lastLeft || (!isLive && position < lastLive && now >= arrives - 60)
                || now >= departs + (isLive && isUpToDate ? (position == 0 ? 60 : isShort ? 0 : 10) : isHeld ? Self.heldFor : 0)
            before = live?.isSkipped == true ? nil : (hasLeft ? min(departs, now) : departs, stop.departs)
            return LiveTripPlan.Visit(arrives: arrives, departs: departs, hasLeft: hasLeft, isLive: isLive, isSkipped: live?.isSkipped == true)
        }
    }
}

/// Something worth interrupting someone for.
public struct LiveNotice: Hashable, Sendable {
    /// The title when it's an estimate which stop is next, on the server and the phone.
    public static let comingUp = "Your stop is coming up"
    public let title: String
    public let body: String
    /// Whether this says to get off next. That is soon over, unlike the rest.
    public let isNextStop: Bool
    /// Whether this says to get off now, because the train is almost there. Then `isNextStop` is set too.
    public let isArriving: Bool
    /// Whether this says that a train is late.
    public let isDelay: Bool
    public init(title: String, body: String, isNextStop: Bool = false, isArriving: Bool = false, isDelay: Bool = false) {
        self.isDelay = isDelay
        self.title = title
        self.body = body
        self.isNextStop = isNextStop || isArriving
        self.isArriving = isArriving
    }
}

extension LiveTripPlan {
    /// For when the stop to get off a train is next.
    /// - Parameters:
    ///   - connection: what is known about the change there, if there is one.
    ///   - isRough: whether that is only an estimate, so that nobody gets off without looking.
    public func nextStopNotice(leg index: Int, connection: LiveTripStatus.Connection? = nil, isRough: Bool = false) -> LiveNotice {
        guard !isRough else { return LiveNotice(title: LiveNotice.comingUp, body: gettingOff(leg: index, connection: connection, isRough: true), isNextStop: true) }
        return LiveNotice(title: "Next stop: \(legs[index].to.name)", body: gettingOff(leg: index, connection: connection), isNextStop: true)
    }
    /// For when a train is about to get to the stop to get off at.
    public func arrivingNotice(leg index: Int, connection: LiveTripStatus.Connection? = nil, isRough: Bool = false) -> LiveNotice {
        guard !isRough else { return LiveNotice(title: "\(legs[index].to.name) should be soon", body: gettingOff(leg: index, connection: connection, isRough: true), isArriving: true) }
        return LiveNotice(title: "Arriving at \(legs[index].to.name)", body: gettingOff(leg: index, connection: connection), isArriving: true)
    }
    private func gettingOff(leg index: Int, connection: LiveTripStatus.Connection?, isRough: Bool = false) -> String {
        var body = isRough ? "Get off at \(legs[index].to.name)" : "Get off"
        if index + 1 < legs.count {
            body += " and change to the \(legs[index + 1].destination) train"
            if let connection, connection.isSamePlatform == true {
                body += " on the same platform"
            } else if let platform = connection?.platform {
                body += " on platform \(platform)"
            }
            if connection?.mayWait == true { body += ". Go quickly, it may wait for you" }
        }
        if isRough { body += ". This is an estimate, so pay attention to your surroundings" }
        return body
    }
    /// What to tell someone about when the trip changes, if anything. For delays, see `LiveDelayWatch`.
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
            if new.isArriving == true, old.isArriving != true || old.leg != new.leg { return arrivingNotice(leg: new.leg, connection: new.connection, isRough: new.isRough) }
            guard new.stopsLeft == 1, old.leg != new.leg || old.phase != .riding || old.stopsLeft > 1 else { return nil }
            return nextStopNotice(leg: new.leg, connection: new.connection, isRough: new.isRough)
        case .waiting, .changing:
            // Another train having another platform isn't a platform change
            guard old.leg == new.leg, old.phase == new.phase, old.trip == nil || old.trip == new.trip else { return nil }
            if let platform = new.platform, let before = old.platform, platform != before {
                return LiveNotice(title: "Platform change", body: "The \(leg.destination) train now leaves from platform \(platform).")
            }
            return nil
        }
    }
}

extension LiveTripStatus {
    /// What the countdown on screen is to.
    public var target: Int { phase == .riding ? arrives : departs }
    /// Whether nothing was heard about the train for a while. The times are only an estimate then.
    public var isRough: Bool { heard != nil }
    /// Between when and when the train probably gets to where someone gets off, while that's only an estimate.
    ///
    /// Later is more likely than sooner, because trains get held up. In 4 of 5 made-up rides without holdups it was between the two. It says
    /// nothing about a train that stands still for long, which nobody can know without a signal.
    public func around(at now: Int) -> ClosedRange<Int>? {
        guard let heard, phase == .riding else { return nil }
        let first = max(arrives - 30, min(now, arrives))
        return first...max(arrives + 30 + max(now - heard, 0) / 8, first)
    }

    public enum Change: Sendable {
        case none
        /// Only the times or the next stop.
        case small
        /// Another part of the trip, or a problem.
        case big
    }
    /// How different this is from what is on screen. Half a minute isn't worth an update.
    public func change(from old: LiveTripStatus) -> Change {
        if phase != old.phase || leg != old.leg || problem != old.problem || platform != old.platform || trip != old.trip { return .big }
        let times = [(departs, old.departs), (arrives, old.arrives), (finishes, old.finishes)]
        if times.contains(where: { abs($0 - $1) >= 30 }) || nextStop != old.nextStop || stopsLeft != old.stopsLeft || isLive != old.isLive
            || to != old.to || isUnsure != old.isUnsure || isBoarding != old.isBoarding || isArriving != old.isArriving || isRough != old.isRough || connection?.place != old.connection?.place
            || connection?.isTight != old.connection?.isTight {
            return .small
        }
        return .none
    }
}

/// A countdown can only go down to its last minute by itself. After that it has to be shown again, to say "now".
public enum LiveCountdown {
    public static func isNewlyNow(_ target: Int, shown: Int, at now: Int) -> Bool { target - shown >= 60 && target - now < 60 }
}
