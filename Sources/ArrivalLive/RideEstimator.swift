import Foundation

extension BARTTracks {
    /// Where trains are underground for at least part of the way, by the two stations in order of the alphabet.
    ///
    /// Phones there often seem to stay at the last place they knew, which looks just like a train that stands still.
    private static let tunnels: Set<String> = [
        "EMBR-WOAK", "EMBR-MONT", "MONT-POWL", "CIVC-POWL", "16TH-CIVC", "16TH-24TH", "24TH-GLEN", "BALB-GLEN", "BALB-DALY", "COLM-DALY", "COLM-SSAN",
        "SBRN-SSAN", "MLBR-SBRN", "SBRN-SFIA", "12TH-WOAK", "LAKE-WOAK", "12TH-LAKE", "12TH-19TH", "19TH-MCAR", "FTVL-LAKE", "ASHB-MCAR", "ASHB-DBRK", "DBRK-NBRK", "NBRK-PLZA",
        "ORIN-ROCK", "FRMT-WARM", "BERY-MLPT",
    ]
    public static func isTunnel(from: String, to: String) -> Bool { tunnels.contains(from < to ? "\(from)-\(to)" : "\(to)-\(from)") }
}

extension TrainMotion {
    /// How long after it left a train is this far, from 0 to 1. The other way around from `share`.
    static func time(at share: Double, of total: Double, length: Double) -> Double {
        guard share > 0, total > 0 else { return 0 }
        guard share < 1 else { return total }
        var low = 0.0, high = total
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if self.share(after: middle, of: total, length: length) < share { low = middle } else { high = middle }
        }
        return high
    }
    /// How long a train still takes to the next station, in seconds.
    /// - Parameters:
    ///   - along: how far it is from the last one, in meters.
    ///   - speed: in m/s, if that's known.
    ///   - usual: how long the whole way usually takes.
    ///   - isHeld: whether it stands still between the two. Then this is from when it moves again.
    public static func left(along: Double, speed: Double?, length: Double, usual: Double, isHeld: Bool) -> Double {
        let share = min(max(along / max(length, 1), 0), 1), rest = max(length - along, 0)
        let normal = usual - time(at: share, of: usual, length: length)
        // It has to speed up first
        if isHeld { return normal + 10 }
        // While it's still speeding up, or as slow as that, it says little about the rest of the way
        guard let speed, speed > 5, along > 1.5 * speed * speed / (2 * push) else { return normal }
        let going = speed * speed / (2 * push) >= rest ? 2 * rest / speed : rest / speed + speed / (2 * push)
        // The speed right now says more the closer it is
        let weight = 0.3 + 0.6 * share
        return normal * (1 - weight) + min(max(going, normal / 2), normal * 3) * weight
    }
}

/// Works out how far someone's train is and when it gets to its next stops, from where their phone is.
///
/// Made for having no location or signal most of the time. It needs neither to go on: after the last good location it carries on at the
/// usual speed. A vague location can only say that the train got at least as far as a station, and no location says nothing at all. It
/// never goes back to a stop that was passed. Without anything to go by it gives nil, and then BART's times are all there is.
public struct RideEstimator: Codable, Equatable, Sendable {
    public struct Estimate: Equatable, Sendable {
        /// Which stop of the leg is next, or where the train stands.
        public let stop: Int
        /// Unix times. `departs` only when the train is standing there.
        public let arrives: Int
        public let departs: Int?
        /// Whether that is by good locations from right now, and not carried on from the last one.
        public let isGood: Bool
        /// Whether the train stands still between two stations.
        public let isHeld: Bool
    }
    /// The last place that can be trusted.
    private struct Fix: Codable, Equatable {
        /// The stop before it, and how far from there in meters.
        var stretch: Int
        var along: Double
        var speed: Double?
        var time: Int
        /// The stop it stands at.
        var standing: Int?
        var isHeld = false
        /// Only roughly at a station. That can't show that a train is waiting.
        var isVague = false
    }
    private struct Seen: Codable, Equatable { var place: Double, time: Int }

