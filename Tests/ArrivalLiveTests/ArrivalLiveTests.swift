import XCTest
@testable import ArrivalLive

final class ArrivalLiveTests: XCTestCase {
    private func stop(_ name: String, _ at: Int, _ sequence: Int) -> LiveTripPlan.Stop {
        .init(station: name, name: name, sequence: sequence, arrives: at, departs: at + 20)
    }
    /// A to C, then a change to D.
    private func plan(isConnector: Bool = false) -> LiveTripPlan {
        LiveTripPlan(legs: [
            .init(trip: "1", day: "20261222", destination: "SFO Airport", color: "FFFF33", stops: [stop("A", 1000, 0), stop("B", 1300, 1), stop("C", 1600, 2)]),
            .init(trip: "2", day: "20261222", destination: "Richmond", color: "FF0000", isConnector: isConnector, stops: [stop("C", 1900, 4), stop("D", 2200, 5)]),
        ])!
    }

    func testWholeTripOnTheSchedule() {
        let plan = plan()
        var status = plan.status(trains: [], at: 900)
        XCTAssertEqual([status.phase == .waiting, status.isLive], [true, false])
        XCTAssertEqual([status.leg, status.departs, status.arrives, status.finishes, status.stopsLeft], [0, 1020, 1600, 2200, 2])
        XCTAssertEqual([status.trip, status.destination, status.color, status.from, status.to], ["1", "SFO Airport", "FFFF33", "A", "C"])
        status = plan.status(trains: [], at: 1100)
        XCTAssertEqual(status.phase, .riding)
        XCTAssertEqual(status.nextStop, "B")
        XCTAssertEqual(status.stopsLeft, 2)
        XCTAssertEqual(status.between, [1300])
        XCTAssertEqual(status.passed, 0)
        status = plan.status(trains: [], at: 1400)
        XCTAssertEqual(status.between, [1300])
        XCTAssertEqual(status.passed, 1)
        XCTAssertEqual(status.nextStop, "C")
        XCTAssertEqual(status.stopsLeft, 1)
        status = plan.status(trains: [], at: 1700)
        XCTAssertEqual(status.phase, .changing)
        XCTAssertEqual(status.leg, 1)
        XCTAssertEqual(status.departs, 1920)
        status = plan.status(trains: [], at: 2000)
        XCTAssertEqual(status.phase, .riding)
        XCTAssertEqual(status.leg, 1)
        XCTAssertEqual(plan.status(trains: [], at: 2230).phase, .arrived)
    }

    func testTimedTrainsMayWait() {
        func late(_ seconds: Int) -> LiveTrain { LiveTrain(stops: ["C": .init(arrives: 1920 + seconds, departs: 1940 + seconds, isLive: true)]) }
        var legs = plan().legs
        // Only the trains that are scheduled to meet do
        XCTAssertEqual(plan().status(trains: [late(60)], at: 1500).problem, .missed)
        legs[1].isTimed = true
        let timed = LiveTripPlan(legs: legs)!
        let status = timed.status(trains: [late(60)], at: 1500)
        XCTAssertNil(status.problem)
        XCTAssertEqual(status.connection?.mayWait, true)
        XCTAssertEqual(timed.status(trains: [late(-300)], at: 1500).connection?.mayWait, nil)
        // Not for long, and not once it has left
        XCTAssertEqual(timed.status(trains: [late(181)], at: 1500).problem, .missed)
        XCTAssertEqual(timed.status(trains: [late(60)], at: 1930).problem, .missed)
        // Someone who is on it didn't miss it
        XCTAssertNil(timed.boarding(1).status(trains: [late(181)], at: 2150).problem)
    }

    func testDelaysCarryOnAndTrainsWaitToLeave() {
        let plan = plan()
        let late = LiveTrain(stops: ["A": .init(arrives: 1120, departs: 1140, isLive: true, platform: "2")])
        let status = plan.status(trains: [late], at: 1100)
        XCTAssertEqual(status.phase, .waiting)
        XCTAssertEqual(status.departs, 1140)
        XCTAssertEqual(status.arrives, 1720)
        XCTAssertEqual(status.late, 120)
        // The second train is on time
        XCTAssertEqual(status.finishesLate, 0)
        XCTAssertEqual(status.platform, "2")
        XCTAssertTrue(status.isLive)
        // Still listed a little after it was due, so it is still there
        XCTAssertEqual(plan.status(trains: [late], at: 1150).phase, .waiting)
        // Then it's gone from the list, but the stops after it aren't
        let left = late.updated(with: LiveTrain(stops: ["B": .init(arrives: 1430, departs: 1450, isLive: true)]))
        let riding = plan.status(trains: [left], at: 1150)
        XCTAssertEqual(riding.phase, .riding)
        XCTAssertEqual(riding.arrives, 1730)
        XCTAssertEqual(riding.nextStop, "B")
    }

