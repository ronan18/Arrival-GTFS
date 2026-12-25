import XCTest
@testable import ArrivalLive

/// Hundreds of rides that nobody picked by hand. Each one has a number, to see it again.
///
/// The limits are what it did when they were set, with some room. When one fails, first find out which rides got worse. How often things go wrong here
/// says little about real phones, because how phones and BART are wrong is made up too. That it gets worse does.
final class RideSimulationTests: XCTestCase {
    private enum Network: CaseIterable { case on, off, flapping }
    private struct Outcome {
        /// How far off the arrival was a minute before, and when it would have said to get off, from when the train got in.
        var base: Int?, own: Int?, alertBase: Int?, alertOwn: Int?, over: Int?, overBase: Int?
        var problems: Set<String> = []
    }
    private static let usual: [String: Int] = {
        var all: [String: [Int]] = [:]
        for trip in timetable { for (a, b) in zip(trip.stops, trip.stops.dropFirst()) { all["\(a.station)-\(b.station)", default: []].append(max(b.arr - a.dep, Int((BARTTracks.shared.stretch(from: a.station, to: b.station)?.length ?? 0) / 32) + 25)) } }
        return all.mapValues { $0.reduce(0, +) / $0.count }
    }()
    /// Runs something for each number at the same time, and always gives it back in the same order.
    private func each<Value>(_ count: Int, _ make: @escaping (Int) -> Value) -> [Value] {
        var found = [Value?](repeating: nil, count: count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let one = make(index)
            lock.withLock { found[index] = one }
        }
        return found.map { $0! }
    }

    /// The same steps as `ActiveTrip` in the app: every location, and everything else every 5 seconds.
    private func ride(_ number: Int, gps: SimGPS, network: Network) -> Outcome {
        var random = SimRandom(number)
        let trip = timetable[random.i(0, timetable.count - 1)], count = trip.stops.count, first = random.i(0, count - 2), last = random.i(first + 1, count - 1)
        let train = SimTrain(trip, first, last, &random), feed = SimFeed(train, &random), plan = LiveTripPlan(legs: [train.leg])!
        var phone = SimPhone(train, gps, &random), estimator = RideEstimator(leg: train.leg, usual: Self.usual), out = Outcome()
        var trains: [LiveTrain?] = [nil], bases = trains, latest = trains, passed = 0, passedBase = 0
        let end = train.arrives.last!, stop = train.stations.count - 1
        for now in train.departs[0] - 40...end + 900 {
            for spot in phone.spots(now) { estimator.add(spot, at: now) }
            if gps == .restart, now % 97 == 0 {
                let again = try? JSONDecoder().decode(RideEstimator.self, from: JSONEncoder().encode(estimator))
                if again != estimator { out.problems.insert("changed by saving it") }
                estimator = again ?? estimator
            }
            guard now % 5 == 0 else { continue }
            if now % 15 == 0, network == .on || network == .off && now < train.departs[0] || network == .flapping && now / 40 % 5 == 0 { latest = [feed.feed(now)] }
            let merged = latest == trains ? latest : plan.updating(trains, with: latest), mergedBase = latest == bases ? latest : plan.updating(bases, with: latest)
            let shown = [estimator.applied(to: merged[0], at: now)?.train ?? merged[0]]
            trains = plan.remembering(merged, shown: shown, at: now)
            bases = plan.remembering(mergedBase, at: now)
            let own = train.leg.visits(train: shown[0], at: now), base = train.leg.visits(train: mergedBase[0], at: now)
            let status = plan.status(trains: shown, at: now), statusBase = plan.status(trains: mergedBase, at: now)
            if out.over == nil {
                let left = (own.lastIndex { $0.hasLeft } ?? -1) + 1, leftBase = (base.lastIndex { $0.hasLeft } ?? -1) + 1, really = (train.departs.lastIndex { $0 <= now - 20 } ?? -1) + 1
                if left < passed, leftBase >= passedBase, left < really { out.problems.insert("back to a stop it had passed") }
                (passed, passedBase) = (max(passed, left), max(passedBase, leftBase))
                if out.alertOwn == nil, status.isArriving == true || status.phase == .arrived { out.alertOwn = now - end }
                if status.phase == .arrived { out.over = now - end }
            }
            if out.overBase == nil {
                if out.alertBase == nil, statusBase.isArriving == true || statusBase.phase == .arrived { out.alertBase = now - end }
                if statusBase.phase == .arrived { out.overBase = now - end }
            }
            if out.own == nil, end - now <= 60 { (out.base, out.own) = (abs(base[stop].arrives - end), abs(own[stop].arrives - end)) }
            if out.over != nil, out.overBase != nil, out.own != nil { break }
        }
        if out.over == nil { out.problems.insert("never over") }
        return out
    }