    /// The most a location can be off to be good, and to be of any use at all, in meters.
    static let good = 65.0, vague = 300.0
    /// How old one can be when it comes in, how long it's good for after that, and how long to carry on from it, in seconds.
    static let oldest = 15, fresh = 45, lasts = 20 * 60
    /// How close to a station a train that stands still is at it, in meters.
    private static let platform = 150.0
    /// How much of a delay is left at each stop after the next one. Trains make up for a minute or two, but hardly for more than that.
    static let keeps = 0.8, keepsLong = 0.98, long = 120
    /// - Parameter count: how many stops after the next one.
    public static func left(of late: Int, after count: Int) -> Int {
        let short = min(late, long)
        return Int((Double(short) * pow(keeps, Double(count)) + Double(late - short) * pow(keepsLong, Double(count))).rounded())
    }

    public let leg: LiveTripPlan.Leg
    /// How long trains usually take from leaving one station to getting to the next, in seconds, such as "ROCK-ORIN".
    private let usual: [String: Int]
    private var fix: Fix?
    /// The last good location, whether or not it could be trusted yet.
    private var last: Seen?
    /// Where it was when it last moved.
    private var anchor: Seen?
    /// Where and since when good locations say something else than `fix`.
    private var doubt: Seen?
    /// When the train would have got to each stop without any of this, by what BART said around the last good location.
    private var expected: [Int]?
    /// The time of a `fix` that BART has said something newer about. It doesn't count anymore.
    private var outdated: Int?
    /// The station that a vague location was close to.
    private var close: Seen?
    private var arrived: [Int: Int] = [:]
    /// The stop where the first location was, if it was at one. It can't tell whether the train is coming or going.
    private var startedAt: Int?
    /// How many locations in a row weren't standing at a station. One can be wrong.
    private var moves = 0
    /// How close to the end of a stretch still is the platform, in meters.
    private static let edge = 60.0
    private struct Furthest: Codable, Equatable { var stretch: Int, along: Double }
    /// How far it got on the stretch it was last on, by good locations. Optional, because trips saved by older versions don't have it.
    private var furthest: Furthest?
    /// The first location that said that it's on the way out again.
    private var turning: Seen?
    /// What the phone said last. Optional, because trips saved by older versions don't have it.
    private var latest: LiveSpot?
    /// How late a train can be by a phone that didn't move along the track yet, on top of what BART says, in seconds.
    private static let longest = 600
    /// Whether good locations ever moved along the track. Until then the first one can be wrong, such as from the Wi-Fi of a station. Optional,
    /// because trips saved by older versions don't have it.
    private var hasMoved: Bool?
    /// How much sooner than BART expects a phone can say that it's at the last stop, in seconds. That ends the trip, so it takes more to believe it.
    private static let soonest = 120
    /// Since when locations are somewhere else than the train goes.
    private var strayed: Int?
    /// Whether whoever has the phone clearly isn't on this train: they got off, or the trip is only being tried out somewhere else. Then nothing
    /// goes by the location, also not by where it was before.
    public private(set) var isAway = false
    /// How far from the track that is, in meters on top of what the location can be off, and for how long.
    static let away = 300.0, awayFor = 30
    /// How much later BART has to expect a train than before for that to be news, in seconds.
    private static let news = 30
    /// The most a vague location can leave of a delay.
    private var shift = 0

    public init(leg: LiveTripPlan.Leg, usual: [String: Int] = [:]) { (self.leg, self.usual) = (leg, usual) }

    public func isFor(_ other: LiveTripPlan.Leg) -> Bool { leg.trip == other.trip && leg.day == other.day && leg.stops.map(\.station) == other.stops.map(\.station) }

    // MARK: Where it is

