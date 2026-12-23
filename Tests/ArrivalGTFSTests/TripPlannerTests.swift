import XCTest
@testable import ArrivalGTFS

final class TripPlannerTests: XCTestCase {
    private static let db = GTFSDB(from: GTFS()) // the schedule bundled with the package
    private static let day = ServiceDay(gtfsDate: "20261202")! // an ordinary Wednesday
    private var db: GTFSDB { Self.db }
    private var stations: [String] { db.stations.all.map(\.stopId) }

    private func time(_ gtfsTime: String) -> Date { Self.day.date(at: gtfsTime)! }

    private func plan(_ from: String, _ to: String, _ at: Date, backwards: Bool = false, count: Int = 5,
                      live: RealtimeUpdates? = nil) -> [[Connection]] {
        TripPlanner(db: db, realtime: live).trips(from: from, to: to, at: at, backwards: backwards, count: count)
    }

    private func rides(_ trip: [Connection]) -> [[Connection]] {
        trip.reduce(into: []) { rides, connection in
            if rides.last?.last?.tripId == connection.tripId { rides[rides.count - 1].append(connection) } else { rides.append([connection]) }
        }
    }

    /// The soonest arrival with the fewest rides, by trying every possible change. Far too slow for the app, but simple.
    private func bruteForce(_ planner: TripPlanner, hops: [TripPlanner.Hop], from: String, to: String,
                            at: Date) -> (arrival: TimeInterval, rides: Int)? {
        let trips = Dictionary(grouping: hops, by: \.tripKey).values.map { $0.sorted { $0.order < $1.order } }
        var best: (arrival: TimeInterval, rides: Int)?
        var arrivals: [String: [TripPlanner.Hop]] = [:]
        for ride in 1...TripPlanner.maximumRides {
            var next: [String: [TripPlanner.Hop]] = [:]
            for trip in trips {
                var isAboard = false
                for hop in trip {
                    if !isAboard {
                        isAboard = ride == 1
                            ? hop.from == from && hop.departure >= at.timeIntervalSinceReferenceDate
                            : (arrivals[hop.from] ?? []).contains {
                                let wait = hop.departure - $0.arrival
                                return wait > 360 || wait > 0 && wait >= planner.timeToChange(from: $0, to: hop)
                            }
                    }
                    guard isAboard else { continue }
                    if hop.to == to {
                        if best == nil || hop.arrival < best!.arrival { best = (hop.arrival, ride) }
                    } else if hop.to != from {
                        next[hop.to, default: []].append(hop)
                    }
                }
            }
            arrivals = next
        }
        return best
    }

    private func checkAgainstBruteForce(at times: [String], live: RealtimeUpdates?) async {
        let planner = TripPlanner(db: db, realtime: live)
        await withTaskGroup(of: Void.self) { group in
            for (offset, text) in times.enumerated() {
                group.addTask { [self] in
                    let at = time(text)
                    let hops = planner.hops(around: at, backwards: false, window: 2.5 * 3600)
                    for (index, from) in stations.enumerated() where index % 4 == offset % 4 {
                        for step in [7, 18, 31, 44] {
                            let to = stations[(index + step) % stations.count]
                            guard let expected = bruteForce(planner, hops: hops, from: from, to: to, at: at) else { continue }
                            let trip = planner.trips(from: from, to: to, at: at, backwards: false, count: 1).first
                            XCTAssertEqual(trip?.last?.expectedEndTime.timeIntervalSinceReferenceDate, expected.arrival,
                                           "\(from) to \(to) at \(text)")
                            // It may leave later than the soonest possible, but never with more rides than needed
                            XCTAssertLessThanOrEqual(trip.map { rides($0).count } ?? 99, expected.rides, "\(from) to \(to) at \(text)")
                        }
                    }
                }
            }
        }
    }

    func testMatchesBruteForce() async {
        await checkAgainstBruteForce(at: ["06:10:00", "08:03:00", "13:30:00", "17:21:00", "20:47:00", "22:30:00"], live: nil)
    }