    func testKnowsEveryTrack() {
        XCTAssertGreaterThan(timetable.count, 300)
        for trip in timetable { for (a, b) in zip(trip.stops, trip.stops.dropFirst()) { XCTAssertNotNil(BARTTracks.shared.stretch(from: a.station, to: b.station), "\(a.station) to \(b.station)") } }
    }
    func testRides() {
        let rides = 15, kinds = SimGPS.allCases.flatMap { gps in Network.allCases.map { (gps, $0) } }
        let all = each(kinds.count * rides) { self.ride($0 % rides + 1, gps: kinds[$0 / rides].0, network: kinds[$0 / rides].1) }
        var late: [String] = [], early: [String] = [], located = 0
        for (index, (gps, network)) in kinds.enumerated() {
            let some = Array(all[index * rides..<(index + 1) * rides]), name = "\(gps), network \(network)"
            for (number, one) in some.enumerated() {
                for problem in one.problems where problem.hasPrefix("back") ? gps == .perfect && network == .on : true { XCTFail("\(problem): ride \(number + 1), \(name)") }
                // Someone who would have heard it in time without a location has to hear it with one
                if gps != .none, gps != .coarse, network == .on {
                    located += 1
                    if let own = one.alertOwn, let base = one.alertBase, (-120 ... -10).contains(base), own > 0 { late.append("\(number + 1) \(gps) by \(own)") }
                    if one.over ?? 0 < -120, one.overBase ?? 0 >= -120 { early.append("\(number + 1) \(gps) by \(-one.over!)") }
                }
            }
            func mean(_ values: [Int]) -> Int { values.reduce(0, +) / max(values.count, 1) }
            let base = mean(some.compactMap(\.base)), own = mean(some.compactMap(\.own))
            if gps == .none || gps == .coarse { XCTAssertEqual(base, own, name) } else { XCTAssertLessThanOrEqual(own, max(base, 5), "further off with a location: \(name)") }
            if network == .off, ![.none, .coarse, .noSpeed, .sparse].contains(gps) { XCTAssertLessThan(own * 3, base, "without a network a location has to help a lot: \(name)") }
        }
        XCTAssertLessThanOrEqual(late.count * 100, located * 1, "said it after the train got in: \(late)")
        XCTAssertLessThanOrEqual(early.count * 100, located, "over long before the train got in: \(early)")
    }
    /// Trains leave SFO next to the tracks that they came in on.
    func testLeavingSFO() {
        let through = timetable.filter { $0.stops.dropFirst().dropLast().contains { $0.station == "SFIA" } }, count = 60
        XCTAssertFalse(through.isEmpty)
        for (gps, most) in [(SimGPS.perfect, 0), (.noSpeed, 6), (.real, 8), (.lying, 10)] {
            let wrong = each(count) { number -> Bool in
                var random = SimRandom(number + 5)
                let trip = through[random.i(0, through.count - 1)], at = trip.stops.firstIndex { $0.station == "SFIA" }!
                let train = SimTrain(trip, random.i(0, at - 1), random.i(at + 1, trip.stops.count - 1), &random, holds: false), feed = SimFeed(train, &random), stop = train.stations.firstIndex(of: "SFIA")!
                var phone = SimPhone(train, gps, &random), estimator = RideEstimator(leg: train.leg, usual: Self.usual), wrong = 0
                for now in train.departs[0] - 40..<train.arrives[stop + 1] {
                    for spot in phone.spots(now) { estimator.add(spot, at: now) }
                    if now > train.departs[stop] + 25, let found = estimator.applied(to: feed.feed(now), at: now)?.estimate, found.stop <= stop { wrong += 1 }
                }
                return wrong > 5
            }
            XCTAssertLessThanOrEqual(wrong.count { $0 }, most, "\(gps): \(wrong.indices.filter { wrong[$0] })")
        }
    }