    private func track(_ index: Int) -> BARTTracks.Stretch? {
        guard leg.stops.indices.contains(index + 1), index >= 0 else { return nil }
        return BARTTracks.shared.stretch(from: leg.stops[index].station, to: leg.stops[index + 1].station)
    }
    private func isTunnel(_ index: Int) -> Bool { BARTTracks.isTunnel(from: leg.stops[index].station, to: leg.stops[index + 1].station) }
    /// How far a stop is from the first one, in meters.
    private func offset(_ index: Int) -> Double { (0..<max(index, 0)).reduce(0) { $0 + (track($1)?.length ?? 0) } }
    private func run(_ index: Int) -> Double {
        let from = leg.stops[index], to = leg.stops[index + 1], length = track(index)?.length ?? 0
        // The schedule only has whole minutes. Nothing goes faster than 36 m/s
        return max(Double(usual["\(from.station)-\(to.station)"] ?? to.arrives - from.departs), length / 36 + 20, 30)
    }
    /// The first stop that it hasn't got to yet. Nil without a place.
    private var next: Int? { fix.map { $0.standing.map { $0 + 1 } ?? $0.stretch + 1 } }

    /// - Parameter now: a Unix time, because locations can come in long after they were made.
    public mutating func add(_ spot: LiveSpot, at now: Int) {
        // iOS can give the same one again, which is no second opinion
        guard spot.accuracy >= 0, (-5...Self.oldest).contains(now - spot.time), spot != latest else { return }
        if isOff(spot) {
            let since = strayed ?? spot.time
            strayed = since
            guard spot.time - since >= Self.awayFor else { return }
            isAway = true
            (fix, last, anchor, doubt, close, startedAt, shift) = (nil, nil, nil, nil, nil, nil, 0)
            (expected, outdated, furthest, turning, hasMoved) = (nil, nil, nil, nil, nil)
            return
        }
        (strayed, isAway) = (nil, false)
        guard spot.accuracy <= Self.vague else { return }
        let isFrozen = latest?.place == spot.place
        latest = spot
        guard spot.accuracy <= Self.good, let (index, along) = locate(spot) else { return addVague(spot) }
        // Underground, the exact same place again is a phone that lost its location. The train can have left long ago
        if isFrozen, spot.speed ?? 0 < 5, isTunnel(index) || along > (track(index)?.length ?? 0) - Self.platform && index + 2 < leg.stops.count && isTunnel(index + 1) { return }
        if turnsAround(index, along, spot) { return }
        // In a tunnel only a phone that moves like a train knows where it is
        if isTunnel(index), spot.speed ?? 0 < 5 { return addVague(spot) }
        if index != furthest?.stretch || along > furthest!.along { furthest = Furthest(stretch: index, along: along) }
        addGood(index, along, spot)
    }
    private func isOff(_ spot: LiveSpot) -> Bool {
        let limit = Self.away + 2 * spot.accuracy
        return !(0..<max(leg.stops.count - 1, 0)).contains { track($0).map { $0.locate(spot.place).off <= limit } ?? true }
    }
    private func locate(_ spot: LiveSpot) -> (index: Int, along: Double)? {
        var best: (index: Int, along: Double, off: Double)?
        for index in (fix?.stretch ?? 0)..<max(leg.stops.count - 1, fix?.stretch ?? 0) {
            guard let (along, off) = track(index)?.locate(spot.place) else { continue }
            // At a station it's still on the way there
            if best == nil || off + 20 < best!.off || isGoingBack(best!.index, spot) && off <= 60 + spot.accuracy { best = (index, along, off) }
        }
        return best.flatMap { $0.off <= 60 + spot.accuracy ? ($0.index, $0.along) : nil }
    }

    /// How far after a station trains can still be next to where they came in, in meters.
    private static let turned = 3000.0
    /// Whether it's further back than it was on a stretch. Trains don't do that, but they leave SFO next to the tracks that they came in on.
    private func isGoingBack(_ index: Int, _ spot: LiveSpot) -> Bool {
        guard let furthest, furthest.stretch == index, let along = track(index)?.locate(spot.place).along else { return false }
        return along < furthest.along - 50 - spot.accuracy
    }

