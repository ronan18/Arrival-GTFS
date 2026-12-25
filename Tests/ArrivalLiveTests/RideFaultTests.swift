import XCTest
@testable import ArrivalLive

/// Made-up rides where any number of things go wrong together, and rides that are changed in a way that has a known effect.
///
/// When a ride fails, the message has its number and the fewest faults that still make it fail. `SimRide(number, faults, usual:)` makes it again.
final class RideFaultTests: XCTestCase {
    static let usual: [String: Int] = {
        var all: [String: [Int]] = [:]
        for trip in timetable { for (a, b) in zip(trip.stops, trip.stops.dropFirst()) { all["\(a.station)-\(b.station)", default: []].append(max(b.arr - a.dep, Int((BARTTracks.shared.stretch(from: a.station, to: b.station)?.length ?? 0) / 32) + 25)) } }
        return all.mapValues { $0.reduce(0, +) / $0.count }
    }()
    /// Runs something for each number at the same time, and always gives it back in the same order.
    static func each<Value>(_ count: Int, _ make: @escaping (Int) -> Value) -> [Value] {
        var found = [Value?](repeating: nil, count: count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let one = make(index)
            lock.withLock { found[index] = one }
        }
        return found.map { $0! }
    }
    private static func replay(_ number: Int, _ faults: Set<SimFault>) -> RideReplay {
        let ride = SimRide(number, faults, usual: usual)
        return RideReplay.run(ride.recording, restarts: ride.restarts)[0]
    }
    /// Which of them it takes for something to go wrong.
    private static func fewest(_ number: Int, _ faults: Set<SimFault>, _ isWrong: (RideReplay) -> Bool) -> String {
        var faults = faults
        for one in SimFault.allCases where faults.contains(one) && isWrong(replay(number, faults.subtracting([one]))) { faults.remove(one) }
        return "ride \(number) with \(faults.map(\.rawValue).sorted())"
    }

    func testRandomFaults() {
        let count = 160
        let all = Self.each(count) { number -> (faults: Set<SimFault>, replay: RideReplay) in
            var random = SimRandom(number + 90_000)
            let faults = Set(SimFault.allCases.filter { _ in random.p(0.3) })
            return (faults, Self.replay(number, faults))
        }
        // How many can go wrong, because with a frozen location and no network nobody could know better
        let kinds: [(name: String, most: Int, isWrong: (RideReplay) -> Bool)] = [
            ("broken", 0, { !$0.problems.isEmpty }),
            ("said to get off over 30 s after the train got in, and would have been in time without a location", 2, { $0.alert ?? .max > 30 && $0.baseAlert ?? .max < 0 }),
            ("over 2 minutes too soon, and wouldn't have been without a location", 2, { $0.over ?? 0 < -120 && $0.baseOver ?? 0 >= -120 }),
            ("back to a stop that the train had left", 18, { $0.wentBack != nil }),
        ]
        for (name, most, isWrong) in kinds {
            let wrong = all.indices.filter { isWrong(all[$0].replay) }
            if wrong.count > most { XCTFail("\(wrong.count) rides \(name), such as \(wrong.prefix(3).map { Self.fewest($0, all[$0].faults, isWrong) })") }
        }
        var base = ETABenchmark(), own = ETABenchmark()
        for one in all { let found = one.replay.benchmarks; base.add(found.base); own.add(found.own) }
        XCTAssertGreaterThan(own.score!, base.score! + 0.04, "a location has to help, whatever else goes wrong")
        for (index, bucket) in ETABenchmark.buckets.enumerated() { XCTAssertGreaterThanOrEqual(own.shares[index]!, base.shares[index]!, "\(bucket.ahead)") }
        print("Random faults: \(Int(base.score! * 1000)) without a location and \(Int(own.score! * 1000)) with, out of 1000. Buckets \(base.shares.map { Int($0! * 100) }) and \(own.shares.map { Int($0! * 100) })")
    }

    // MARK: What has to stay the same

