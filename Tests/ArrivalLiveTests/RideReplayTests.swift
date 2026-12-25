import XCTest
@testable import ArrivalLive

/// Rides that people really took, recorded with a build of the app from Xcode (Settings, Record Rides).
///
/// Put the files in `Recordings` next to this one, or say where they are: `ARRIVAL_RECORDINGS=~/Rides swift test --filter RideReplayTests`. They
/// say where someone was, so git leaves them out. When two people were on a train and only one marked what happened, name the other's file the
/// same with `-quiet` at the end, such as `red-line.jsonl` and `red-line-quiet.jsonl`.
final class RideReplayTests: XCTestCase {
    private static let folder = ProcessInfo.processInfo.environment["ARRIVAL_RECORDINGS"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Recordings")
    private func recordings() throws -> [(name: String, recording: RideRecording)] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
        return try files.map { file in
            let name = file.deletingPathExtension().lastPathComponent, own = RideRecording(try Data(contentsOf: file))
            let marked = Self.folder.appendingPathComponent(name.replacingOccurrences(of: "-quiet", with: "") + ".jsonl")
            guard name.hasSuffix("-quiet"), let data = try? Data(contentsOf: marked) else { return (name, own) }
            return (name, own.marked(by: RideRecording(data)))
        }
    }

    func testRealRides() throws {
        let all = try recordings().filter { !$0.recording.isUnsure }
        try XCTSkipIf(all.isEmpty, "No recordings in \(Self.folder.path)")
        // Also as if there had been no signal after the train left
        for isOnline in [true, false] {
            var base = ETABenchmark(), own = ETABenchmark(), stops = (looks: 0, shown: 0, moved: 0, within: 0)
            for (name, recording) in all {
                let left = recording.lines.first { $0.mark?.kind == .moved }?.time ?? 0
                for one in RideReplay.run(recording, isOnline: { isOnline || $0 < left }, followsMotion: true) where one.truth.contains(where: { $0.arrives != nil }) {
                    let found = one.benchmarks, counted = one.stops
                    base.add(found.base)
                    own.add(found.own)
                    stops = (stops.looks + counted.looks, stops.shown + counted.shown, stops.moved + counted.moved, stops.within + counted.within)
                    func percent(_ value: Double?) -> String { value.map { "\(Int(($0 * 100).rounded()))%" } ?? "-" }
                    print("\(name)\(isOnline ? "" : ", no signal"): good times \(percent(found.base.score)) without and \(percent(found.own.score)) with the location. Get off \(one.alert.map { "\($0) s" } ?? "-") from arriving. "
                          + "Right stop in tunnels \(counted.shown) by times and \(counted.moved) by motion, of \(counted.looks). Seconds without motion: \(Self.gaps(recording))")
                    XCTAssertEqual(one.problems.filter { $0 != "never over" }, [], name)
                    if let alert = one.alert, let before = one.baseAlert, before < 0 { XCTAssertLessThanOrEqual(alert, 30, "\(name) said to get off after the train got in") }
                }
            }
            if let before = base.score, let after = own.score { XCTAssertGreaterThanOrEqual(after, before - 0.02, "further off with a location, online \(isOnline)") }
            print("All of them\(isOnline ? "" : ", no signal"): right stop in tunnels \(stops.shown) by times and \(stops.moved) by motion, of \(stops.looks). True stop still thought likely: \(stops.within)")
        }
    }
    private static func gaps(_ recording: RideRecording) -> Int {
        let times = recording.lines.compactMap { $0.second?.time }
        return zip(times, times.dropFirst()).reduce(0) { $0 + max(0, $1.1 - $1.0 - 1) }
    }

    func testReadsWhatItWrites() throws {
        let samples = (0..<25).map { SIMD3(0.8 + 0.01 * Double($0 % 3), -0.3, 0.1 * Double($0 % 2)) }, leg = SimRide(3, [], usual: [:]).train.leg
        let lines: [RideRecording.Line] = [
            .init(time: 1, leg: leg, usual: ["A-B": 3], note: "iPhone"), .init(time: 2, spot: LiveSpot(place: .init(latitude: 37.5, longitude: -122.25), accuracy: 5, time: 1, speed: 2)),
            .init(time: 3, samples: MotionSecond.pack(samples)), .init(time: 3, pressure: 1013.25), .init(time: 4, train: LiveTrain(stops: ["A": .init(arrives: 5, isLive: true)], asOf: 4)), .init(time: 5, mark: .init(.opened, station: "A")),
        ]
        let recording = RideRecording(lines: lines)
        XCTAssertEqual(RideRecording(recording.data), recording)
        // The app was stopped while it wrote the last one
        XCTAssertEqual(RideRecording(recording.data.dropLast(9)).lines, Array(lines.dropLast()))
        let second = try XCTUnwrap(lines[2].second)
        XCTAssertEqual(second.x, 0.81, accuracy: 0.002)
        XCTAssertEqual(second.y, -0.3, accuracy: 0.001)
        XCTAssertEqual(second.shake, 0.051, accuracy: 0.005)
        // Someone pressed the wrong button
        let undone = RideRecording(lines: [.init(time: 1, mark: .init(.opened, station: "A")), .init(time: 2, mark: .init(.unsure)), .init(time: 2, pressure: 1), .init(time: 3, mark: .init(.undo))])
        XCTAssertEqual(RideRecording(undone.data).lines, [undone.lines[0], undone.lines[2]])
        XCTAssertNil(MotionSecond(time: 1, samples: Array(samples.prefix(3))))
        XCTAssertEqual(MotionSecond.unpack(MotionSecond.pack([SIMD3(90, -90, 0)])), [SIMD3(32, -32, 0)])
    }
    func testSomeoneElseCanMark() {
        let ride = SimRide(12, [], usual: [:]), leg = ride.train.leg
        let quiet = RideRecording(lines: ride.recording.lines.filter { $0.mark == nil } + [.init(time: ride.train.arrives.last! + 60, mark: .init(.opened, station: "XXXX"))])
        XCTAssertEqual(ride.recording.visits(of: leg).map(\.arrives), ride.train.arrives)
        XCTAssertTrue(quiet.visits(of: leg).allSatisfy { $0.arrives == nil })
        let both = quiet.marked(by: ride.recording)
        XCTAssertEqual(both.visits(of: leg).map(\.arrives), ride.train.arrives)
        XCTAssertEqual(both.visits(of: leg).dropLast().map(\.departs), ride.train.departs.dropLast().map { $0 })
        XCTAssertEqual(both.lines.map(\.time), both.lines.map(\.time).sorted())
    }