    /// Two locations in a row, further and further back along the way in, say that the train has left the station on the way out.
    private mutating func turnsAround(_ index: Int, _ along: Double, _ spot: LiveSpot) -> Bool {
        guard let before = furthest, index == before.stretch + 1, index >= fix?.stretch ?? 0, along < Self.turned, spot.speed ?? 5 > 1.5, isGoingBack(before.stretch, spot) else {
            turning = nil
            return false
        }
        guard let first = turning, spot.time > first.time, spot.time - first.time <= Self.fresh, along >= first.place + 5 else {
            turning = turning ?? Seen(place: along, time: spot.time)
            return true
        }
        if arrived[index] == nil { arrived[index] = fix?.time ?? first.time }
        fix = Fix(stretch: index, along: along, speed: spot.speed, time: spot.time)
        (last, anchor, doubt, close, turning) = (Seen(place: offset(index) + along, time: spot.time), nil, nil, nil, nil)
        furthest = Furthest(stretch: index, along: along)
        return true
    }

    private mutating func addGood(_ index: Int, _ along: Double, _ spot: LiveSpot) {
        let place = offset(index) + along, before = last
        guard spot.time > before?.time ?? 0 else { return }
        last = Seen(place: place, time: spot.time)
        // One by itself can be anywhere, so it takes two that fit
        guard let before, spot.time - before.time <= Self.fresh, Self.fits(from: before, to: last!) else { return }
        if let fix, !Self.fits(from: Seen(place: offset(fix.stretch) + fix.along, time: fix.time), to: last!) || !isPossible(index, along, at: spot.time, after: fix) {
            // It could be the last one that was wrong, if this goes on. Someone else's hotspot can put a phone at another station for a while, but
            // doesn't move along the track
            let since = doubt ?? last!
            doubt = since
            let isMoving = place - since.place >= 200
            guard isPossible(index, along, at: spot.time, after: fix) || isMoving && fix.standing != nil && hasMoved != true, spot.time - since.time >= (isMoving ? 20 : 90), index >= fix.stretch else { return }
        }
        doubt = nil
        if anchor == nil || abs(place - anchor!.place) > 20 { anchor = last }
        let stands = spot.time - anchor!.time, length = track(index)?.length ?? 0
        let isStill = spot.speed.map { $0 < 1.5 } ?? (stands >= 8)
        var found = Fix(stretch: index, along: along, speed: spot.speed ?? (place - before.place) / Double(spot.time - before.time), time: spot.time)
        if isStill, along > length - Self.platform {
            found.standing = index + 1
        } else if isStill, along < Self.platform {
            found.standing = index
        } else {
            found.isHeld = isStill && stands >= 20 && !isTunnel(index)
        }
        if let stop = found.standing, arrived[stop] == nil { arrived[stop] = anchor!.time }
        // Never back to a stop that it has left
        if let next, found.standing ?? (index + 1) < next - (fix?.standing == nil ? 0 : 1) { return }
        if fix == nil, along > length - Self.edge { startedAt = index + 1 }
        moves = found.standing == nil ? moves + 1 : 0
        if moves > 1, spot.speed ?? 0 > 5 { hasMoved = true }
        fix = found
        close = nil
    }
    /// Whether a train can be there already. None is that much faster than usual.
    private func isPossible(_ index: Int, _ along: Double, at time: Int, after fix: Fix) -> Bool {
        func usual(_ index: Int, _ along: Double) -> Double {
            let length = track(index)?.length ?? 0
            return (0..<index).reduce(0) { $0 + run($1) } + TrainMotion.time(at: along / max(length, 1), of: run(index), length: length)
        }
        return Double(time - fix.time) >= (usual(index, along) - usual(fix.stretch, fix.along)) * 0.6 - 15
    }
    private static func fits(from a: Seen, to b: Seen) -> Bool {
        let far = b.place - a.place
        return far >= -100 && far <= 45 * Double(max(b.time - a.time, 0)) + 100
    }

