import XCTest
@testable import ArrivalLive

final class TrainRulesTests: XCTestCase {
    func testTurningAroundIsOneStop() {
        func merged(_ stops: [(String, Int, Int)]) -> [String] {
            TrainRules.mergingTurnArounds(stops, station: { $0.0 }, merge: { ($1.0, $0.1, $1.2) }).map { "\($0.0) \($0.1) \($0.2)" }
        }
        XCTAssertEqual(merged([("SBRN", 1, 2), ("SFIA", 5, 5), ("SFIA", 7, 8), ("MLBR", 12, 12)]), ["SBRN 1 2", "SFIA 5 8", "MLBR 12 12"])
        // Not one that is only visited again later
        XCTAssertEqual(merged([("A", 1, 1), ("B", 2, 2), ("A", 3, 3)]), ["A 1 1", "B 2 2", "A 3 3"])
        XCTAssertEqual(merged([]), [])
    }

    func testDelaysLastUntilBARTSaysOtherwise() {
        let known = [60, nil, 120, nil, nil]
        XCTAssertEqual((0...5).map { TrainRules.lastKnown(before: $0) { known[$0] } }, [nil, 60, 60, 120, 120, 120])
    }

    /// With the times BART had on December 24, 2026.
    func testFindsTheAntiochTrains() {
        let schedule = ["E30-2": [("1965175", 1000), ("1965176", 2200)], "E20-2": [("1965175", 1420), ("1965176", 2620)]]
        func found(_ stops: (String, Int)...) -> String? {
            TrainRules.scheduledTrain(for: stops.map { (platform: $0.0, leaves: $0.1) }) { platform, _ in (schedule[platform] ?? []).map { (trip: $0.0, leaves: $0.1) } }
        }
        XCTAssertEqual(found(("E30-2", 1063), ("E20-2", 1537)), "1965175")
        XCTAssertEqual(found(("E30-2", 2263)), "1965176")
        // Another platform, or halfway between two trains
        XCTAssertNil(found(("E30-1", 2263)))
        XCTAssertNil(found(("E30-2", 1600)))
        XCTAssertNil(found())
    }

    func testTimesOfOneTrain() {
        var train = CorrectedTrain(PredictionCorrection(all: [0, 30, 30, 30, 30, 30]), line: nil)
        func times(_ arrives: Int?, _ departs: Int?, isFirst: Bool = false, isShuttle: Bool = false) -> [Int?] {
            let times = train.times(arrives: arrives, departs: departs, made: 0, station: nil, isFirst: isFirst, isShuttle: isShuttle)
            return [times.arrives, times.departs]
        }
        XCTAssertEqual(times(600, 900, isFirst: true), [900, 900])
        XCTAssertEqual(times(600, nil, isFirst: true), [600, 600])
        XCTAssertEqual(times(1200, 1220), [1230, 1250])
        XCTAssertEqual(times(nil, 1500), [nil, 1530])
        XCTAssertEqual(times(1200, 1220, isShuttle: true), [1200, 1220])
    }
}