    func testMatchesBruteForceWithDelays() async {
        // Repeatable, uneven delays of up to eight minutes across a third of the trains
        var delays: [String: RealtimeUpdates.Delay] = [:]
        for (index, trip) in db.trips.all.enumerated() where index % 3 == 0 {
            let late = TimeInterval((index * 37) % 480)
            for stop in (db.stopTimes.byTripID(trip.tripId) ?? []).dropFirst(index % 5) {
                delays[stop.id] = .init(arrival: late, departure: late + 10)
            }
        }
        await checkAgainstBruteForce(at: ["08:03:00", "13:30:00", "17:21:00", "20:47:00"],
                                     live: RealtimeUpdates(day: Self.day.noon, delays: delays))
    }

    func testMakesTimedTransfers() {
        // Trains meet across the platform at MacArthur a minute apart
        let changes = ["ROCK", "FTVL", "LAKE", "DBRK"].flatMap { from in
            ["ANTC", "RICH", "BERY", "MLBR"].flatMap { plan(from, $0, time("10:00:00"), count: 3) }
        }.flatMap { trip in zip(rides(trip), rides(trip).dropFirst()).map { $1[0].startTime.timeIntervalSince($0.last!.endTime) } }
        XCTAssertTrue(changes.contains(60))
        XCTAssertTrue(changes.allSatisfy { $0 >= 60 })
    }