    /// Only for getting further along: it's at a station that comes next, by two locations that say so.
    private mutating func addVague(_ spot: LiveSpot) {
        guard let fix, let next, spot.time > fix.time else { return }
        let places = leg.stops.indices.compactMap { index in Self.place(of: index, leg).map { (index, $0.distance(to: spot.place)) } }
        guard let (stop, away) = places.min(by: { $0.1 < $1.1 }), stop >= next, away <= 200 + spot.accuracy else { return close = nil }
        guard let known = close, known.place == Double(stop) else { return close = Seen(place: Double(stop), time: spot.time) }
        guard spot.time - known.time >= 10 else { return }
        // No train is that much faster than usual
        let start = fix.standing ?? fix.stretch
        let least = (start..<stop).reduce(0.0) { $0 + run($1) } - (fix.standing == nil ? TrainMotion.time(at: fix.along / max(track(start)?.length ?? 1, 1), of: run(start), length: track(start)?.length ?? 1) : 0)
        guard Double(spot.time - fix.time) >= least * 0.6 else { return }
        self.fix = Fix(stretch: min(stop, leg.stops.count - 2), along: stop == leg.stops.count - 1 ? track(stop - 1)?.length ?? 0 : 0, time: known.time, standing: stop, isVague: true)
        arrived[stop] = known.time
        close = nil
        (last, anchor, doubt) = (nil, nil, nil)
    }
    private static func place(of index: Int, _ leg: LiveTripPlan.Leg) -> LivePlace? { BARTTracks.shared.places[leg.stops[index].station] }

    // MARK: When it gets there

    /// - Parameters:
    ///   - base: when the train is at each stop without any of this.
    ///   - asOf: when BART said that. Nil if it isn't known.
    public func estimate(base: [LiveTripPlan.Visit], asOf: Int?, at now: Int) -> Estimate? {
        guard var fix, base.count == leg.stops.count, (0...Self.lasts).contains(max(now - fix.time, 0)) else { return nil }
        // Moving along the platform of a stop that it has been at is leaving it
        if fix.standing == nil, fix.stretch + 2 < base.count, arrived[fix.stretch + 1] != nil && moves > 1 || startedAt == fix.stretch + 1 && base[fix.stretch + 1].hasLeft,
           let length = track(fix.stretch)?.length, fix.along > length - Self.edge { (fix.stretch, fix.along) = (fix.stretch + 1, 0) }
        let isGood = !fix.isVague && now - fix.time <= Self.fresh
        let found: Estimate
        if let stop = fix.standing {
            let came = arrived[stop] ?? fix.time, isLast = stop == base.count - 1
            if fix.isVague {
                // It's there, or nearly. That it's still there nobody knows
                let arrives = min(base[stop].arrives, came + (isLast ? 30 : 0))
                let late = min(max(came - base[stop].arrives, min(shift, 0)), max(shift, 0))
                found = Estimate(stop: stop, arrives: arrives, departs: max(arrives, base[stop].departs + late), isGood: false, isHeld: false)
            } else {
                found = Estimate(stop: stop, arrives: came, departs: max(base[stop].departs, (isGood ? now : fix.time) + 10), isGood: isGood, isHeld: false)
            }
        } else {
            guard let length = track(fix.stretch)?.length else { return nil }
            let left = TrainMotion.left(along: fix.along, speed: fix.speed, length: length, usual: run(fix.stretch), isHeld: fix.isHeld)
            let arrives = (fix.isHeld && isGood ? now : fix.time) + Int(left.rounded())
            // It isn't there yet when a good location says so
            found = Estimate(stop: fix.stretch + 1, arrives: isGood ? max(arrives, now + 5) : arrives, departs: nil, isGood: isGood, isHeld: fix.isHeld && isGood)
        }
        // BART has seen the train since, so it knows better
        if !isGood, asOf ?? 0 > fix.time + Self.oldest, now > (found.departs ?? found.arrives) + 30 { return nil }
        // That's another train
        guard (-300...3600).contains(late(found, base)) else { return nil }
        // Or the first location was wrong, and nothing better came since. BART would know about a train that waits this long
        if hasMoved != true, asOf != nil, late(found, base) > Self.longest { return nil }
        // A phone that seems to stand at a station while BART saw the train leave that one and more has it wrong
        if fix.standing != nil || fix.isHeld, now - (asOf ?? 0) < 150, base.lastIndex(where: { $0.hasLeft }) ?? 0 > found.stop { return nil }
        // So is someone's hotspot that seems to be at the last stop
        if fix.standing == base.count - 1, base[found.stop].isLive, found.arrives - base[found.stop].arrives < -Self.soonest { return nil }
        return found
    }
    /// How much later than without this, where it matters for the stops after.
    private func late(_ found: Estimate, _ base: [LiveTripPlan.Visit]) -> Int {
        found.departs.map { $0 - base[found.stop].departs } ?? found.arrives - base[found.stop].arrives
    }