    private static let some: [Set<SimFault>] = [[], [.tunnelsSilent, .drifts], [.tunnelsStuck, .flapping, .held], [.tunnelsVague, .offline, .late], [.jumps, .delayed, .waitsAtStation], [.noSpeed, .dropouts, .wrongWifi]]
    /// Changes a ride, and compares what is shown before and after.
    private func same(_ what: String, back: Int = 0, _ change: @escaping (RideRecording, SimRide) -> RideRecording, restarts: Int? = nil) {
        let wrong = Self.each(36) { number -> String? in
            let ride = SimRide(number + 300, Self.some[number % Self.some.count], usual: Self.usual)
            let before = RideReplay.run(ride.recording)[0], after = RideReplay.run(change(ride.recording, ride), restarts: restarts)[0]
            func shown(_ replay: RideReplay, _ less: Int) -> [[Int]] { replay.looks.map { [$0.now - less, $0.next] + $0.own.flatMap { [$0.arrives - less, $0.departs - less] } } }
            guard after.problems == before.problems else { return "ride \(number + 300): \(after.problems)" }
            let pairs = zip(shown(before, 0), shown(after, back))
            return pairs.first { $0 != $1 }.map { "ride \(number + 300) with \(ride.faults.map(\.rawValue)) at \($0[0]): \($0.dropFirst()) became \($1.dropFirst())" }
        }.compactMap { $0 }
        XCTAssertTrue(wrong.isEmpty, "\(wrong.count) changed by \(what), such as \(wrong[0])")
    }
    func testTheTimeOfDayDoesNotMatter() {
        same("running an hour later", back: 3600) { recording, _ in
            RideRecording(lines: recording.lines.map { line in
                var line = line
                line.time += 3600
                line.spot = line.spot.map { LiveSpot(place: $0.place, accuracy: $0.accuracy, time: $0.time + 3600, speed: $0.speed) }
                line.leg = line.leg.map { leg in
                    var later = LiveTripPlan.Leg(trip: "another", day: "20270301", destination: leg.destination, color: nil, stops: leg.stops.map { .init(station: $0.station, name: $0.name, sequence: $0.sequence, arrives: $0.arrives + 3600, departs: $0.departs + 3600) })
                    later.isBoarded = leg.isBoarded
                    return later
                }
                if var train = line.train {
                    train.asOf = train.asOf.map { $0 + 3600 }
                    train.stops = train.stops.mapValues { stop in var stop = stop; stop.arrives = stop.arrives.map { $0 + 3600 }; stop.departs = stop.departs.map { $0 + 3600 }; return stop }
                    line.train = train
                }
                return line
            })
        }
    }
    func testHearingItTwiceDoesNotMatter() {
        same("getting everything twice", { recording, _ in RideRecording(lines: recording.lines.flatMap { $0.leg == nil && $0.mark == nil ? [$0, $0] : [$0] }) })
    }
    func testUselessLocationsDoNotMatter() {
        same("locations that say nothing", { recording, ride in
            RideRecording(lines: recording.lines.flatMap { line -> [RideRecording.Line] in
                guard line.time % 7 == 0, line.spot != nil else { return [line] }
                let place = ride.train.place(Double(line.time))
                // Far too vague, not valid, and from a minute ago
                return [line, .init(time: line.time, spot: LiveSpot(place: place, accuracy: 1500, time: line.time)), .init(time: line.time, spot: LiveSpot(place: place, accuracy: -1, time: line.time)),
                        .init(time: line.time, spot: LiveSpot(place: ride.train.place(Double(line.time - 60)), accuracy: 10, time: line.time - 60))]
            })
        })
    }
    func testClosingTheAppDoesNotMatter() { same("closing the app all the time", { recording, _ in recording }, restarts: 35) }
    /// BART's predictions can't get lost by saving a recording and reading it again.
    func testReadingARecordingDoesNotMatter() { same("saving it", { recording, _ in RideRecording(recording.data) }) }

    /// More to go by can't make it much worse.
    func testGoodLocationsHelp() {
        let faults: [Set<SimFault>] = [[.tunnelsSilent, .offline, .dropouts], [.jumps, .wrongWifi, .flapping], [.startsLate, .drifts, .oldFeed], [.coarse, .offline, .held]]
        let all = Self.each(60) { number -> (before: ETABenchmark, after: ETABenchmark) in
            let ride = SimRide(number + 700, faults[number % faults.count], usual: Self.usual)
            var random = SimRandom(number)
            // Ten seconds of them, a few times
            let times = Set((0..<4).flatMap { _ in let at = random.i(ride.train.departs[0], ride.train.arrives.last!); return Array(at..<at + 10) })
            let good = times.sorted().map { RideRecording.Line(time: $0, spot: LiveSpot(place: ride.train.place(Double($0)), accuracy: 5, time: $0, speed: ride.train.along(Double($0)).speed)) }
            let more = RideRecording(lines: (ride.recording.lines + good).enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element))
            return (RideReplay.run(ride.recording)[0].benchmarks.own, RideReplay.run(more)[0].benchmarks.own)
        }
        var before = ETABenchmark(), after = ETABenchmark()
        for one in all { before.add(one.before); after.add(one.after) }
        XCTAssertGreaterThan(after.score!, before.score!)
        let worse = all.indices.filter { (all[$0].after.score ?? 1) < (all[$0].before.score ?? 1) - 0.15 }
        XCTAssertLessThanOrEqual(worse.count, 3, "much worse with more good locations: \(worse.map { $0 + 700 })")
    }

    // MARK: What random faults found

    /// The app was opened just before the last stop, and the first location was from the Wi-Fi of another station. The trip never ended.
    func testAWrongFirstLocationDoesNotStay() {
        let one = Self.replay(374, [.startsAtTheEnd, .wrongWifi])
        XCTAssertEqual(one.problems, [])
        XCTAssertNotNil(one.over)
    }
    /// A phone that lost its location underground says that it's at the same place all the time. It said to get off 3 minutes after the train got in.
    func testAFrozenLocationIsNotATrainThatWaits() {
        let one = Self.replay(75, [.offline, .tunnelsStuck])
        XCTAssertLessThanOrEqual(one.alert ?? .max, 0)
    }

    // MARK: By how the phone moves

    /// Made-up movements say nothing about real ones. This is only so that it keeps working as it's meant to.
    func testCountsStopsInTunnels() {
        func stops(_ faults: Set<SimFault>) -> (looks: Int, shown: Int, moved: Int, within: Int) {
            Self.each(60) { RideReplay.run(SimRide($0 + 5000, faults.union([.tunnelsSilent, .offline]), usual: Self.usual, motion: true).recording, followsMotion: true)[0].stops }
                .reduce(into: (0, 0, 0, 0)) { $0 = ($0.0 + $1.looks, $0.1 + $1.shown, $0.2 + $1.moved, $0.3 + $1.within) }
        }
        let held = stops([.held, .handled]), gaps = stops([.motionGaps, .handled]), none = stops([.noMotion])
        XCTAssertGreaterThan(held.moved * 100, held.looks * 85)
        XCTAssertGreaterThan(held.moved * 100, held.shown * 100 + held.looks * 8, "a train that is held is what it's for")
        XCTAssertGreaterThan(held.within * 100, held.looks * 90)
        XCTAssertGreaterThan(gaps.moved * 100, gaps.looks * 80)
        // Without any it goes on at the usual speed, and says that it's less sure
        XCTAssertGreaterThan(none.moved * 100, none.looks * 75)
        XCTAssertGreaterThan(none.within * 100, none.looks * 85)
    }
}
