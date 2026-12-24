import XCTest
@testable import ArrivalLive

final class PredictionCorrectionTests: XCTestCase {
    func testGrowsWithHowFarAhead() {
        let table = PredictionCorrection.standard
        XCTAssertEqual([-60, 0, 120, 210, 330, 450, 900, 1500, 2700, 90_000].map { table.seconds(ahead: $0) }, [0, 0, 0, 12, 18, 25, 35, 41, 45, 45])
        XCTAssertEqual(PredictionCorrection.none.seconds(ahead: 1000), 0)
    }
    func testLinesOfTheirOwn() {
        let table = PredictionCorrection(all: [0, 10, 10, 10, 10, 10], lines: ["Red-N": [0, 60, 60, 60, 60, 60]])
        XCTAssertEqual([nil, "Red-S", "Red-N"].map { table.seconds(ahead: 1000, line: $0) }, [10, 10, 60])
    }
    /// Even when the numbers go up and down as much as they can.
    func testStopsStayInOrder() {
        let table = PredictionCorrection(all: [900, 120, 0, 5000, -80, 120])
        var last = 0
        for ahead in 0...4000 {
            let added = table.seconds(ahead: ahead)
            XCTAssertTrue((0...120).contains(added))
            XCTAssertGreaterThanOrEqual(ahead + added, last)
            last = ahead + added
        }
    }
    func testBadTablesDoNothing() {
        let table = PredictionCorrection(all: [], lines: ["Red-N": [0, 60]])
        XCTAssertFalse(table.isValid)
        XCTAssertEqual([nil, "Red-N"].map { table.seconds(ahead: 1000, line: $0) }, [0, 0])
        XCTAssertTrue(PredictionCorrection.standard.isValid)
    }
}