    /// What is known about the train, with this worked in.
    /// - Parameter train: from BART's predictions.
    /// - Returns: nil when there is nothing to add. Then `train` is the best there is.
    public mutating func applied(to train: LiveTrain?, at now: Int) -> (train: LiveTrain, estimate: Estimate)? {
        let base = leg.visits(train: train, at: now)
        guard let found = estimate(base: base, asOf: train?.asOf, at: now), let fix else { return nil }
        if now - fix.time <= Self.oldest || expected?.count != base.count {
            expected = base.map(\.arrives)
        } else if !found.isGood, train?.asOf ?? 0 > fix.time + Self.oldest, found.departs == nil, let before = expected?[found.stop], base[found.stop].arrives - before >= Self.news, base[found.stop].arrives > found.arrives {
            // BART says that something held it up since. Carrying on from the last location can't know that
            outdated = fix.time
        }
        if outdated == fix.time { return nil }
        // BART knows newer things than a location from a while ago, also when the train is sooner than that
        if !found.isGood, found.departs == nil, base[found.stop].isLive, train?.asOf ?? 0 > fix.time + Self.fresh, found.arrives - base[found.stop].arrives >= Self.news { return nil }
        let late = late(found, base)
        shift = late
        var shown = train ?? LiveTrain()
        shown.seen = fix.isVague ? nil : fix.time
        // It left those early enough to be where it is now
        var latest = min(found.arrives, now)
        for index in stride(from: found.stop - 1, through: 0, by: -1) {
            let departs = min(base[index].departs, latest - 1, found.arrives - (index == found.stop - 1 ? max(leg.stops[index + 1].arrives - leg.stops[index].departs, 0) : 0))
            let arrives = min(base[index].arrives, departs)
            latest = arrives
            guard !base[index].isSkipped else { continue }
            let platform = shown.stops[leg.stops[index].station]?.platform
            shown.stops[leg.stops[index].station] = .init(arrives: arrives, departs: departs, hasLeft: true, platform: platform)
        }
        for (index, stop) in leg.stops.enumerated().dropFirst(found.stop) {
            var one = shown.stops[stop.station] ?? .init()
            guard !one.isSkipped else { continue }
            if index == found.stop {
                one.arrives = found.arrives
                one.departs = max(found.arrives, found.departs ?? base[index].departs + late)
                // The clock alone would say that it has left
                (one.hasLeft, one.isLive) = (false, found.isGood || one.isLive)
            } else {
                let rest = Self.left(of: late, after: index - found.stop)
                (one.arrives, one.departs, one.hasLeft) = (base[index].arrives + rest, base[index].departs + rest, false)
            }
            shown.stops[stop.station] = one
        }
        return (shown, found)
    }

    /// Where the train was by the last good location, for `MotionTracker`.
    var lastGoodPlace: (stretch: Int, along: Double, standing: Int?, time: Int)? {
        fix.flatMap { $0.isVague ? nil : ($0.stretch, $0.along, $0.standing, $0.time) }
    }

    // MARK: For everyone else

    /// Where the train is, to tell Arrival's server. Only when that's certain, and only between two stations.
    /// - Parameter id: made up for this stretch.
    public func report(id: UUID, at now: Int) -> RideReport? {
        guard let fix, !fix.isVague, fix.standing == nil, now - fix.time <= Self.oldest else { return nil }
        return RideReport(id: id, trip: leg.trip, day: leg.day, from: leg.stops[fix.stretch].station, to: leg.stops[fix.stretch + 1].station,
                          time: fix.time, along: Int(fix.along), speed: fix.speed.map { Int($0.rounded()) }, isHeld: fix.isHeld)
    }
}