    func testAStopTheServerSawTheTrainLeave() {
        let train = LiveTrain(stops: ["A": .init(arrives: 1000, departs: 1020, hasLeft: true), "B": .init(arrives: 1300, departs: 1320, hasLeft: true)])
        XCTAssertEqual(plan().status(trains: [train], at: 1010).nextStop, "C")
    }

    func testProblems() {
        let plan = plan()
        XCTAssertNil(plan.status(trains: [nil, nil], at: 900).problem)
        XCTAssertEqual(plan.status(trains: [nil, LiveTrain(isCanceled: true)], at: 900).problem, .canceled)
        XCTAssertEqual(plan.status(trains: [LiveTrain(stops: ["C": .init(isSkipped: true)])], at: 900).problem, .skipped)
        // Six minutes late, and the next train leaves five minutes after the first gets in
        let late = LiveTrain(stops: ["A": .init(arrives: 1360, departs: 1380, isLive: true)])
        XCTAssertEqual(plan.status(trains: [late], at: 900).problem, .missed)
        XCTAssertNil(self.plan(isConnector: true).status(trains: [late], at: 900).problem)
        // Nothing to be done about a cancellation once on board
        XCTAssertNil(plan.status(trains: [LiveTrain(isCanceled: true)], at: 1100).problem)
    }

    func testNotices() {
        let plan = plan()
        func status(_ time: Int, _ trains: [LiveTrain?] = []) -> LiveTripStatus { plan.status(trains: trains, at: time) }
        XCTAssertEqual(plan.notice(from: status(1100), to: status(1400))?.body, "Get off and change to the Richmond train")
        XCTAssertNil(plan.notice(from: status(1400), to: status(1410)))
        // Only one stop on this train, so it is the next one right away
        XCTAssertEqual(plan.notice(from: status(1700), to: status(2000))?.title, "Next stop: D")
        func late(_ seconds: Int, platform: String = "1") -> LiveTripStatus {
            status(900, [LiveTrain(stops: ["A": .init(arrives: 1000 + seconds, departs: 1020 + seconds, isLive: true, platform: platform)])])
        }
        XCTAssertNil(plan.notice(from: late(0), to: late(200)))
        XCTAssertEqual(plan.notice(from: late(0), to: late(0, platform: "2"))?.title, "Platform change")
        XCTAssertEqual(plan.notice(from: late(0), to: late(400))?.title, "You may miss your next train")
        XCTAssertEqual(late(10).change(from: late(0)), .none)
        XCTAssertEqual(late(40).change(from: late(0)), .small)
        XCTAssertEqual(status(1100).change(from: status(900)), .big)
    }

    private func late(_ station: String, _ at: Int, by late: Int) -> LiveTrain {
        LiveTrain(stops: [station: .init(arrives: at + late, departs: at + 20 + late, isLive: true)])
    }
    func testDelays() {
        // Antioch trains wait, so a late one doesn't make the change impossible
        let plan = plan(isConnector: true)
        var watch = LiveDelayWatch()
        func look(_ trains: [LiveTrain?], at now: Int = 900, every minutes: Int = 10) -> LiveNotice? {
            let delays = plan.delays(trains: trains, at: now)
            watch.meet(delays)
            guard let news = watch.news(in: delays, every: minutes) else { return nil }
            watch.said(news)
            return news.notice
        }
        // Someone who starts a trip with a late train knows that
        XCTAssertNil(look([late("A", 1000, by: 240)]))
        XCTAssertNil(look([late("A", 1000, by: 599)]))
        XCTAssertNil(look([late("A", 1000, by: 900)], every: 0))
        let first = look([late("A", 1000, by: 600)])
        XCTAssertEqual(first?.title, "Your train is 10 min late")
        XCTAssertEqual(first?.body, "The SFO Airport train now leaves A at 4:27 PM.")
        XCTAssertEqual(first?.isDelay, true)
        // Going back and forth isn't news, and getting even later is
        XCTAssertNil(look([late("A", 1000, by: 300)]))
        XCTAssertNil(look([late("A", 1000, by: 660)]))
        XCTAssertEqual(look([late("A", 1000, by: 1200)])?.title, "Your train is 20 min late")
        // The next train is another one
        let next = look([late("A", 1000, by: 1200), late("C", 1900, by: 720)])
        XCTAssertEqual(next?.title, "Your next train is 12 min late")
        XCTAssertEqual(next?.body, "The Richmond train now leaves C at 4:44 PM.")
    }
    func testDelaysOnTheWay() {
        let plan = plan(isConnector: true)
        var watch = LiveDelayWatch()
        watch.meet(plan.delays(trains: [], at: 1100))
        let delays = plan.delays(trains: [late("C", 1600, by: 360)], at: 1100)
        XCTAssertNil(watch.news(in: delays, every: 10))
        XCTAssertEqual(watch.news(in: delays, every: 5)?.notice.title, "Your train is 6 min late")
        XCTAssertEqual(watch.news(in: delays, every: 5)?.notice.body, "You should get to C at 4:32 PM.")
        // That someone misses their next train is said instead
        XCTAssertEqual(self.plan().delays(trains: [late("C", 1600, by: 700)], at: 1100), [])
        XCTAssertEqual(plan.delays(trains: [], at: 2230), [])
    }
    func testTimes() {
        XCTAssertEqual([0, 8, 20, 23].map { LiveTripPlan.time(1_798_012_800 - 1_798_012_800 % 86400 + $0 * 3600 + 300) }, ["4:05 PM", "12:05 AM", "12:05 PM", "3:05 PM"])
    }