    func testAirportConnectorNeedsTimeToWalk() {
        var checked = 0
        for hour in 8...20 {
            for trip in plan("FTVL", "OAKL", time("\(String(format: "%02d", hour)):00:00")) + plan("OAKL", "FTVL", time("\(String(format: "%02d", hour)):00:00")) {
                for (a, b) in zip(rides(trip), rides(trip).dropFirst()) where a.last?.endStation == "COLS" {
                    XCTAssertGreaterThanOrEqual(b[0].startTime.timeIntervalSince(a.last!.endTime), 300)
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 50)
    }

    func testNoTripIsBeatenByAnother() {
        for (from, to) in [("ROCK", "WARM"), ("RICH", "MLBR"), ("DUBL", "OAKL"), ("ANTC", "BERY"), ("NBRK", "SFIA")] {
            for backwards in [false, true] {
                let trips = plan(from, to, time("17:05:00"), backwards: backwards)
                XCTAssertEqual(trips.count, 5)
                for (i, a) in trips.enumerated() {
                    for (j, b) in trips.enumerated() where i != j {
                        XCTAssertFalse(b[0].startTime >= a[0].startTime && b.last!.endTime <= a.last!.endTime
                                       && rides(b).count <= rides(a).count, "\(from) to \(to)")
                    }
                }
            }
        }
    }

    /// A trip with one change, and the time it is planned for.
    private func tripWithChange() throws -> (at: Date, trip: [Connection]) {
        let at = time("10:00:00")
        return (at, try XCTUnwrap(plan("ROCK", "FTVL", at).first { rides($0).count == 2 }))
    }

    func testAvoidsConnectionsBrokenByDelays() throws {
        let (at, trip) = try tripWithChange()
        let first = rides(trip)[0], second = rides(trip)[1]
        let late = 15 * 60.0
        let live = RealtimeUpdates(day: at, delays: [first[0].startStopTimeId: .init(arrival: late, departure: late)])
        for new in plan("ROCK", "FTVL", at, live: live) {
            for (a, b) in zip(rides(new), rides(new).dropFirst()) {
                XCTAssertGreaterThanOrEqual(b[0].expectedStartTime.timeIntervalSince(a.last!.expectedEndTime), 30)
            }
            let ids = rides(new).map { $0[0].tripId }
            XCTAssertNotEqual(ids, [first[0].tripId, second[0].tripId])
            // The delay carries on down the line
            if ids.first == first[0].tripId { XCTAssertEqual(new[0].endDelay, late) }
        }
        // Delays today say nothing about tomorrow
        let tomorrow = RealtimeUpdates(day: at.addingTimeInterval(24 * 3600), delays: live.delays)
        XCTAssertEqual(plan("ROCK", "FTVL", at, live: tomorrow).first?.first?.startStopTimeId, plan("ROCK", "FTVL", at).first?.first?.startStopTimeId)
    }

    func testCatchesLateTrains() throws {
        let trip = try XCTUnwrap(plan("ROCK", "MCAR", time("10:00:00")).first)
        let left = trip[0].startTime.addingTimeInterval(120)
        XCTAssertNotEqual(plan("ROCK", "MCAR", left).first?.first?.tripId, trip[0].tripId)
        let live = RealtimeUpdates(day: left, delays: [trip[0].startStopTimeId: .init(arrival: 300, departure: 300)])
        let caught = try XCTUnwrap(plan("ROCK", "MCAR", left, live: live).first)
        XCTAssertEqual(caught[0].tripId, trip[0].tripId)
        XCTAssertEqual(caught[0].expectedStartTime, trip[0].startTime.addingTimeInterval(300))
    }

    func testAvoidsCancelledTrainsAndSkippedStops() throws {
        let (at, trip) = try tripWithChange()
        let second = rides(trip)[1][0]
        let cancelled = RealtimeUpdates(day: at, cancelledTrips: [second.tripId])
        XCTAssertFalse(plan("ROCK", "FTVL", at, live: cancelled).joined().contains { $0.tripId == second.tripId })
        let skipped = RealtimeUpdates(day: at, skippedStops: [trip.last!.endStopTimeId])
        let new = plan("ROCK", "FTVL", at, live: skipped)
        XCTAssertFalse(new.isEmpty)
        XCTAssertFalse(new.contains { $0.last!.endStopTimeId == trip.last!.endStopTimeId })
    }

    func testBoardFollowsLiveTrains() async throws {
        let core = ArrivalGTFSCore(db: db)
        let station = try XCTUnwrap(db.stations.byStopID("ROCK"))
        let scheduled = await core.arrivals(for: station, at: time("10:00:00"))
        let first = scheduled[0], second = scheduled[1], third = scheduled[2]
        // Just after the first train should have left
        let at = Self.day.date(at: first.departureTime)!.addingTimeInterval(60)
        func board(_ live: RealtimeUpdates?) async -> [StopTime] { await core.arrivals(for: station, at: at, realtime: live) }

        let withoutLive = await board(nil)
        XCTAssertFalse(withoutLive.contains { $0.id == first.id })

        // The delay is only known for an earlier stop, and carries on to this one
        let stops = db.stopTimes.byTripID(first.tripId)!.sorted { $0.stopSequence < $1.stopSequence }
        let earlier = try XCTUnwrap(stops.last { $0.stopSequence < first.stopSequence })
        let late = await board(RealtimeUpdates(day: at, delays: [earlier.id: .init(arrival: 240, departure: 240)]))
        XCTAssertEqual(late.first { $0.id == first.id }?.departureDelay, 240)
        let times = late.map { Self.day.date(at: $0.departureTime)! + ($0.departureDelay ?? 0) }
        XCTAssertEqual(times, times.sorted())
        XCTAssertTrue(times.allSatisfy { $0 >= at })

        // Once it has really left, it goes
        let gone = await board(RealtimeUpdates(day: at, delays: [first.id: .init(arrival: 30, departure: 30)]))
        XCTAssertFalse(gone.contains { $0.id == first.id })

        let changed = await board(RealtimeUpdates(day: at, skippedStops: [third.id], cancelledTrips: [second.tripId]))
        XCTAssertFalse(changed.contains { $0.id == second.id || $0.id == third.id })
        XCTAssertFalse(changed.isEmpty)

        // Yesterday's delays don't count today
        let stale = await board(RealtimeUpdates(day: at.addingTimeInterval(-24 * 3600), cancelledTrips: [second.tripId]))
        XCTAssertEqual(stale, withoutLive)
    }

    func testDaysCoverLateTrainsAndClockChanges() {
        func days(_ from: String, hours: Double) -> [String] {
            let start = ServiceDay(gtfsDate: from)!.noon
            return ServiceDay.days(from: start, to: start.addingTimeInterval(hours * 3600)).map(\.gtfsDate)
        }
        XCTAssertEqual(days("20261202", hours: 4), ["20261201", "20261202"])
        XCTAssertEqual(days("20261202", hours: 36), ["20261201", "20261202", "20261203"])
        XCTAssertEqual(days("20260307", hours: 48), ["20260306", "20260307", "20260308", "20260309"])
        XCTAssertEqual(days("20261031", hours: 48), ["20261030", "20261031", "20261101", "20261102"])
    }
}
