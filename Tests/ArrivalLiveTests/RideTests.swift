import XCTest
@testable import ArrivalLive

final class RideTests: XCTestCase {
    private func position(_ from: String?, _ to: String, _ left: Int, _ arrives: Int) -> SystemNow.Position {
        .init(id: "1", line: "Red-N", destination: "Richmond", from: from, to: to, left: left, arrives: arrives, leaves: arrives + 20, delay: 0)
    }

    func testTracks() throws {
        let there = try XCTUnwrap(BARTTracks.shared.stretch(from: "MCAR", to: "ROCK")), back = try XCTUnwrap(BARTTracks.shared.stretch(from: "ROCK", to: "MCAR"))
        XCTAssertEqual(there.length, back.length, accuracy: 1)
        XCTAssertTrue((2500...4500).contains(there.length), "\(there.length)")
        let rockridge = LivePlace(latitude: 37.84470, longitude: -122.25135)
        XCTAssertLessThan(there.locate(rockridge).off, 100)
        XCTAssertGreaterThan(there.locate(rockridge).along, there.length - 150)
        XCTAssertLessThan(back.locate(rockridge).along, 150)
        XCTAssertNil(BARTTracks.shared.stretch(from: "MCAR", to: "ORIN"))
    }
    func testTrainsSpeedUpAndBrake() {
        func share(_ time: Double) -> Double { TrainMotion.share(after: time, of: 200, length: 4000) }
        XCTAssertEqual(share(-5), 0)
        XCTAssertEqual(share(100), 0.5, accuracy: 0.001)
        XCTAssertEqual(share(200), 1)
        // 10 seconds at 1 m/s² is 50 m
        XCTAssertEqual(share(10) * 4000, 50, accuracy: 1)
        XCTAssertEqual(share(190), 1 - share(10), accuracy: 0.001)
        XCTAssertTrue((0..<200).allSatisfy({ share(Double($0)) < share(Double($0 + 1)) }))
        // Faster than it could be, but it still gets there
        XCTAssertEqual(TrainMotion.share(after: 30, of: 60, length: 4000), 0.5, accuracy: 0.001)
    }
    func testGlides() {
        var glide = TrainGlide()
        let length = {(_: SystemNow.Position) in 4000.0 }
        let first = position("A", "B", 0, 200)
        var last = glide.show(first, at: 100, length: length).share
        XCTAssertEqual(last, 0.5, accuracy: 0.001)
        // It turns out to come later: it slows down instead of going back
        let later = position("A", "B", 0, 260)
        for time in 101...160 {
            let share = glide.show(later, at: Double(time), length: length).share
            XCTAssertGreaterThanOrEqual(share, last)
            XCTAssertLessThan(share - last, 0.02)
            last = share
        }
        XCTAssertEqual(last, later.progress(at: 160, length: 4000), accuracy: 0.003)
        // It has left already: first to the station, then on
        let next = position("B", "C", 150, 350)
        XCTAssertEqual(glide.show(next, at: 161, length: length).train.to, "B")
        for time in 162...229 { _ = glide.show(next, at: Double(time), length: length) }
        let now = glide.show(next, at: 230, length: length)
        XCTAssertEqual(now.train.to, "C")
        XCTAssertEqual(now.share, next.progress(at: 230, length: 4000), accuracy: 0.01)
        XCTAssertFalse(next.isOverdue(at: 400))
        XCTAssertTrue(next.isOverdue(at: 440))
    }

    /// A place some meters along the track, by halving.
    private func place(_ track: BARTTracks.Stretch, _ path: [LivePlace], _ along: Double) -> LivePlace {
        var left = along
        for (a, b) in zip(path, path.dropFirst()) {
            let length = a.distance(to: b)
            if left <= length { return LivePlace(latitude: a.latitude + (b.latitude - a.latitude) * left / length, longitude: a.longitude + (b.longitude - a.longitude) * left / length) }
            left -= length
        }
        return path.last!
    }
    private struct Map: Decodable {
        struct Track: Decodable { let from: String, to: String, path: [[Double]] }
        let tracks: [Track]
    }
    private func ride(speedUp: Double = 1, side: Double = 0) throws -> (rides: [RideStretch], left: [Int]) {
        let map = try JSONDecoder().decode(Map.self, from: Data(BARTTracks.json.utf8))
        let stations = ["MCAR", "ROCK", "ORIN"]
        let leg = LiveTripPlan.Leg(trip: "7", day: "20261223", destination: "Antioch", color: nil, stops: stations.map({ .init(station: $0, name: $0, sequence: 0, arrives: 0, departs: 0) }))
        var follower = RideFollower(leg: leg), rides: [RideStretch] = [], left: [Int] = [], time = 1000
        for (a, b) in zip(stations, stations.dropFirst()) {
            let found = try XCTUnwrap(map.tracks.first(where: { Set([$0.from, $0.to]) == [a, b] }))
            let forward = found.path.map({ LivePlace(latitude: $0[0] + side, longitude: $0[1]) }), path = found.from == a ? forward : forward.reversed()
            let track = try XCTUnwrap(BARTTracks.shared.stretch(from: a, to: b)), total = track.length / 20 * speedUp
            // Waits for a while first
            left.append(time + 40)
            for second in stride(from: -40.0, to: total, by: 3) {
                let along = TrainMotion.share(after: second, of: total, length: track.length) * track.length
                follower.add(LiveSpot(place: place(track, path, along), accuracy: 10, time: time + 40 + Int(second))).map({ rides.append($0) })
            }
            time += 40 + Int(total)
        }
        follower.finish().map({ rides.append($0) })
        return (rides, left)
    }
    func testFollowsARide() throws {
        let (rides, left) = try ride()
        XCTAssertEqual(rides.map({ $0.from + $0.to }), ["MCARROCK", "ROCKORIN"])
        XCTAssertEqual(Set(rides.map(\.id)).count, 2)
        for (ride, left) in zip(rides, left) {
            XCTAssertEqual(ride.trip, "7")
            XCTAssertLessThanOrEqual(ride.places.count, RideStretch.limit)
            XCTAssertEqual(Double(try XCTUnwrap(ride.departed)), Double(left), accuracy: 4)
        }
    }
    func testLeavesOutWhatIsNoTrain() throws {
        XCTAssertEqual(try self.ride(speedUp: 12).rides, []) // walking along the track
        XCTAssertEqual(try self.ride(side: 0.01).rides, []) // a kilometer north of it
        XCTAssertFalse(RideStretch(trip: "7", day: "20261223", from: "A", to: "B", start: 0, points: [0, 0, 10, 5, 20]).isTrain(length: 100))
        XCTAssertFalse(RideStretch(trip: "7", day: "20261223", from: "A", to: "B", start: 0, points: []).isTrain(length: 100))
    }
}
