import XCTest
@testable import ArrivalLive

/// Replays made-up rides with a phone's locations spoiled in all the ways that happen on BART.
final class RideEstimatorTests: XCTestCase {
    private struct Map: Decodable {
        struct Track: Decodable { let from: String, to: String, path: [[Double]] }
        let tracks: [Track]
    }
    private static let map = try! JSONDecoder().decode(Map.self, from: Data(BARTTracks.json.utf8))
    private static let start = 100_000

    /// A train that really runs, and how BART and a phone see it.
    private struct Ride {
        let leg: LiveTripPlan.Leg
        /// When it really is at each stop.
        var arrives: [Int] = [], departs: [Int] = []
        /// Stands still in the middle of a stretch, for some time.
        let hold: (stretch: Int, time: Int)?
        let runs: [Int]
        let paths: [[LivePlace]]
        let lengths: [Double]

        /// - Parameter late: how much longer than planned each stretch takes.
        init(_ stations: [String], run: Int = 200, late: Int = 0, hold: (stretch: Int, time: Int)? = nil) {
            var stops: [LiveTripPlan.Stop] = [], time = RideEstimatorTests.start
            for (index, station) in stations.enumerated() {
                stops.append(.init(station: station, name: station, sequence: index, arrives: time, departs: time + 30))
                time += 30 + run
            }
            var leg = LiveTripPlan.Leg(trip: "7", day: "20261223", destination: "Antioch", color: nil, stops: stops)
            leg.isBoarded = true
            (self.leg, self.hold) = (leg, hold)
            let pairs = Array(zip(stations, stations.dropFirst()))
            lengths = pairs.map { BARTTracks.shared.stretch(from: $0, to: $1)!.length }
            paths = pairs.map { a, b in
                let found = RideEstimatorTests.map.tracks.first { Set([$0.from, $0.to]) == [a, b] }!
                let path = found.path.map { LivePlace(latitude: $0[0], longitude: $0[1]) }
                return found.from == a ? path : path.reversed()
            }
            runs = pairs.map { _ in run + late }
            time = RideEstimatorTests.start
            for index in stations.indices {
                arrives.append(time)
                departs.append(time + 30)
                if index < runs.count { time += 30 + runs[index] + (hold?.stretch == index ? hold!.time : 0) }
            }
        }
        func along(_ time: Int) -> (stretch: Int, along: Double) {
            let index = min(departs.lastIndex { $0 <= time } ?? 0, runs.count - 1)
            var after = Double(time - departs[index])
            // It brakes, waits and goes on
            if let hold, hold.stretch == index, after > Double(runs[index]) / 2 { after = max(Double(runs[index]) / 2, after - Double(hold.time)) }
            return (index, TrainMotion.share(after: after, of: Double(runs[index]), length: lengths[index]) * lengths[index])
        }
        func place(_ time: Int) -> LivePlace {
            let (index, along) = along(time)
            var left = along
            for (a, b) in zip(paths[index], paths[index].dropFirst()) {
                let length = a.distance(to: b)
                if left <= length { return LivePlace(latitude: a.latitude + (b.latitude - a.latitude) * left / length, longitude: a.longitude + (b.longitude - a.longitude) * left / length) }
                left -= length
            }
            return paths[index].last!
        }
        func spot(_ time: Int) -> LiveSpot {
            LiveSpot(place: place(time), accuracy: 10, time: time, speed: max(0, along(time + 1).along - along(time).along))
        }
        /// BART's predictions: as planned, until it sees the train leave a stop.
        func bart(_ time: Int) -> LiveTrain {
            let left = departs.lastIndex { $0 + 10 <= time }
            let late = left.map { max(departs[$0] - leg.stops[$0].departs, 0) } ?? 0
            var train = LiveTrain(asOf: time)
            for (index, stop) in leg.stops.enumerated() where index > left ?? -1 {
                train.stops[stop.station] = .init(arrives: stop.arrives + late, departs: stop.departs + late, isLive: true)
            }
            return train
        }
    }
    private struct Result {
        /// How far off the arrival at the last stop was, by how long before.
        var off: [(ahead: Int, base: Int, own: Int, estimate: RideEstimator.Estimate?)] = []
        var next: [Int] = [], arriving: [Int] = []
        var baseArriving: Int?
        var estimator: RideEstimator
        var scores: [RideScore] = []
    }
    /// - Parameters:
    ///   - gps: what the phone gets at a time. Nil for nothing.
    ///   - online: whether there is a network.
    private func replay(_ ride: Ride, restartAt: Int? = nil, online: (Int) -> Bool = { _ in true }, bart: ((Int) -> LiveTrain)? = nil, gps: (Int) -> LiveSpot?, file: StaticString = #filePath, line: UInt = #line) throws -> Result {
        var result = Result(estimator: RideEstimator(leg: ride.leg)), train: LiveTrain?, scorer = RideScorer(leg: ride.leg)
        let plan = try XCTUnwrap(LiveTripPlan(legs: [ride.leg])), last = ride.leg.stops.count - 1
        var passed = 0, wasNext = false, wasArriving = false
        for now in Self.start...(ride.arrives[last] + 120) {
            if now == restartAt { result.estimator = try JSONDecoder().decode(RideEstimator.self, from: JSONEncoder().encode(result.estimator)) }
            if now % 15 == 0, online(now) { let newer = bart?(now) ?? ride.bart(now); train = train?.updated(with: newer) ?? newer }
            if let spot = gps(now) { result.estimator.add(spot, at: now) }
            guard now % 2 == 0 else { continue }
            let base = plan.visits(leg: 0, train: train, at: now), applied = result.estimator.applied(to: train, at: now)
            let own = applied.map { plan.visits(leg: 0, train: $0.train, at: now) } ?? base
            result.scores += scorer.look(base: base, own: own, isGood: applied?.estimate.isGood == true, isLocated: applied != nil, at: now)
            train = plan.remembering([train], shown: [applied?.train ?? train], at: now)[0]
            for (a, b) in zip(own, own.dropFirst()) {
                XCTAssertLessThanOrEqual(a.arrives, a.departs, file: file, line: line)
                XCTAssertLessThanOrEqual(a.departs, b.arrives, "stops out of order at \(now - Self.start)", file: file, line: line)
            }
            // Never back to a stop that was passed
            let left = own.lastIndex { $0.hasLeft }.map { $0 + 1 } ?? 0
            XCTAssertGreaterThanOrEqual(left, passed, "back at \(now - Self.start)", file: file, line: line)
            passed = max(passed, left)
            result.off.append((ride.arrives[last] - now, base[last].arrives - ride.arrives[last], own[last].arrives - ride.arrives[last], applied?.estimate))
            let isNext = own[last - 1].hasLeft && !own[last].hasLeft
            if isNext, !wasNext { result.next.append(now) }
            let isArriving = own[last - 1].hasLeft && now >= LiveTripPlan.arriving(own)
            if isArriving, !wasArriving { result.arriving.append(now) }
            (wasNext, wasArriving) = (isNext, isArriving || wasArriving)
            if result.baseArriving == nil, base[last - 1].hasLeft, now >= LiveTripPlan.arriving(base) { result.baseArriving = now }
        }
        result.scores += scorer.finish()
        XCTAssertEqual(result.next.count, 1, "next stop", file: file, line: line)
        XCTAssertEqual(result.arriving.count, 1, "arriving", file: file, line: line)
        return result
    }
    private func errors(_ result: Result, _ range: ClosedRange<Int>) -> (base: Int, own: Int) {
        let some = result.off.filter { range.contains($0.ahead) }
        return (some.map { abs($0.base) }.max() ?? 0, some.map { abs($0.own) }.max() ?? 0)
    }
    private let above = ["MCAR", "ROCK"], long = ["LAFY", "WCRK", "PHIL", "CONC"]