    func testStationChanges() {
        func train(_ name: String, _ at: Int) -> LiveStationStatus.Train { .init(destination: name, color: nil, departs: at, isLive: true) }
        let board = LiveStationStatus(trains: [train("Antioch", 500), train("SFO Airport", 100), train("Richmond", 700), train("Antioch", 900)])
        XCTAssertEqual(board.trains.map(\.departs), [100, 500, 700, 900])
        XCTAssertEqual(board.upcoming(at: 200).count, 3)
        XCTAssertFalse(LiveStationStatus(trains: [train("SFO Airport", 110), train("Antioch", 500), train("Richmond", 700)]).isChanged(from: board))
        XCTAssertTrue(LiveStationStatus(trains: [train("Antioch", 500), train("Richmond", 700)]).isChanged(from: board))
    }

    func testNamesAndRequests() throws {
        XCTAssertEqual(LiveNames.destination(headsign: "San Francisco / San Francisco International Airport"), "SFO Airport")
        XCTAssertEqual(LiveNames.destination(headsign: "Antioch"), "Antioch")
        XCTAssertEqual(LiveNames.destination(headsign: "Millbrae (Caltrain Transfer Platform)"), "Millbrae")
        XCTAssertEqual(LiveNames.place("Millbrae"), "Millbrae")
        XCTAssertEqual(LiveNames.platform("M16-2"), "2")
        XCTAssertNil(LiveNames.platform("ROCK"))
        let request = LiveRequest(token: "ab", isDevelopment: true, trip: plan())
        XCTAssertEqual(try JSONDecoder().decode(LiveRequest.self, from: JSONEncoder().encode(request)), request)
        XCTAssertNil(LiveTripPlan(legs: []))
        XCTAssertThrowsError(try JSONDecoder().decode(LiveTripPlan.self, from: Data(#"{"legs":[]}"#.utf8)))
    }

    func testGettingOnBeforeTheTrainLeaves() {
        let status = plan().boarding(0).status(trains: [], at: 990)
        XCTAssertEqual(status.phase, .riding)
        XCTAssertEqual([status.nextStop, status.isUnsure.map(String.init)], ["B", nil])
        XCTAssertEqual([status.leg, status.stopsLeft], [0, 2])
        // Being on the first train says nothing about the second
        XCTAssertEqual(plan().boarding(0).status(trains: [], at: 1700).phase, .changing)
    }

    func testBoardingIsJustBeforeATrainLeaves() {
        XCTAssertNil(plan().status(trains: [], at: 1020 - 91).isBoarding)
        XCTAssertEqual(plan().status(trains: [], at: 1020 - 90).isBoarding, true)
        XCTAssertNil(plan().status(trains: [], at: 1021).isBoarding)
        XCTAssertEqual(plan().status(trains: [], at: 1850).isBoarding, true) // the second train
        XCTAssertNil(plan(isConnector: true).status(trains: [], at: 1850).isBoarding)
        XCTAssertEqual(plan().status(trains: [], at: 1020 - 85).change(from: plan().status(trains: [], at: 1020 - 95)), .small)
    }

    func testChangingTrains() throws {
        func arriving(_ at: Int, _ platform: String) -> LiveTrain { LiveTrain(stops: ["C": .init(arrives: at, departs: at + 20, isLive: true, platform: platform)]) }
        let next = LiveTrain(stops: ["C": .init(arrives: 1900, departs: 1920, isLive: true, platform: "2")])
        XCTAssertNil(plan().status(trains: [], at: 900).connection)
        var change = try XCTUnwrap(plan().status(trains: [], at: 1100).connection)
        XCTAssertEqual([change.destination, change.place], ["Richmond", nil])
        XCTAssertEqual([change.arrives, change.departs, change.minutes], [1600, 1920, 5])
        XCTAssertFalse(change.isTight)
        // Late, so there's a minute and a half to get to another platform
        change = try XCTUnwrap(plan().status(trains: [arriving(1830, "1"), next], at: 1100).connection)
        XCTAssertEqual([change.place, String(change.isTight)], ["platform 2", "true"])
        change = try XCTUnwrap(plan().status(trains: [arriving(1830, "2"), next], at: 1100).connection)
        XCTAssertEqual([change.place, String(change.isTight)], ["same platform", "false"])
        // Those wait for each other
        XCTAssertEqual(plan(isConnector: true).status(trains: [arriving(1830, "1"), next], at: 1100).connection?.isTight, false)
        // Still there while changing, and gone on the last train
        XCTAssertEqual(plan().status(trains: [arriving(1600, "2"), next], at: 1700).connection?.isSamePlatform, true)
        XCTAssertNil(plan().status(trains: [], at: 2000).connection)

        let status = plan().status(trains: [arriving(1600, "2"), next], at: 1400)
        XCTAssertEqual(plan().nextStopNotice(leg: 0, connection: status.connection).body, "Get off and change to the Richmond train on the same platform")
        XCTAssertEqual(plan().nextStopNotice(leg: 1).body, "Get off")
    }

    func testArrivingIsJustBeforeTheStopToGetOffAt() throws {
        // C at 1600, then D at 2200
        XCTAssertNil(plan().status(trains: [], at: 1300).isArriving) // B isn't where to get off
        XCTAssertNil(plan().status(trains: [], at: 1554).isArriving)
        let next = plan().status(trains: [], at: 1540), arriving = plan().status(trains: [], at: 1555)
        XCTAssertEqual(arriving.isArriving, true)
        XCTAssertEqual(arriving.change(from: next), .small)
        let notice = try XCTUnwrap(plan().notice(from: next, to: arriving))
        XCTAssertEqual([notice.title, notice.body], ["Arriving at C", "Get off and change to the Richmond train"])
        XCTAssertTrue(notice.isArriving && notice.isNextStop && !notice.isDelay)
        XCTAssertNil(plan().notice(from: arriving, to: plan().status(trains: [], at: 1570)))
        XCTAssertNil(plan().status(trains: [], at: 1700).isArriving) // waiting for the next train
        XCTAssertEqual(plan().status(trains: [], at: 2160).isArriving, true)
        // Only the latter, if nobody looked in between
        XCTAssertEqual(plan().notice(from: plan().status(trains: [], at: 1200), to: arriving)?.title, "Arriving at C")
        // Goes by when the train really gets there, and not at all if it skips the stop
        func late(_ seconds: Int, isSkipped: Bool = false) -> LiveTrain { LiveTrain(stops: ["C": .init(arrives: 1600 + seconds, departs: 1620 + seconds, isLive: true, isSkipped: isSkipped)]) }
        XCTAssertNil(plan().status(trains: [late(300)], at: 1600).isArriving)
        XCTAssertEqual(plan().status(trains: [late(300)], at: 1860).isArriving, true)
        XCTAssertNil(plan().status(trains: [late(0, isSkipped: true)], at: 1570).isArriving)
        // Leaves time after saying that it's next where stops are close together
        func visit(_ arrives: Int) -> LiveTripPlan.Visit { .init(arrives: arrives, departs: arrives + 20, hasLeft: false, isLive: false, isSkipped: false) }
        XCTAssertEqual(LiveTripPlan.arriving([visit(1000), visit(1080)]), 1050)
        XCTAssertEqual(LiveTripPlan.arriving([visit(1000), visit(1010)]), 1010)
    }

    func testAsksWhetherSomeoneGotOn() {
        XCTAssertNil(plan().status(trains: [], at: 900).isUnsure)
        XCTAssertEqual(plan().status(trains: [], at: 1100).isUnsure, true)
        XCTAssertNil(plan().boarding(0).status(trains: [], at: 1100).isUnsure)
        XCTAssertNil(plan().status(trains: [], at: 1020 + 300).isUnsure) // for long enough
        XCTAssertEqual(plan().boarding(0).status(trains: [], at: 2000).isUnsure, true) // the second train is another question
        XCTAssertNil(plan(isConnector: true).status(trains: [], at: 2000).isUnsure)
        XCTAssertEqual(plan().boarding(0).status(trains: [], at: 1100).change(from: plan().status(trains: [], at: 1100)), .small)
    }

    func testOlderAppsAndServersStillUnderstand() throws {
        // What a server without the new details sends
        let old = #"{"phase":"riding","leg":0,"departs":1,"arrives":2,"finishes":3,"late":0,"stopsLeft":1,"isLive":true}"#
        XCTAssertNil(try JSONDecoder().decode(LiveTripStatus.self, from: Data(old.utf8)).destination)
        let plan = plan().boarding(1)
        XCTAssertEqual(try JSONDecoder().decode(LiveTripPlan.self, from: JSONEncoder().encode(plan)), plan)
    }

    func testAnotherTrainIsNotAPlatformChange() {
        func status(_ trip: String, _ platform: String) -> LiveTripStatus {
            LiveTripPlan(legs: [.init(trip: trip, day: "20261222", destination: "SFO Airport", color: nil, stops: [stop("A", 1000, 0), stop("B", 1300, 1)])])!
                .status(trains: [LiveTrain(stops: ["A": .init(arrives: 1000, departs: 1020, isLive: true, platform: platform)])], at: 900)
        }
        XCTAssertNil(plan().notice(from: status("1", "1"), to: status("9", "2")))
        XCTAssertEqual(plan().notice(from: status("1", "1"), to: status("1", "2"))?.title, "Platform change")
        XCTAssertEqual(status("9", "1").change(from: status("1", "1")), .big)
    }

    func testCountdownTurnsToNow() {
        XCTAssertTrue(LiveCountdown.isNewlyNow(1000, shown: 900, at: 941))
        XCTAssertFalse(LiveCountdown.isNewlyNow(1000, shown: 900, at: 940))
        XCTAssertFalse(LiveCountdown.isNewlyNow(1000, shown: 941, at: 970))
    }

    // MARK: Which train

    // A straight line with a station every 2 km, and a train that takes two minutes between them
    private func place(_ kilometers: Double, aside: Double = 0) -> LivePlace {
        LivePlace(latitude: 37.8 + aside / 110.574, longitude: -122.2 + kilometers / (111.32 * cos(37.8 * .pi / 180)))
    }
    private var places: [String: LivePlace] { ["W": place(-2), "A": place(0), "B": place(2), "C": place(4), "D": place(6)] }
    private func run(_ trip: String, leaves: Int, stations: [String] = ["A", "B", "C", "D"], late: Int = 0, known: Bool = true) -> LiveRun {
        let leg = LiveTripPlan.Leg(trip: trip, day: "20261222", destination: stations.last!, color: nil, stops: stations.enumerated().map { index, name in
            stop(name, leaves + index * 140, index)
        })
        let live = Dictionary(uniqueKeysWithValues: leg.stops.map { ($0.station, LiveTrain.Stop(arrives: $0.arrives + late, departs: $0.departs + late, isLive: true)) })
        return LiveRun(leg: leg, train: known ? LiveTrain(stops: live) : nil)
    }
    /// Follows someone who is somewhere at each time, and gives the first thing it is sure of.
    private func follow(_ planned: LiveRun, _ others: [LiveRun] = [], from start: Int, to end: Int, accuracy: Double = 60, age: Int = 0, where at: (Int) -> LivePlace) -> (TripFollower.Finding, Int)? {
        var follower = TripFollower()
        for now in stride(from: start, through: end, by: 5) {
            // Past a stop, its predictions are gone but what was said last is kept, as the app does
            if let found = follower.look(LiveSpot(place: at(now - age), accuracy: accuracy, time: now - age), planned: planned, others: others, places: places, at: now) { return (found, now) }
        }
        return nil
    }
    /// Kilometers along the line, for someone on a train that arrives at A at a time.
    private func riding(_ arrives: Int) -> (Int) -> LivePlace {
        { now in
            let since = Double(now - arrives), leg = floor(since / 140), part = min(1, max(0, (since - leg * 140 - 20) / 120))
            return self.place(since < 0 ? 0 : min(6, 2 * (leg + part)), aside: 0.2)
        }
    }

    func testFollowsSomeoneOntoTheirTrain() throws {
        let found = try XCTUnwrap(follow(run("1", leaves: 1000), [run("2", leaves: 1600), run("0", leaves: 400)], from: 800, to: 1400, where: riding(1000)))
        XCTAssertEqual(found.0, .boarded)
        XCTAssertLessThan(found.1, 1180) // before the second stop
        // Late trains too, and ones there are no predictions for
        XCTAssertEqual(follow(run("1", leaves: 1000, late: 400), [run("2", leaves: 1600)], from: 800, to: 1800, where: riding(1400))?.0, .boarded)
        XCTAssertEqual(follow(run("1", leaves: 1000, known: false), from: 800, to: 1400, where: riding(1000))?.0, .boarded)
        // A little behind what BART predicted
        XCTAssertEqual(follow(run("1", leaves: 1000), [run("2", leaves: 1600)], from: 800, to: 1600, where: riding(1060))?.0, .boarded)
    }

    func testNoticesAMissedTrain() throws {
        let found = try XCTUnwrap(follow(run("1", leaves: 1000), [run("2", leaves: 1600)], from: 800, to: 1400) { _ in self.place(0.1) })
        XCTAssertEqual(found.0, .missed)
        XCTAssertGreaterThan(found.1, 1060) // not while it could still be standing there
        XCTAssertLessThan(found.1, 1180)
        // Still coming, or nothing is known about it
        XCTAssertNil(follow(run("1", leaves: 1000, late: 900), from: 800, to: 1700) { _ in self.place(0) })
        XCTAssertNil(follow(run("1", leaves: 1000, known: false), from: 800, to: 1700) { _ in self.place(0) })
    }

    func testNoticesAnotherTrain() {
        let planned = run("1", leaves: 1600)
        // The one before, a later one, and one the wrong way
        XCTAssertEqual(follow(planned, [run("0", leaves: 1000)], from: 800, to: 1500, where: riding(1000))?.0, .other(trip: "0", day: "20261222"))
        XCTAssertEqual(follow(run("1", leaves: 1000), [run("2", leaves: 1300)], from: 1200, to: 1700, where: { $0 < 1300 ? self.place(0.4, aside: 0.3) : self.riding(1300)($0) })?.0, .other(trip: "2", day: "20261222"))
        let west = run("9", leaves: 1000, stations: ["A", "W"])
        XCTAssertEqual(follow(run("1", leaves: 1010), [west], from: 800, to: 1160) { self.place(-2 * min(1, max(0, Double($0 - 1020) / 120))) }?.0, .other(trip: "9", day: "20261222"))
    }

    func testTunnels() throws {
        let planned = run("1", leaves: 1000), others = [run("2", leaves: 1600)]
        // The phone thinks it's still at the station, but isn't sure
        XCTAssertNil(follow(planned, others, from: 800, to: 1400, accuracy: 250) { _ in self.place(0.1) })
        // Only a vague location until the train comes out of the tunnel
        func surfacing(_ planned: LiveRun, _ others: [LiveRun], arrives: Int) -> TripFollower.Finding? {
            var follower = TripFollower()
            for now in stride(from: 800, through: 1500, by: 5) {
                let isUnderground = now < arrives + 200
                if isUnderground, now % 60 != 0 { continue }
                let spot = LiveSpot(place: riding(arrives)(now), accuracy: isUnderground ? 1200 : 30, time: now)
                if let found = follower.look(spot, planned: planned, others: others, places: places, at: now) { return found }
            }
            return nil
        }
        XCTAssertEqual(surfacing(planned, others, arrives: 1000), .boarded)
        XCTAssertEqual(surfacing(run("1", leaves: 1600), [run("0", leaves: 1000)], arrives: 1000), .other(trip: "0", day: "20261222"))
    }

    func testOneOldLocationIsNotMissingATrain() {
        // The train is well on its way, and the app has one location from the platform that it looks at again and again
        func look(_ stations: [String], _ spot: (Int) -> LiveSpot) -> TripFollower.Finding? {
            let planned = run("1", leaves: 1000, stations: stations)
            let places = Dictionary(uniqueKeysWithValues: stations.enumerated().map { ($1, place(Double($0) * 2)) })
            var follower = TripFollower()
            for now in stride(from: 900, through: 1000, by: 5) { _ = follower.look(LiveSpot(place: place(0), accuracy: 40, time: now), planned: planned, others: [], places: places, at: now) }
            for now in stride(from: 1080, through: 1250, by: 5) { if let found = follower.look(spot(now), planned: planned, others: [], places: places, at: now) { return found } }
            return nil
        }
        let above = ["A", "B", "C"], tunnel = ["EMBR", "MONT", "POWL"]
        XCTAssertNil(look(above) { _ in LiveSpot(place: place(0), accuracy: 40, time: 1080) })
        XCTAssertEqual(look(above) { LiveSpot(place: place(0), accuracy: 40, time: $0) }, .missed)
        // Underground, the exact same place again and again is a phone that lost its location
        XCTAssertNil(look(tunnel) { LiveSpot(place: place(0), accuracy: 40, time: $0) })
        XCTAssertEqual(look(tunnel) { LiveSpot(place: place($0 % 10 == 0 ? 0.004 : 0), accuracy: 40, time: $0) }, .missed)
    }

    func testCountsStopsWithoutASignal() {
        let plan = plan()
        func train(asOf: Int) -> LiveTrain {
            LiveTrain(stops: ["A": .init(arrives: 1060, departs: 1080, isLive: true), "B": .init(arrives: 1360, departs: 1380, isLive: true),
                              "C": .init(arrives: 1660, departs: 1680, isLive: true)], asOf: asOf)
        }
        // BART still lists the stop, so the train is still there
        XCTAssertEqual(plan.status(trains: [train(asOf: 1370)], at: 1385).stopsLeft, 2)
        // Nothing heard for a while: no waiting for BART to say that it left
        XCTAssertEqual(plan.status(trains: [train(asOf: 1100)], at: 1379).stopsLeft, 2)
        XCTAssertEqual(plan.status(trains: [train(asOf: 1100)], at: 1381).stopsLeft, 1)
        XCTAssertEqual(train(asOf: 1100).updated(with: LiveTrain()).asOf, 1100)
    }

    /// BART dropped a train from Antioch that stood still on December 24, 2026.
    func testALateShuttleThatBARTDrops() {
        func plan(_ stations: [String]) -> LiveTripPlan {
            LiveTripPlan(legs: [.init(trip: "1", day: "20261224", destination: "SFO Airport", color: nil, stops: [stop(stations[0], 1000, 0), stop(stations[1], 1420, 1), stop(stations[2], 2080, 2)])])!.boarding(0)
        }
        func left(_ late: Int, at now: Int, _ stations: [String] = ["ANTC", "PCTR", "PITT"]) -> Int {
            let listed = LiveTrain(stops: [stations[1]: .init(arrives: 1420 + late, departs: 1440 + late, isLive: true)], asOf: now - 60)
            return plan(stations).status(trains: [listed.updated(with: LiveTrain(asOf: now))], at: now).stopsLeft
        }
        XCTAssertEqual([left(1200, at: 2640), left(1200, at: 2939), left(1200, at: 2940)], [2, 2, 1])
        // On time, or a train where not everyone gets off
        XCTAssertEqual(left(60, at: 1500), 1)
        XCTAssertEqual(left(1200, at: 2640, ["CONC", "PHIL", "WCRK"]), 1)
        // Still long before it gets there
        let gone = LiveTrain(stops: ["PCTR": .init(arrives: 2620, departs: 2640)], asOf: 2930)
        XCTAssertNil(plan(["ANTC", "PCTR", "PITT"]).status(trains: [gone], at: 2940).isArriving)
        XCTAssertEqual(plan(["ANTC", "PCTR", "PITT"]).status(trains: [LiveTrain(stops: ["PCTR": .init(arrives: 2620, departs: 2640, hasLeft: true)], asOf: 2650)], at: 2650).stopsLeft, 1)
    }

    /// The main train usually waits for the one from Antioch. On December 24, 2026 it didn't.
    func testAMainTrainThatLeavesTheShuttleBehind() throws {
        func leg(_ stops: [(String, Int)], isConnector: Bool, trip: String = "1") -> LiveTripPlan.Leg {
            .init(trip: trip, day: "20261224", destination: "SFO Airport", color: nil, isConnector: isConnector, stops: stops.enumerated().map { stop($1.0, $1.1, $0) })
        }
        let shuttle = leg([("ANTC", 1000), ("PCTR", 1420), ("PITT", 2080)], isConnector: false)
        let plan = LiveTripPlan(legs: [shuttle, leg([("PITT", 2120), ("CONC", 2600)], isConnector: true)])!.boarding(0)
        func trains(late: Int, asOf: Int, isListed: Bool) -> [LiveTrain?] {
            var main: [String: LiveTrain.Stop] = ["CONC": .init(arrives: 2600, departs: 2620, isLive: true)]
            if isListed { main["PITT"] = .init(arrives: 2120, departs: 2140, isLive: true) }
            return [LiveTrain(stops: ["PCTR": .init(arrives: 1420 + late, departs: 1440 + late, isLive: true)], asOf: asOf), LiveTrain(stops: main, asOf: asOf)]
        }
        let gone = trains(late: 1200, asOf: 2200, isListed: false)
        XCTAssertEqual(plan.status(trains: gone, at: 2210).problem, .missed)
        let missed = try XCTUnwrap(plan.missedAfterShuttle(from: 0, trains: gone, at: 2210))
        XCTAssertEqual([missed.leg, missed.arrives], [1, 3280])
        XCTAssertTrue(plan.delays(trains: gone, at: 2210).isEmpty)
        // Still there, so it may be waiting
        XCTAssertNil(plan.status(trains: trains(late: 1200, asOf: 2200, isListed: true), at: 2210).problem)
        // Not long enough to be sure, or nothing heard for a while
        XCTAssertNil(plan.status(trains: trains(late: 180, asOf: 2200, isListed: false), at: 2210).problem)
        XCTAssertNil(plan.status(trains: gone, at: 2300).problem)
        // Someone who says they're on it is
        XCTAssertNil(plan.boarding(1).status(trains: gone, at: 2210).problem)
        // The train taken instead can be missed too
        let next = LiveTripPlan(legs: [shuttle, leg([("PITT", 3320), ("CONC", 3800)], isConnector: false, trip: "2")])!.boarding(0)
        XCTAssertNil(next.missedAfterShuttle(from: 0, trains: [gone[0]], at: 2210))
        XCTAssertEqual(next.missedAfterShuttle(from: 0, trains: [trains(late: 1300, asOf: 2200, isListed: false)[0]], at: 2210)?.leg, 1)
    }

    func testDoesNotGoBackToAStop() {
        let plan = plan()
        func train(asOf: Int, b: Int, listsB: Bool = true) -> LiveTrain {
            var stops: [String: LiveTrain.Stop] = ["C": .init(arrives: 1700, departs: 1720, isLive: true)]
            if listsB { stops["B"] = .init(arrives: b - 20, departs: b, isLive: true) }
            return LiveTrain(stops: stops, asOf: asOf)
        }
        // Said soon after the train should leave, even though BART still lists the stop
        XCTAssertEqual(plan.status(trains: [train(asOf: 1370, b: 1380)], at: 1385).stopsLeft, 2)
        XCTAssertEqual(plan.status(trains: [train(asOf: 1370, b: 1380)], at: 1391).stopsLeft, 1)
        let left = plan.remembering([train(asOf: 1370, b: 1380)], at: 1391)[0]!
        // A little later than that is still the same train leaving
        XCTAssertEqual(plan.status(trains: [left.updated(with: train(asOf: 1390, b: 1405))], at: 1395).stopsLeft, 1)
        XCTAssertEqual(plan.status(trains: [left.updated(with: train(asOf: 1390, b: 0, listsB: false))], at: 1395).stopsLeft, 1)
        // But it hasn't left if BART says it takes minutes, such as when it stood still without a signal
        XCTAssertEqual(plan.status(trains: [left.updated(with: train(asOf: 1390, b: 1600))], at: 1395).stopsLeft, 2)
    }

    /// 19th Street and 12th Street are less than a minute apart.
    func testShortRides() {
        let plan = LiveTripPlan(legs: [.init(trip: "1", day: "20261222", destination: "SFO Airport", color: "FFFF33", stops: [stop("A", 1000, 0), stop("B", 1300, 1), stop("C", 1380, 2)])])!
        // Late at B, but expected at C two seconds after that
        let train = LiveTrain(stops: ["B": .init(arrives: 1340, departs: 1400, isLive: true), "C": .init(arrives: 1402, departs: 1460, isLive: true)], asOf: 1390)
        XCTAssertEqual(plan.status(trains: [train], at: 1399).stopsLeft, 2)
        let status = plan.status(trains: [train], at: 1400)
        XCTAssertEqual([status.stopsLeft, status.arrives], [1, 1430])
        XCTAssertEqual(plan.status(trains: [train], at: 1440).phase, .riding)
    }

    func testDoesNotGuess() {
        let planned = run("1", leaves: 1000), others = [run("2", leaves: 1600)]
        XCTAssertNil(follow(planned, others, from: 800, to: 1400, accuracy: 1100, where: riding(1000))) // vague
        XCTAssertNil(follow(planned, others, from: 800, to: 1400, age: 120, where: riding(1000))) // old
        XCTAssertNil(follow(planned, others, from: 1100, to: 1400, where: riding(1000))) // never at the station: it could be a car
        XCTAssertNil(follow(planned, others, from: 800, to: 1800) { self.place(0, aside: min(4, max(0, Double($0 - 900) / 100))) }) // walked off
        // Two trains almost together, neither of them the planned one
        XCTAssertNil(follow(run("1", leaves: 2000), [run("2", leaves: 1000), run("3", leaves: 1030)], from: 800, to: 1400, where: riding(1015)))
    }
    func testKeepsTimesByLocation() {
        let own = LiveTrain(stops: ["A": .init(arrives: 100, departs: 120, hasLeft: true), "B": .init(arrives: 700, departs: 720, isLive: true), "C": .init(arrives: 900, departs: 920)], asOf: 90)
        let server = LiveTrain(stops: ["A": .init(isSkipped: true), "B": .init(arrives: 300, departs: 320, isLive: true), "C": .init(isSkipped: true), "D": .init(arrives: 1000)], asOf: 200)
        var expected = own
        expected.stops["C"]?.isSkipped = true
        XCTAssertEqual(own.keepingTimes(with: server), expected)
        XCTAssertTrue(own.keepingTimes(with: LiveTrain(isCanceled: true)).isCanceled)
        XCTAssertEqual(own.keepingTimes(with: LiveTrain()), own)
    }
    func testAddsNewerPredictionsToEachTrain() throws {
        func leg(_ trip: String, _ time: Int) -> LiveTripPlan.Leg {
            .init(trip: trip, day: "20261223", destination: "", color: nil, stops: [.init(station: "A", name: "A", sequence: 0, arrives: time, departs: time), .init(station: "B", name: "B", sequence: 1, arrives: time + 60, departs: time + 60)])
        }
        let plan = try XCTUnwrap(LiveTripPlan(legs: [leg("1", 100), leg("2", 300)]))
        let old = LiveTrain(stops: ["A": .init(arrives: 100, isLive: true)], isCanceled: true), new = LiveTrain(stops: ["B": .init(arrives: 170, isLive: true)])
        XCTAssertEqual(plan.updating([old], with: [nil, new]), [LiveTrain(stops: ["A": .init(arrives: 100)], isCanceled: true), new])
        XCTAssertEqual(plan.updating([old, nil], with: [new]), [old.updated(with: new), nil])
        XCTAssertEqual(plan.updating([], with: []), [nil, nil])
    }
}
