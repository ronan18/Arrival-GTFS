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
    func testStationsOfTheirOwn() throws {
        let table = PredictionCorrection(all: [0, 30, 30, 30, 30, 30], stations: ["Red-N ROCK": 40, "Red-N MCAR": -50, "Red-N DBRK": 900])
        func seconds(_ ahead: Int, _ station: String?, line: String? = "Red-N") -> Int { table.seconds(ahead: ahead, line: line, station: station) }
        XCTAssertEqual([seconds(1000, "ROCK"), seconds(1000, "MCAR"), seconds(1000, "DBRK"), seconds(1000, "ASHB"), seconds(1000, nil)], [70, 0, 90, 30, 30])
        XCTAssertEqual([seconds(1000, "ROCK", line: "Red-S"), seconds(1000, "ROCK", line: nil)], [30, 30])
        // Little by little, and never when it's almost there
        XCTAssertEqual([60, 120, 270, 420].map { seconds($0, "ROCK") }, [0, 0, 50, 70])
        for station in ["ROCK", "MCAR", "DBRK"] {
            for ahead in 0...4000 { XCTAssertGreaterThanOrEqual(1 + seconds(ahead + 1, station), seconds(ahead, station)) }
        }
        // From a server that doesn't have them yet
        let old = try JSONDecoder().decode(PredictionCorrection.self, from: Data(#"{"all":[0,1,2,3,4,5],"lines":{}}"#.utf8))
        XCTAssertNil(old.stations)
        XCTAssertTrue(old.isValid)
    }
    func testTrainsStayInOrder() {
        let table = PredictionCorrection(all: [0, 60, 60, 60, 60, 60], stations: ["Red-N A": 60, "Red-N B": -60, "Red-N C": -60])
        var train = CorrectedTrain(table, line: "Red-N")
        // Would be 1120, 1140, 1050, 1070 and 1500
        let given = [(1000, "A"), (1020, "A"), (1050, "B"), (1070, "B"), (1500, "C")]
        XCTAssertEqual(given.map { $0.0 + train.seconds(ahead: $0.0, station: $0.1) }, [1120, 1140, 1140, 1140, 1500])
        // Nothing is added when it's off, also not when BART has them the wrong way around
        var off = CorrectedTrain(.none, line: "Red-N")
        XCTAssertEqual([1000, 700, 1100].map { off.seconds(ahead: $0, station: "A") }, [0, 0, 0])
        var wrong = CorrectedTrain(table, line: nil)
        XCTAssertEqual([1000, 700, 1100].map { wrong.seconds(ahead: $0, station: "A") }, [60, 60, 60])
    }
    func testTrainsOfTheirOwn() {
        let table = PredictionCorrection(all: [0, 30, 30, 30, 30, 30])
        var train = CorrectedTrain(table, line: "Red-N", own: ["A": 50, "B": 900, "C": -20])
        // Nothing under 2 minutes, then little by little, and never over 2 minutes or less than BART says
        XCTAssertEqual([(100, "A"), (150, "A"), (400, "A"), (1000, "B"), (1500, "C"), (2000, "D")].map { train.seconds(ahead: $0.0, station: $0.1) }, [0, 30, 50, 300, 0, 30])
    }
    func testBadTablesDoNothing() {
        let table = PredictionCorrection(all: [], lines: ["Red-N": [0, 60]])
        XCTAssertFalse(table.isValid)
        XCTAssertEqual([nil, "Red-N"].map { table.seconds(ahead: 1000, line: $0) }, [0, 0])
        XCTAssertTrue(PredictionCorrection.standard.isValid)
    }
}
