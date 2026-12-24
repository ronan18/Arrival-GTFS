import XCTest
@testable import ArrivalLive

final class LiveStationBoardTests: XCTestCase {
    private func board(north: [Int], south: [Int], likely: LiveDirection? = nil) -> LiveStationBoard {
        func status(_ times: [Int]) -> LiveStationStatus { .init(trains: times.map { .init(destination: "X", color: nil, departs: $0, isLive: true, late: 60) }) }
        return LiveStationBoard(station: "ROCK", made: 1000, north: status(north), south: status(south), likely: likely)
    }
    func testDirections() {
        XCTAssertEqual(board(north: [1100], south: [1200]).directions(at: 1000), [.north, .south])
        XCTAssertEqual(board(north: [1100], south: [1200], likely: .south).directions(at: 1000), [.south, .north])
        // Nothing left in the likely direction
        XCTAssertEqual(board(north: [2000], south: [1100], likely: .south).directions(at: 1500), [.north])
        XCTAssertEqual(board(north: [], south: []).directions(at: 1000), [])
    }
    func testGetsOld() {
        XCTAssertTrue(board(north: [], south: []).isLive(at: 1119))
        XCTAssertFalse(board(north: [], south: []).isLive(at: 1120))
    }
    /// Phones and servers from before `late` don't send it.
    func testReadsTrainsWithoutLate() throws {
        let old = Data(#"{"trains":[{"destination":"Antioch","departs":5,"isLive":true}]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(LiveStationStatus.self, from: old).trains[0].late)
        let board = board(north: [1100], south: [1200], likely: .north)
        XCTAssertEqual(try JSONDecoder().decode(LiveStationBoard.self, from: JSONEncoder().encode(board)), board)
    }
    func testTrainsKeepTheirPlaces() throws {
        let trains = LiveTrains(trains: [nil, LiveTrain(isCanceled: true)])
        XCTAssertEqual(try JSONDecoder().decode(LiveTrains.self, from: JSONEncoder().encode(trains)), trains)
    }
}
