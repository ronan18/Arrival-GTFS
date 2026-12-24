import XCTest
@testable import ArrivalLive

final class SharedTripTests: XCTestCase {
    func testSaysWhatTheTripIsLikeNow() throws {
        func stop(_ name: String, _ at: Int, _ sequence: Int) -> LiveTripPlan.Stop { .init(station: name, name: name, sequence: sequence, arrives: at, departs: at + 20) }
        let plan = LiveTripPlan(legs: [
            .init(trip: "1", day: "20261222", destination: "SFO Airport", color: "FFFF33", stops: [stop("A", 1000, 0), stop("B", 1300, 1), stop("C", 1600, 2)]),
            .init(trip: "2", day: "20261222", destination: "Richmond", color: nil, stops: [stop("C", 1900, 4), stop("D", 2200, 5)]),
        ])!
        let late = LiveTrain(stops: ["B": .init(arrives: 1360, departs: 1380, isLive: true), "C": .init(arrives: 1660, departs: 1680, isLive: true)], asOf: 1190)
        let trip = plan.shared(trains: [late, nil], began: 900, updated: 1190, at: 1200)
        XCTAssertEqual(trip.status, plan.status(trains: [late, nil], at: 1200))
        XCTAssertEqual([trip.began, trip.updated], [900, 1190])
        XCTAssertEqual(trip.legs.map(\.destination), ["SFO Airport", "Richmond"])
        XCTAssertEqual(trip.legs[0].stops.map(\.arrives), [1000, 1360, 1660])
        XCTAssertEqual(trip.legs[0].stops.map(\.plannedArrival), [1000, 1300, 1600])
        XCTAssertEqual(trip.legs[0].stops.map(\.hasLeft), [true, false, false])
        XCTAssertEqual(trip.legs[0].stops.map(\.isLive), [false, true, true])
        XCTAssertEqual(trip.legs[0].connection?.arrives, 1660)
        XCTAssertNil(trip.legs[1].connection)
        XCTAssertEqual(try JSONDecoder().decode(SharedTrip.self, from: JSONEncoder().encode(trip)), trip)
    }

    private func shared(_ status: LiveTripStatus) -> SharedTrip {
        func stop(_ name: String, _ time: Int) -> SharedTrip.Stop {
            .init(name: name, arrives: time + 60, departs: time + 80, plannedArrival: time, plannedDeparture: time + 20, hasLeft: false, isLive: true, isSkipped: false)
        }
        return SharedTrip(status: status, legs: [.init(destination: "SFO Airport", color: "FFFF33", isConnector: false, stops: [stop("Rockridge", 1000), stop("MacArthur", 1300)], connection: nil),
                                                 .init(destination: "Richmond", color: "FF0000", isConnector: false, stops: [stop("MacArthur", 1500), stop("Ashby", 1700)], connection: nil)],
                          began: nil, updated: 900)
    }

    func testSaysWhatTheyAreDoing() {
        func words(_ phase: LiveTripStatus.Phase, leg: Int = 0, stopsLeft: Int = 0, isArriving: Bool? = nil, at now: Int = 0) -> [String] {
            var status = LiveTripStatus(phase: phase, leg: leg, departs: 600, arrives: 900, finishes: 1760, nextStop: "Ashby", stopsLeft: stopsLeft, platform: "2")
            status.isArriving = isArriving
            let words = shared(status).activity(at: now)
            return [words.title, words.detail]
        }
        XCTAssertEqual(words(.waiting), ["Waiting for the SFO Airport train", "Leaves in 10 min from Rockridge, platform 2"])
        XCTAssertEqual(words(.changing, leg: 1, at: 580), ["Changing to the Richmond train", "Leaves now from MacArthur, platform 2"])
        XCTAssertEqual(words(.riding, stopsLeft: 3), ["On the SFO Airport train", "Next stop is Ashby, 3 stops to MacArthur"])
        XCTAssertEqual(words(.riding, leg: 1, stopsLeft: 1), ["On the Richmond train", "Next stop is Ashby"])
        XCTAssertEqual(words(.riding, leg: 1, stopsLeft: 1, isArriving: true)[1], "Arriving at Ashby now")
        XCTAssertEqual(words(.riding, leg: 7)[0], "Arrived") // from a server that's wrong
        XCTAssertEqual([59, 60, 3600, 3900].map(SharedTrip.duration), ["less than a minute", "1 min", "1 hr", "1 hr 5 min"])
    }

    func testShowsLikeTheAppsOwnTrips() throws {
        let trip = shared(LiveTripStatus(phase: .waiting, leg: 0, departs: 1080, arrives: 1360, finishes: 1760)), plan = try XCTUnwrap(trip.plan)
        XCTAssertEqual(trip.destination, "Ashby")
        XCTAssertEqual(plan.legs.map(\.from.name), ["Rockridge", "MacArthur"])
        XCTAssertEqual([plan.legs[0].from.departs, trip.visits(leg: 0)[0].departs], [1020, 1080])
    }

    func testKnowsItsLinks() {
        let site = URL(string: "https://share.arrival.city")!
        func id(_ link: String) -> String? { SharedTrip.id(in: URL(string: link)!, site: site) }
        XCTAssertEqual(id("https://share.arrival.city/3k9dj2m1x0ab"), "3k9dj2m1x0ab")
        XCTAssertEqual(id("https://Share.arrival.city/3k9dj2m1x0ab/?x=1"), "3k9dj2m1x0ab")
        for other in ["https://share.arrival.city", "https://share.arrival.city/abc", "https://share.arrival.city/3k9dj2m1x0ab/preview.png",
                      "https://share.arrival.city/..%2F..%2Fusage", "https://arrival.city/3k9dj2m1x0ab", "arrival://trip"] {
            XCTAssertNil(id(other), other)
        }
    }
}
