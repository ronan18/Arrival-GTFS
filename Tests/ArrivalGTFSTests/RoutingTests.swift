//
//  RoutingTests.swift
//  Arrival-GTFSTests
//
//  Created by Ronan Furuta on 8/9/23.
//

import Foundation
import XCTest
@testable import ArrivalGTFS
class RoutingTests: XCTestCase {
    let agtfs = ArrivalGTFSCore()
   
    /// An ordinary Wednesday in the bundled schedule
    static let day = ServiceDay(gtfsDate: "20261202")!
    let at = day.date(at: "10:00:00")!
    func testAllPossibleRoutes() async throws {
        let noon = Self.day.noon
        let agtfs = agtfs
        await withTaskGroup(of: Void.self) { group in
            for start in agtfs.db.stations.all {
                group.addTask {
                    for end in agtfs.db.stations.all where start != end {
                        let trips = await agtfs.findPaths(from: start, to: end, at: noon, count: 1)
                        XCTAssertFalse(trips.isEmpty, "\(start.stopId) to \(end.stopId)")
                    }
                }
            }
        }
    }
    func testFourOptionsSpeed() {
        
       
            var res: [[Connection]] = []
            let startStation = agtfs.db.stations.byStopID("WARM")!
            let endStation = agtfs.db.stations.byStopID("SFIA")!
        self.measure {
        let exp = expectation(description: "Finished")
  
            Task {
              res = await agtfs.findPaths(from: startStation, to: endStation, at: at)
                exp.fulfill()
            }
            wait(for: [exp], timeout: 500.0)
        }
            res.forEach({trip in
                guard trip.count >= 1 else {
                    return
                }
                print("-------STARTING TRIP at \(trip.first!.startTime.formatted(date: .omitted, time: .shortened)) with \(trip.count) LEGS arrives at \(trip.last!.endTime.formatted(date: .omitted, time: .shortened))--------")
                trip.forEach({con in
                    print(con.description)
                })
                print("-------ENDING TRIP with \(trip.count) LEGS--------")
            })
        
            
        
    }
}