    func testKnowsTheTunnels() {
        XCTAssertTrue(BARTTracks.isTunnel(from: "EMBR", to: "WOAK"))
        XCTAssertTrue(BARTTracks.isTunnel(from: "WOAK", to: "EMBR"))
        XCTAssertFalse(BARTTracks.isTunnel(from: "MCAR", to: "ROCK"))
        for station in long { XCTAssertNotNil(BARTTracks.shared.places[station]) }
    }
    func testTimeLeft() {
        func left(_ along: Double, _ speed: Double?, held: Bool = false) -> Double { TrainMotion.left(along: along, speed: speed, length: 4000, usual: 200, isHeld: held) }
        XCTAssertEqual(left(0, 0), 200, accuracy: 1)
        XCTAssertEqual(left(2000, nil), 100, accuracy: 1)
        XCTAssertEqual(left(2000, 0, held: true), 110, accuracy: 1)
        XCTAssertEqual(left(4000, 0), 0, accuracy: 1)
        // Slower than usual takes longer
        XCTAssertGreaterThan(left(2000, 12), left(2000, 25))
        // Braking from 20 m/s with 200 m to go
        XCTAssertEqual(left(3800, 20), 20, accuracy: 3)
    }
    func testOnTime() throws {
        let ride = Ride(long), result = try replay(ride) { ride.spot($0) }
        XCTAssertLessThan(errors(result, 5...180).own, 15)
        XCTAssertEqual(Double(result.arriving[0]), Double(ride.arrives[3] - 45), accuracy: 12)
    }
    func testSlowTrain() throws {
        let ride = Ride(long, late: 60), result = try replay(ride) { ride.spot($0) }, off = errors(result, 5...60)
        XCTAssertGreaterThan(off.base, 45)
        XCTAssertLessThan(off.own, off.base / 2)
        // Without it, this came a minute too early
        XCTAssertLessThan(try XCTUnwrap(result.baseArriving), ride.arrives[3] - 90)
        XCTAssertTrue((20...75).contains(ride.arrives[3] - result.arriving[0]), "\(ride.arrives[3] - result.arriving[0])")
        XCTAssertEqual(result.scores.map(\.station), ["WCRK", "PHIL", "CONC"])
        for score in result.scores {
            XCTAssertEqual(score.looks.count, 3)
            XCTAssertTrue(score.looks.allSatisfy(\.isGood))
        }
    }
    func testHeldBetweenStations() throws {
        let ride = Ride(long, hold: (2, 240)), result = try replay(ride) { ride.spot($0) }
        XCTAssertTrue(result.off.contains { $0.estimate?.isHeld == true })
        XCTAssertTrue((20...75).contains(ride.arrives[3] - result.arriving[0]), "\(ride.arrives[3] - result.arriving[0])")
        XCTAssertLessThan(try XCTUnwrap(result.baseArriving), ride.arrives[3] - 200)
        XCTAssertLessThan(errors(result, 5...90).own, 25)
    }
    func testNoLocationChangesNothing() throws {
        let ride = Ride(long, late: 30), result = try replay(ride) { _ in nil }
        XCTAssertTrue(result.off.allSatisfy { $0.estimate == nil && $0.own == $0.base })
        XCTAssertEqual(result.arriving[0], result.baseArriving)
        // Nothing to compare
        XCTAssertTrue(result.scores.isEmpty)
    }
    /// Nothing may come later than without location, unless good ones showed that the train wasn't there yet.
    private func assertAlertsInTime(_ ride: Ride, _ result: Result, file: StaticString = #filePath, line: UInt = #line) {
        let truth = ride.arrives[ride.arrives.count - 1]
        XCTAssertLessThanOrEqual(result.arriving[0], max(result.baseArriving ?? .max, truth - 10), "too late: \(result.arriving[0] - truth)", file: file, line: line)
    }
    func testBadLocations() throws {
        let ride = Ride(long, late: 20), mid = ride.departs[2] + 60
        // Lost halfway, and never back
        assertAlertsInTime(ride, try replay(ride) { $0 < mid ? ride.spot($0) : nil })
        // Lost for the middle, back near the end
        assertAlertsInTime(ride, try replay(ride) { (ride.departs[0] + 60..<mid).contains($0) ? nil : ride.spot($0) })
        // Stuck at the second station, said again and again with the time of now
        let stuck = ride.place(ride.departs[1] - 5)
        assertAlertsInTime(ride, try replay(ride) { $0 < ride.departs[1] ? ride.spot($0) : LiveSpot(place: stuck, accuracy: 200, time: $0, speed: nil) })
        // Jumps of half a kilometer, every fourth
        assertAlertsInTime(ride, try replay(ride) { now in
            guard now % 4 == 0 else { return ride.spot(now) }
            return LiveSpot(place: ride.place(min(now + 25, ride.arrives[3])), accuracy: 20, time: now, speed: 15)
        })
        // Always half a minute old when they come in
        let old = try replay(ride) { ride.spot($0 - 30) }
        XCTAssertTrue(old.off.allSatisfy { $0.estimate == nil })
        // Only vague ones
        let vague = try replay(ride) { LiveSpot(place: ride.place($0), accuracy: 200, time: $0) }
        XCTAssertTrue(vague.off.allSatisfy { $0.estimate?.isHeld != true && $0.estimate?.isGood != true })
        assertAlertsInTime(ride, vague)
        // Now and then
        assertAlertsInTime(ride, try replay(ride) { $0 % 40 < 6 ? ride.spot($0) : nil })
        // Somewhere else altogether
        let away = try replay(ride) { LiveSpot(place: LivePlace(latitude: 37.5, longitude: -122), accuracy: 5, time: $0, speed: 20) }
        XCTAssertTrue(away.off.allSatisfy { $0.estimate == nil })
    }
    func testStuckGoodLocationAboveGroundRecovers() throws {
        // The phone insists on a wrong place for a while, then it's right again
        let ride = Ride(long), stuck = ride.place(ride.departs[1] + 60)
        let result = try replay(ride) { (ride.departs[1] + 60..<ride.departs[1] + 150).contains($0) ? LiveSpot(place: stuck, accuracy: 30, time: $0, speed: 0) : ride.spot($0) }
        XCTAssertLessThan(errors(result, 5...90).own, 15)
    }
    func testTunnel() throws {
        // Above ground to West Oakland, then under the bay without anything
        let stations = ["LAKE", "WOAK", "EMBR", "MONT"], ride = Ride(stations, run: 400, late: 60), lost = ride.departs[1] + 70
        let result = try replay(ride) { $0 < lost ? ride.spot($0) : nil }
        assertAlertsInTime(ride, result)
        // A phone that thinks it stayed behind isn't on a held train
        let behind = ride.place(lost)
        for accuracy in [30.0, 65, 150] {
            let stuck = try replay(ride) { $0 < lost ? ride.spot($0) : LiveSpot(place: behind, accuracy: accuracy, time: $0, speed: 0) }
            XCTAssertTrue(stuck.off.allSatisfy { $0.estimate?.isHeld != true })
            assertAlertsInTime(ride, stuck)
        }
        // The app is closed and opened again in there
        let again = try replay(ride, restartAt: lost + 60) { $0 < lost ? ride.spot($0) : nil }
        XCTAssertEqual(again.arriving, result.arriving)
    }
    func testNoNetwork() throws {
        // BART's last word is from before it left, and the train is much slower
        let ride = Ride(long, late: 60), offline = { (now: Int) in now < ride.departs[0] }
        let result = try replay(ride, online: offline) { ride.spot($0) }
        XCTAssertLessThan(errors(result, 5...60).own, 25)
        XCTAssertGreaterThan(errors(result, 5...60).base, 150)
        XCTAssertTrue((15...75).contains(ride.arrives[3] - result.arriving[0]), "\(ride.arrives[3] - result.arriving[0])")
        // Neither
        let mid = ride.departs[1] + 60
        assertAlertsInTime(ride, try replay(ride, online: offline) { $0 < mid ? ride.spot($0) : nil })
        let flapping = try replay(ride, online: { $0 / 30 % 5 == 0 }) { $0 / 20 % 3 == 0 ? ride.spot($0) : nil }
        assertAlertsInTime(ride, flapping)
    }
    func testStopsGoingByItAfterAWhile() throws {
        let ride = Ride(long)
        var estimator = RideEstimator(leg: ride.leg)
        for now in ride.departs[0] + 50..<ride.departs[0] + 60 { estimator.add(ride.spot(now), at: now) }
        let now = ride.departs[0] + 60
        XCTAssertNotNil(estimator.applied(to: nil, at: now))
        XCTAssertNil(estimator.applied(to: nil, at: now + 21 * 60))
        // One location by itself isn't enough
        var other = RideEstimator(leg: ride.leg)
        other.add(ride.spot(now), at: now)
        XCTAssertNil(other.applied(to: nil, at: now))
    }
    func testClearlyNotOnTheTrain() throws {
        let ride = Ride(long, late: 60), vermont = LivePlace(latitude: 44.476, longitude: -73.212)
        // Trying out a trip from the other side of the country, with any kind of location
        for accuracy in [10.0, 200, 3000] {
            let result = try replay(ride) { LiveSpot(place: vermont, accuracy: accuracy, time: $0, speed: 0) }
            XCTAssertTrue(result.off.allSatisfy { $0.estimate == nil && $0.own == $0.base })
            XCTAssertTrue(result.estimator.isAway && result.scores.isEmpty)
            XCTAssertNil(result.estimator.report(id: UUID(), at: ride.arrives[3]))
        }
        // Got off early and went somewhere else, with the trip still going. What was known before doesn't count anymore
        let off = ride.departs[1] - 10, station = ride.place(off)
        var estimator = RideEstimator(leg: ride.leg)
        for now in Self.start..<off { estimator.add(ride.spot(now), at: now) }
        XCTAssertNotNil(estimator.applied(to: nil, at: off))
        for now in off..<off + 700 {
            estimator.add(LiveSpot(place: LivePlace(latitude: station.latitude, longitude: station.longitude - Double(now - off) * 1.4 / 87_000), accuracy: 15, time: now, speed: 1.4), at: now)
        }
        XCTAssertTrue(estimator.isAway)
        XCTAssertNil(estimator.applied(to: nil, at: off + 700))
        // A jump or two isn't that
        let jumpy = try replay(ride) { $0 % 100 < 10 ? LiveSpot(place: vermont, accuracy: 10, time: $0, speed: 0) : ride.spot($0) }
        XCTAssertFalse(jumpy.estimator.isAway)
        XCTAssertLessThan(errors(jumpy, 5...60).own, errors(jumpy, 5...60).base / 2)
        // Back on it
        let back = try replay(ride) { $0 < ride.departs[1] ? LiveSpot(place: vermont, accuracy: 10, time: $0, speed: 0) : ride.spot($0) }
        XCTAssertFalse(back.estimator.isAway)
        XCTAssertTrue(back.off.contains { $0.estimate?.isGood == true })
    }
    func testReports() throws {
        let ride = Ride(long, hold: (1, 200))
        var estimator = RideEstimator(leg: ride.leg), reports: [RideReport] = []
        for now in Self.start..<ride.arrives[3] {
            estimator.add(ride.spot(now), at: now)
            if now % 30 == 0, let report = estimator.report(id: UUID(), at: now) { reports.append(report) }
        }
        XCTAssertTrue(reports.contains(where: \.isHeld))
        for report in reports {
            let (stretch, along) = ride.along(report.time)
            XCTAssertEqual(report.from, long[stretch])
            XCTAssertEqual(Double(report.along), along, accuracy: 30)
        }
        XCTAssertNil(estimator.report(id: UUID(), at: ride.arrives[3] + 60))
    }
    func testHeldTrainsCount() {
        // Two minutes of standing still make it slower than a run on average
        let held = RideStretch(trip: "7", day: "20261223", from: "A", to: "B", start: 0, points: [0, 0, 60, 900, 90, 1200, 1000, 1200, 1060, 2100, 1100, 2400])
        XCTAssertTrue(held.isTrain(length: 2500))
        let bike = RideStretch(trip: "7", day: "20261223", from: "A", to: "B", start: 0, points: [0, 0, 60, 360, 120, 720, 180, 1080, 240, 1440, 300, 1800])
        XCTAssertFalse(bike.isTrain(length: 2000))
    }
    func testShiftsOnTopOfCorrections() throws {
        let none = try JSONDecoder().decode(LiveCorrections.self, from: Data(#"{"time":1,"trains":{}}"#.utf8))
        XCTAssertNil(none.rides)
        let corrections = LiveCorrections(time: 1, trains: [:], rides: ["7": .init(stops: ["ROCK": -40], phones: 1)])
        XCTAssertEqual(try JSONDecoder().decode(LiveCorrections.self, from: JSONEncoder().encode(corrections)), corrections)
    }
    func testBARTKnowsBetterAfterTheLocationIsGone() throws {
        for hold in [60, 120, 240] {
            let ride = Ride(["LAKE", "WOAK", "EMBR"], run: 400, hold: (1, hold)), lost = ride.departs[1] + 70, held = ride.departs[1] + 200
            // It's held under the bay, and BART says so half a minute later
            let result = try replay(ride, bart: { now in
                var train = ride.bart(now)
                if now >= held + 30, now < ride.departs[2] { train.stops["EMBR"] = .init(arrives: ride.arrives[2], departs: ride.departs[2], isLive: true) }
                return train
            }) { $0 < lost ? ride.spot($0) : nil }
            XCTAssertTrue((20...75).contains(ride.arrives[2] - result.arriving[0]), "\(hold): \(ride.arrives[2] - result.arriving[0])")
            // Without any news it carries on
            XCTAssertNotNil(result.off.first { $0.ahead == ride.arrives[2] - held }?.estimate)
        }
    }
    func testWrongStationForAWhile() throws {
        let ride = Ride(long, run: 240), from = ride.departs[0] + 60
        for (stop, lasts) in [(1, 30), (2, 30), (2, 60), (3, 60)] {
            let wrong = ride.place(ride.arrives[stop])
            var estimator = RideEstimator(leg: ride.leg)
            for now in Self.start..<ride.arrives[1] - 20 {
                estimator.add((from..<from + lasts).contains(now) ? LiveSpot(place: wrong, accuracy: 40, time: now, speed: 0) : ride.spot(now), at: now)
                if let found = estimator.estimate(base: ride.leg.visits(train: nil, at: now), asOf: nil, at: now) { XCTAssertLessThanOrEqual(found.stop, 1, "\(stop) at \(now - from)") }
            }
            XCTAssertNotNil(estimator.report(id: UUID(), at: ride.arrives[1] - 21))
        }
        // Gone for two stations and then there again isn't that
        let back = ride.departs[2] + 60
        var estimator = RideEstimator(leg: ride.leg)
        for now in Self.start..<back + 10 where now < from || now >= back { estimator.add(ride.spot(now), at: now) }
        XCTAssertEqual(estimator.report(id: UUID(), at: back + 9)?.from, "PHIL")
    }
    func testBARTCanAlsoKnowThatItIsSooner() throws {
        // Lost under the bay, where the train then goes faster than usual. BART sees that
        let ride = Ride(["LAKE", "WOAK", "EMBR"], run: 400, late: -60), lost = ride.departs[1] + 70
        let result = try replay(ride, bart: { now in
            var train = ride.bart(now)
            if now < ride.departs[2] { train.stops["EMBR"] = .init(arrives: ride.arrives[2], departs: ride.departs[2], isLive: true) }
            return train
        }) { $0 < lost ? ride.spot($0) : nil }
        XCTAssertTrue((20...75).contains(ride.arrives[2] - result.arriving[0]), "\(ride.arrives[2] - result.arriving[0])")
        // Without a network there's nothing newer to go by
        XCTAssertNotNil(try replay(ride, online: { $0 < lost }) { $0 < lost ? ride.spot($0) : nil }.off.first { $0.ahead == 30 }?.estimate)
    }
    func testNeverAtTheLastStopTooSoon() throws {
        // The phone says so for minutes, but no train is that fast
        let ride = Ride(long, run: 240), from = ride.departs[0] + 60, wrong = ride.place(ride.arrives[3])
        var estimator = RideEstimator(leg: ride.leg)
        for now in Self.start..<from + 200 {
            estimator.add(now < from ? ride.spot(now) : LiveSpot(place: wrong, accuracy: 40, time: now, speed: 0), at: now)
            if let found = estimator.applied(to: ride.bart(now), at: now)?.estimate { XCTAssertLessThan(found.stop, 3, "\(now - from)") }
        }
        // Also when that's all it ever said
        var other = RideEstimator(leg: ride.leg)
        for now in Self.start..<from {
            other.add(LiveSpot(place: wrong, accuracy: 40, time: now, speed: 0), at: now)
            XCTAssertNil(other.applied(to: ride.bart(now), at: now))
        }
    }
    /// Trains leave SFO next to the tracks that they came in on.
    func testTurnsAroundAtSFO() throws {
        for stations in [["MLBR", "SFIA", "SBRN"], ["SBRN", "SFIA", "MLBR"]] {
            let ride = Ride(stations)
            for hasSpeed in [true, false] {
                let result = try replay(ride) { let spot = ride.spot($0); return hasSpeed ? spot : LiveSpot(place: spot.place, accuracy: 10, time: spot.time) }
                for one in result.off where (30...ride.arrives[2] - ride.departs[1] - 40).contains(one.ahead) { XCTAssertNotEqual(one.estimate?.stop, 1, "\(stations[0]), \(one.ahead) s before") }
                XCTAssertLessThan(errors(result, 5...120).own, 20)
            }
        }
    }
    /// On days of construction, some trains go past closed stations or only that far, and there's no track to go by.
    func testGoesByBARTWithoutATrack() throws {
        let known = Ride(["CIVC", "16TH", "24TH"]), stations = ["16TH", "24TH", "DALY", "COLM"]
        XCTAssertNil(BARTTracks.shared.stretch(from: "24TH", to: "DALY"))
        let leg = LiveTripPlan.Leg(trip: "7", day: "20261223", destination: "", color: nil, stops: stations.enumerated().map { .init(station: $1, name: $1, sequence: $0, arrives: Self.start + $0 * 300, departs: Self.start + $0 * 300 + 30) })
        var estimator = RideEstimator(leg: leg)
        for now in Self.start..<Self.start + 1000 {
            // Somewhere on a bus between the two
            let part = min(max(Double(now - Self.start - 330) / 270, 0), 1), a = BARTTracks.shared.places["24TH"]!, b = BARTTracks.shared.places["DALY"]!
            let bus = LivePlace(latitude: a.latitude + (b.latitude - a.latitude) * part, longitude: a.longitude + (b.longitude - a.longitude) * part)
            estimator.add(LiveSpot(place: now < Self.start + 330 ? known.place(now + 230) : bus, accuracy: 15, time: now, speed: 12), at: now)
            let base = leg.visits(train: nil, at: now), own = leg.visits(train: estimator.applied(to: nil, at: now)?.train, at: now)
            for (a, b) in zip(own, own.dropFirst()) { XCTAssertLessThanOrEqual(a.departs, b.arrives) }
            if (Self.start + 420..<Self.start + 560).contains(now) { XCTAssertEqual(own[2].arrives, base[2].arrives, accuracy: 60) }
        }
    }
    func testReadsOlderTrips() throws {
        let ride = Ride(long)
        var estimator = RideEstimator(leg: ride.leg)
        for now in Self.start..<ride.departs[1] { estimator.add(ride.spot(now), at: now) }
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(estimator)) as? [String: Any])
        XCTAssertNotNil(saved.removeValue(forKey: "furthest"))
        saved["turning"] = nil
        XCTAssertNotNil(try JSONDecoder().decode(RideEstimator.self, from: JSONSerialization.data(withJSONObject: saved)).estimate(base: ride.leg.visits(train: nil, at: ride.departs[1]), asOf: nil, at: ride.departs[1]))
    }
    func testLongDelaysStay() throws {
        XCTAssertEqual(RideEstimator.left(of: 60, after: 2), 38)
        XCTAssertEqual(RideEstimator.left(of: -60, after: 2), -38)
        XCTAssertGreaterThan(RideEstimator.left(of: 600, after: 6), 440)
        // Held for 10 minutes without a network, the end of the trip is late too
        let ride = Ride(["ORIN", "LAFY", "WCRK", "PHIL", "CONC", "NCON", "PITT"], run: 240, hold: (0, 600))
        let result = try replay(ride, online: { $0 < ride.departs[0] }) { ride.spot($0) }
        XCTAssertLessThan(errors(result, 5...1300).own, 150)
        XCTAssertGreaterThan(errors(result, 5...1300).base, 590)
    }
    func testCoverHidesWhereARideEnds() {
        let leg = Ride(["ORIN", "LAFY", "WCRK", "PHIL", "CONC", "NCON", "PITT"]).leg, names = leg.stops.map(\.station)
        var firsts: Set<String> = [], lasts: Set<String> = []
        for _ in 0..<300 {
            let cover = RideCover(leg: leg), shared = names.filter(cover.shares(to:))
            // In one piece, and only on the way
            let start = names.firstIndex(of: shared[0])!
            XCTAssertEqual(shared, Array(names[start..<start + shared.count]))
            firsts.insert(shared.first!)
            lasts.insert(shared.last!)
        }
        XCTAssertEqual(firsts, ["LAFY", "WCRK", "PHIL"])
        XCTAssertEqual(lasts, ["CONC", "NCON", "PITT"])
        // A short ride can have nothing left, and mostly does
        let short = Ride(above).leg
        XCTAssertTrue((0..<300).contains { _ in !RideCover(leg: short).shares(to: "ROCK") })
        XCTAssertFalse(RideCover(leg: leg).isFor(short))
        XCTAssertFalse(RideCover(leg: leg).shares(to: "ORIN"))
    }
    func testCoverage() {
        func trip(_ located: ClosedRange<Int>?, minutes: Int = 30, exact: Bool = true, drop: Double = 0.05, charging: Bool = false) -> [UsageRide] {
            var coverage = RideCoverage()
            for now in stride(from: 0, through: minutes * 60, by: 5) {
                coverage.ride(isLocated: located?.contains(now / 60) == true, at: now)
                coverage.power(charging && now == 600 ? nil : 0.8 - drop * Double(now) / Double(minutes * 60), isExact: exact, at: now)
            }
            return coverage.found
        }
        XCTAssertEqual(trip(nil), [.locatedNever, .exactMedium])
        XCTAssertEqual(trip(0...30, drop: 0.02), [.locatedMost, .exactLow])
        XCTAssertEqual(trip(0...4, exact: false, drop: 0.2), [.locatedLittle, .roughHigh])
        XCTAssertEqual(trip(0...14, charging: true), [.locatedHalf])
        XCTAssertEqual(trip(0...10, minutes: 10), [.locatedMost])
        // The app wasn't running for most of it
        var gap = RideCoverage()
        for now in [0, 5, 10, 2000, 2005] { gap.ride(isLocated: true, at: now) }
        XCTAssertTrue(gap.found.isEmpty)
    }
    func testArrivedByPhone() {
        func ride(_ points: [Int]) -> RideStretch { RideStretch(trip: "7", day: "20261223", from: "A", to: "B", start: 1000, points: points) }
        XCTAssertEqual(ride([0, 0, 30, 400, 100, 2000, 130, 2480, 160, 2484]).arrived(length: 2500), 1130)
        // Lost before it stood still, or before it was there
        XCTAssertNil(ride([0, 0, 30, 400, 100, 2000, 130, 2480]).arrived(length: 2500))
        XCTAssertNil(ride([0, 0, 30, 400, 100, 2000, 160, 2004]).arrived(length: 2500))
    }
}