    // MARK: The benchmark

    func testBenchmark() {
        func score(_ ahead: Int, _ later: Int) -> [Double?] { var one = ETABenchmark(); one.add(said: 10_000 - later, came: 10_000, at: 10_000 - ahead); return one.shares }
        // Both ends count, sooner is stricter
        for (index, ahead, sooner, later) in [(0, 179, -30, 90), (1, 180, -60, 150), (1, 359, -60, 150), (2, 360, -60, 210), (3, 600, -90, 270), (3, 899, -90, 270)] {
            XCTAssertEqual(score(ahead, sooner)[index], 1)
            XCTAssertEqual(score(ahead, later)[index], 1)
            XCTAssertEqual(score(ahead, sooner - 1)[index], 0)
            XCTAssertEqual(score(ahead, later + 1)[index], 0)
        }
        XCTAssertEqual(score(900, 0), [nil, nil, nil, nil])
        XCTAssertNil(ETABenchmark().score)
        var one = ETABenchmark()
        for _ in 0..<9 { one.add(said: 1000, came: 1000, at: 990) }
        one.add(said: 1000, came: 900, at: 890)
        one.add(said: 1000, came: 1000, at: 700)
        // Each bucket counts the same, however much is in it
        XCTAssertEqual(one.score!, (0.9 + 1) / 2, accuracy: 0.001)
        XCTAssertEqual(one.early, [1, 0, 0, 0])
    }

    // MARK: Saying that it's an estimate

    func testSaysWhenItIsAnEstimate() throws {
        var leg = LiveTripPlan.Leg(trip: "7", day: "20261224", destination: "Daly City", color: nil, stops: ["EMBR", "MONT", "POWL"].enumerated().map { .init(station: $1, name: $1, sequence: $0, arrives: 1000 + $0 * 200, departs: 1020 + $0 * 200) })
        leg.isBoarded = true
        let plan = try XCTUnwrap(LiveTripPlan(legs: [leg]))
        func status(asOf: Int?, seen: Int? = nil, at now: Int) -> LiveTripStatus {
            var train = LiveTrain(stops: Dictionary(uniqueKeysWithValues: leg.stops.map { ($0.station, .init(arrives: $0.arrives, departs: $0.departs, isLive: true)) }), asOf: asOf)
            train.seen = seen
            return plan.status(trains: [train], at: now)
        }
        XCTAssertFalse(status(asOf: 1000, at: 1150).isRough)
        let rough = status(asOf: 1000, at: 1160)
        XCTAssertTrue(rough.isRough)
        XCTAssertEqual(rough.around(at: 1160), 1370...1450)
        XCTAssertEqual(rough.around(at: 1390)!.lowerBound, 1390)
        XCTAssertNil(status(asOf: 1100, at: 1160).around(at: 1160))
        // By the phone's own location, or when BART never said anything and it's only the schedule
        XCTAssertFalse(status(asOf: 1000, seen: 1100, at: 1160).isRough)
        XCTAssertFalse(status(asOf: nil, at: 1160).isRough)
        // Before the train comes, someone sees for themselves
        var waiting = leg
        waiting.isBoarded = nil
        XCTAssertFalse(LiveTripPlan(legs: [waiting])!.status(trains: [LiveTrain(asOf: 100)], at: 900).isRough)
        // Nobody should get off without looking
        let next = try XCTUnwrap(plan.notice(from: status(asOf: 1160, at: 1160), to: status(asOf: 1000, at: 1230))), sure = try XCTUnwrap(plan.notice(from: status(asOf: 1160, at: 1160), to: status(asOf: 1230, at: 1230)))
        XCTAssertEqual(next.title, "Your stop is coming up")
        XCTAssertTrue(next.isNextStop)
        XCTAssertEqual(next.body, "Get off at POWL. This is an estimate, so pay attention to your surroundings")
        XCTAssertEqual(plan.arrivingNotice(leg: 0, isRough: true).title, "POWL should be soon")
        XCTAssertEqual(sure.title, "Next stop: POWL")
        XCTAssertEqual(sure.body, "Get off")
        XCTAssertEqual(rough.change(from: status(asOf: 1100, at: 1160)), .small)
        XCTAssertEqual(try JSONDecoder().decode(LiveTripStatus.self, from: JSONEncoder().encode(rough)), rough)
    }
}