    private enum Boards { case planned, next, nothing }
    /// Which train someone got on, among all that leave the station around then.
    private func finding(_ number: Int, _ boards: Boards, gps: SimGPS) -> (finding: TripFollower.Finding?, right: TripFollower.Finding)? {
        var random = SimRandom(number + 7000)
        let trip = timetable[random.i(0, timetable.count - 1)], from = random.i(0, trip.stops.count - 2), station = trip.stops[from].station, leaves = trip.stops[from].dep
        var near: [(train: SimTrain, feed: SimFeed)] = []
        for other in timetable {
            guard let index = other.stops.dropLast().firstIndex(where: { $0.station == station }), abs(other.stops[index].dep - leaves - 600) < 1800 else { continue }
            let train = SimTrain(other, index, other.stops.count - 1, &random, late: random.i(0, 150), holds: false)
            near.append((train, SimFeed(train, &random)))
        }
        guard let planned = near.firstIndex(where: { $0.train.leg.trip == trip.trip }) else { return nil }
        let later = near.indices.filter { (60..<1500).contains(near[$0].train.departs[0] - near[planned].train.departs[0]) && near[$0].train.stations[1] == near[planned].train.stations[1] }
        var on = planned
        if boards == .next { guard let next = later.min(by: { near[$0].train.departs[0] < near[$1].train.departs[0] }) else { return nil }; on = next }
        let train = near[on].train, places = BARTTracks.shared.places, platform = places[station]!
        var phone = SimPhone(train, gps, &random), follower = TripFollower(), known = [LiveTrain?](repeating: nil, count: near.count), last: LiveSpot?
        if boards == .nothing { phone.away = { _ in platform } }
        for now in near[planned].train.departs[0] - 400..<(boards == .nothing ? train.departs[0] + 900 : train.arrives.last! - 5) {
            if now < train.arrives[0], phone.away == nil {
                if now % 3 == 0 { last = LiveSpot(place: shiftPlace(platform, random.gauss() * 20, random.gauss() * 20), accuracy: undergroundStations.contains(station) ? random.u(60, 150) : random.u(8, 40), time: now) }
            } else if let spot = phone.spots(now).last { last = spot }
            guard now % 5 == 0, let spot = last else { continue }
            if now % 15 == 0 { for index in near.indices { let newer = near[index].feed.feed(now); known[index] = known[index]?.updated(with: newer) ?? newer } }
            let runs = near.indices.map { LiveRun(leg: near[$0].train.leg, train: known[$0]) }
            if let found = follower.look(spot, planned: runs[planned], others: runs.indices.filter { $0 != planned }.map { runs[$0] }, places: places, at: now) {
                return (found, boards == .planned ? .boarded : found == .missed || boards == .nothing ? .missed : .other(trip: train.leg.trip, day: train.leg.day))
            }
        }
        return (nil, boards == .planned ? .boarded : .missed)
    }
    func testFindsTheRightTrain() {
        let count = 80
        // How many can be wrong. Saying nothing isn't wrong
        for (boards, gps, most) in [(Boards.planned, SimGPS.perfect, 0), (.planned, .tunnelStuck, 0), (.planned, .real, 8), (.planned, .wrongWifi, 3), (.planned, .noSpeed, 1),
                                    (.next, .perfect, 4), (.next, .real, 8), (.nothing, .perfect, 0), (.nothing, .real, 0)] {
            let all = each(count) { self.finding($0, boards, gps: gps) }
            let wrong = all.indices.filter { all[$0].map { $0.finding != nil && $0.finding != $0.right } == true }
            XCTAssertLessThanOrEqual(wrong.count, most, "\(boards), \(gps): \(wrong)")
            // Someone who stays behind is always told
            if boards == .nothing { XCTAssertTrue(all.allSatisfy { $0 == nil || $0?.finding == .missed }, "\(gps)") }
        }
    }
}
