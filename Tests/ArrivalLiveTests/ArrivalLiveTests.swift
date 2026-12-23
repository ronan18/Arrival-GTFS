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
        XCTAssertEqual(status, LiveTripStatus(phase: .waiting, leg: 0, departs: 1020, arrives: 1600, finishes: 2200, stopsLeft: 2))
        status = plan.status(trains: [], at: 1100)
        XCTAssertEqual(status.phase, .riding)
        XCTAssertEqual(status.nextStop, "B")
        XCTAssertEqual(status.stopsLeft, 2)
        status = plan.status(trains: [], at: 1400)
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

    func testDelaysCarryOnAndTrainsWaitToLeave() {
        let plan = plan()
        let late = LiveTrain(stops: ["A": .init(arrives: 1120, departs: 1140, isLive: true, platform: "2")])
        let status = plan.status(trains: [late], at: 1100)
        XCTAssertEqual(status.phase, .waiting)
        XCTAssertEqual(status.departs, 1140)
        XCTAssertEqual(status.arrives, 1720)
        XCTAssertEqual(status.late, 120)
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
        XCTAssertEqual(plan.notice(from: status(1100), to: status(1400))?.body, "Change to the Richmond train.")
        XCTAssertNil(plan.notice(from: status(1400), to: status(1410)))
        // Only one stop on this train, so it is the next one right away
        XCTAssertEqual(plan.notice(from: status(1700), to: status(2000))?.title, "Next stop: D")
        func late(_ seconds: Int, platform: String = "1") -> LiveTripStatus {
            status(900, [LiveTrain(stops: ["A": .init(arrives: 1000 + seconds, departs: 1020 + seconds, isLive: true, platform: platform)])])
        }
        XCTAssertNil(plan.notice(from: late(0), to: late(200)))
        XCTAssertEqual(plan.notice(from: late(200), to: late(300))?.title, "Your train is 5 min late")
        XCTAssertNil(plan.notice(from: late(300), to: late(310)))
        XCTAssertEqual(plan.notice(from: late(0), to: late(0, platform: "2"))?.title, "Platform change")
        XCTAssertEqual(plan.notice(from: late(0), to: late(400))?.title, "You may miss your next train")
        XCTAssertEqual(late(10).change(from: late(0)), .none)
        XCTAssertEqual(late(40).change(from: late(0)), .small)
        XCTAssertEqual(status(1100).change(from: status(900)), .big)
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
        XCTAssertEqual(LiveNames.platform("M16-2"), "2")
        XCTAssertNil(LiveNames.platform("ROCK"))
        let request = LiveRequest(token: "ab", isDevelopment: true, trip: plan())
        XCTAssertEqual(try JSONDecoder().decode(LiveRequest.self, from: JSONEncoder().encode(request)), request)
        XCTAssertNil(LiveTripPlan(legs: []))
        XCTAssertThrowsError(try JSONDecoder().decode(LiveTripPlan.self, from: Data(#"{"legs":[]}"#.utf8)))
    }
}
