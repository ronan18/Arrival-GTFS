import XCTest
@testable import ArrivalLive

final class PredictionReviewTests: XCTestCase {
    /// - Parameters: how much later trains left than each said, in seconds.
    private func day(_ number: Int, _ bart: [Int], _ arrival: [Int]) -> SystemHistory.Day {
        var counts = SystemCounts()
        for (bart, arrival) in zip(bart, arrival) { counts.compare(ahead: 10, bart: bart, arrival: arrival) }
        return .init(day: String(20261200 + number), delays: .init(), trains: 1, canceled: 0, missing: nil, compared: counts.compared)
    }
    private func review(_ days: [SystemHistory.Day]) -> PredictionReview? {
        var history = SystemHistory()
        history.days = days
        return PredictionReview(history)
    }

    func testVerdicts() throws {
        let good = { self.day($0, [60, 60], [20, 20]) }, bad = { self.day($0, [10, 10], [40, 40]) }
        XCTAssertEqual(review([24, 25, 26].map(good))?.verdict, .better)
        XCTAssertEqual(review([24, 25, 26].map(bad))?.verdict, .worse)
        XCTAssertEqual(review([24, 25, 26].map { day($0, [60, 60], [60, 59]) })?.verdict, .same)
        // Closer, but half of them leave too early
        XCTAssertEqual(review([24, 25, 26].map { day($0, [80, 5], [10, -35]) })?.verdict, .early)
        // Better only because of one day
        let mixed = try XCTUnwrap(review([day(24, [600, 600], [0, 0]), day(25, [20, 20], [25, 25]), day(26, [20, 20], [25, 25])]))
        XCTAssertEqual(mixed.verdict, .same)
        XCTAssertEqual([mixed.days, mixed.closer], [3, 1])
        XCTAssertGreaterThan(mixed.sum.gain, 0.5)
    }
    func testDaysThatDontCount() throws {
        XCTAssertNil(review([]))
        XCTAssertNil(review([.init(day: "20261224", delays: .init(), trains: 1, canceled: 0, missing: nil)]))
        let practice = [22, 23].map { day($0, [60], [0]) }
        XCTAssertEqual(review(practice)?.verdict, .unsure)
        XCTAssertEqual(review(practice)?.sum.bart.count, 2)
        let more = try XCTUnwrap(review(practice + [24, 25].map { day($0, [60], [50]) }))
        XCTAssertEqual(more.verdict, .unsure)
        XCTAssertEqual(more.sum.arrival.averageOff, 50) // without the first two
        XCTAssertEqual(review(practice + [24, 25, 26].map { day($0, [50], [60]) })?.verdict, .worse)
    }
    func testLeavesOutTrainsThatAreAlmostThere() {
        var counts = SystemCounts()
        counts.compare(ahead: 0, bart: 9, arrival: 9)
        XCTAssertNil(counts.compared)
        counts.compare(ahead: 2, bart: 40, arrival: 30)
        XCTAssertEqual(counts.compared?.bart.count, 1)
        XCTAssertEqual(counts.compared?.gain, 0.25)
        var perfect = SystemCounts.Comparison()
        XCTAssertEqual(perfect.gain, 0)
        perfect.bart.add(0)
        perfect.arrival.add(5)
        XCTAssertEqual(perfect.gain, -1)
    }
    /// Days from before trains were adjusted count as if that did nothing.
    func testAddsUpWithAndWithoutTrains() {
        var old = SystemCounts(), new = SystemCounts()
        old.compare(ahead: 10, bart: 60, arrival: 40)
        XCTAssertNil(old.compared?.plain)
        new.compare(ahead: 10, bart: 60, arrival: 10, plain: 20)
        for (a, b) in [(old, new), (new, old)] {
            var sum = a
            sum += b
            XCTAssertEqual(sum.compared?.plain?.averageOff, 30)
            XCTAssertEqual(sum.compared?.arrival.averageOff, 25)
            XCTAssertEqual(sum.compared?.plain?.count, 2)
        }
    }
    /// From an app that is older than the build being sent along.
    func testRequestsWithoutAChannel() throws {
        let old = #"{"token":"ab","isDevelopment":false,"station":{"station":"ROCK"}}"#
        XCTAssertNil(try JSONDecoder().decode(LiveRequest.self, from: Data(old.utf8)).channel)
        let new = LiveRequest(token: "ab", isDevelopment: false, channel: .testflight, station: .init(station: "ROCK", direction: nil))
        XCTAssertEqual(try JSONDecoder().decode(LiveRequest.self, from: JSONEncoder().encode(new)).channel, .testflight)
    }
}
