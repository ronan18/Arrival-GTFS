import XCTest
@testable import ArrivalLive

final class UsageTests: XCTestCase {
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func testFirstTimes() {
        var ledger = UsageLedger()
        let friday = date("2026-12-25T09:00:00-08:00")
        XCTAssertTrue(ledger.open(at: friday))
        XCTAssertFalse(ledger.open(at: friday + 3600))
        // Another day of the same week, a new week, and a new month in the same week
        XCTAssertTrue(ledger.open(at: friday + 2 * 86400))
        XCTAssertTrue(ledger.open(at: friday + 3 * 86400))
        XCTAssertTrue(ledger.open(at: friday + 7 * 86400))
        XCTAssertEqual(ledger.days["20261225"], ["active/new": 1, "active/day": 1, "active/week": 1, "active/month": 1])
        XCTAssertEqual(ledger.days["20261227"], ["active/day": 1])
        XCTAssertEqual(ledger.days["20261228"], ["active/day": 1, "active/week": 1])
        XCTAssertEqual(ledger.days["20270101"], ["active/day": 1, "active/month": 1])
    }
    func testDaysAreInTheBayArea() {
        XCTAssertEqual(UsageDay.name(date("2026-12-26T07:59:00Z")), "20261225")
        XCTAssertEqual(UsageDay.part(date("2026-12-25T16:30:00Z")), "weekday.morning")
        XCTAssertEqual(UsageDay.part(date("2026-12-27T01:30:00Z")), "weekend.evening")
        XCTAssertTrue(UsageDay.parts.contains(UsageDay.part(date("2026-12-27T12:30:00Z"))))
        XCTAssertNil(UsageDay.date("20261232"))
        XCTAssertNil(UsageDay.date("+2026122"))
    }
    func testAReportStaysTheSameUntilItArrives() {
        var ledger = UsageLedger()
        let now = date("2026-12-25T09:00:00-08:00")
        XCTAssertNil(ledger.take(channel: .appstore, version: "1"))
        ledger.count(.feature, "trip.open", at: now)
        let first = ledger.take(channel: .appstore, version: "1")
        ledger.count(.feature, "trip.open", at: now)
        // Not delivered, so the same again, also after a restart
        ledger = try! JSONDecoder().decode(UsageLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(ledger.take(channel: .appstore, version: "2"), first)
        ledger.finish("another")
        XCTAssertNotNil(ledger.sending)
        ledger.finish(first!.id, at: now)
        XCTAssertEqual(ledger.sent, now)
        let second = ledger.take(channel: .appstore, version: "2")
        XCTAssertNotEqual(second?.id, first?.id)
        XCTAssertEqual(second?.days, ["20261225": ["feature/trip.open": 1]])
    }
    func testOldCountsAndTurningOff() {
        var ledger = UsageLedger()
        let now = date("2026-12-25T09:00:00-08:00")
        ledger.count(.feature, "a", at: now - 15 * 86400)
        ledger.count(.feature, "a", at: now - 14 * 86400)
        ledger.count(.feature, "a", at: now)
        XCTAssertEqual(ledger.days.keys.sorted(), ["20261211", "20261225"])
        _ = ledger.take(channel: .appstore, version: "1")
        ledger.count(.feature, "b", at: now)
        ledger.clear()
        XCTAssertNil(ledger.take(channel: .appstore, version: "1"))
    }
    func testWidgetSettings() {
        XCTAssertEqual(UsageWidget.settings([], hasTrips: true), ["widget.any.off"])
        let settings = UsageWidget.settings([.trip, .small, .lockScreen], hasTrips: false)
        XCTAssertEqual(settings, ["widget.any.on", "widget.trip.on", "widget.ahead.off", "widget.station.off", "widget.size.small.on",
                                  "widget.size.medium.off", "widget.size.large.off", "widget.size.lock.on", "widget.chosen.off", "widget.recommends.off"])
    }
    func testModelVersions() {
        XCTAssertEqual(UsageModel.name(version: 1, isRight: true), "widget.model.1.right")
        let versions = UsageModel.versions(in: [.init(name: "widget.model.1.right", count: 6), .init(name: "widget.model.10.right", count: 9),
                                                .init(name: "widget.model.1.wrong", count: 2), .init(name: "widget.trip", count: 5)])
        XCTAssertEqual(versions.map(\.version), [10, 1])
        XCTAssertEqual(versions.map(\.right), [9, 6])
        XCTAssertEqual(versions.map(\.total), [9, 8])
    }
    func testTrip() {
        func stop(_ station: String, _ at: Int) -> LiveTripPlan.Stop { .init(station: station, name: station, sequence: at, arrives: at, departs: at) }
        let start = Int(date("2026-12-24T08:00:00-08:00").timeIntervalSince1970)
        let plan = LiveTripPlan(legs: [
            .init(trip: "1", day: "20261224", destination: "SFO", color: "ffff33", stops: [stop("ROCK", start), stop("MCAR", start + 300)]),
            .init(trip: "2", day: "20261224", destination: "Richmond", color: "FF0000", stops: [stop("MCAR", start + 600), stop("DBRK", start + 1080)]),
        ])!
        var ledger = UsageLedger()
        ledger.count(plan, at: date("2026-12-24T08:00:00-08:00"))
        // No exact time, and nothing about where to change
        XCTAssertEqual(ledger.days["20261224"], ["trip/ROCK-DBRK/weekday.morning": 1, "transfers/1": 1, "minutes/15-30": 1, "line/FFFF33": 1, "line/FF0000": 1])
    }
}
