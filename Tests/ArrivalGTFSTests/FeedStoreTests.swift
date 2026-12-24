import XCTest
@testable import ArrivalGTFS

/// Serves a made-up BART feed so these tests don't use the network.
private final class StubFeed: URLProtocol {
    static var archive = Data()
    static var lastModified = ""
    static var status = 200
    static var methods: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.methods.append(request.httpMethod ?? "")
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil,
                                       headerFields: ["Last-Modified": Self.lastModified])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if request.httpMethod == "GET" { client?.urlProtocol(self, didLoad: Self.archive) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ day: String) { now = date(day + " 12:00") }
}

private final class Stages: @unchecked Sendable {
    private let lock = NSLock()
    private var stages: [GTFSUpdateStage] = []
    var all: [GTFSUpdateStage] { lock.withLock { stages } }
    func add(_ stage: GTFSUpdateStage) { lock.withLock { stages.append(stage) } }
}

private func date(_ text: String) -> Date {
    let formatter = DateFormatter()
    formatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
    formatter.dateFormat = "yyyyMMdd HH:mm"
    return formatter.date(from: text)!
}

final class FeedStoreTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        StubFeed.status = 200
        StubFeed.methods = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore(_ clock: Clock) -> GTFSFeedStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubFeed.self]
        return GTFSFeedStore(directory: directory, feedURL: URL(string: "https://feed.test/gtfs.zip")!,
                             session: URLSession(configuration: configuration), now: { clock.now })
    }

    private func publish(_ service: String, from start: String, to end: String) {
        StubFeed.lastModified = service
        StubFeed.archive = zip([
            "agency.txt": "agency_id,agency_name\r\nBART,BART\r\n",
            "stops.txt": "stop_id,stop_name,location_type,parent_station\r\n\"A10-1\",\"Lake, Merritt\",0,LAKE\r\nLAKE,Lake Merritt,1,\r\n",
            "routes.txt": "route_id,route_type\r\n1,1\r\n",
            "trips.txt": "route_id,service_id,trip_id\r\n1,\(service),t1\r\n",
            "stop_times.txt": "trip_id,arrival_time,departure_time,stop_id,stop_sequence\r\nt1,5:48:00,05:48:00,A10-1,0\r\n",
            "calendar.txt": "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\r\n\(service),1,1,1,1,1,1,1,\(start),\(end)\r\n",
        ])
    }

    func testBoardMatchesTheWholeSchedule() async throws {
        // As if BART's schedule had been downloaded
        let folder = directory.appendingPathComponent("current")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["agency", "stops", "routes", "trips", "stop_times", "calendar", "calendar_dates", "transfers"] {
            try FileManager.default.copyItem(at: XCTUnwrap(GTFS.bundle.url(forResource: name, withExtension: "txt")),
                                             to: folder.appendingPathComponent(name + ".txt"))
        }
        let info = GTFSFeedStore.FeedInfo(version: "test", firstDay: "20260810", lastDay: "20270201")
        try JSONEncoder().encode(info).write(to: folder.appendingPathComponent("arrival_feed.json"))

        let clock = Clock("20261223")
        let store = makeStore(clock)
        let nothing = await store.loadBoard { $0.first }
        XCTAssertNil(nothing)
        let db = await store.load()
        try await store.saveBoards(for: db)
        let whole = ArrivalGTFSCore(db: db)

        // A weekday, a holiday, a Saturday, a Sunday, and overnight
        for time in ["20261223 08:00", "20261225 12:00", "20261226 23:30", "20261227 10:00", "20261224 02:00"] {
            clock.now = date(time)
            for station in db.stations.all {
                let loaded = await store.loadBoard { $0.first { $0.stopId == station.stopId } }
                let part = ArrivalGTFSCore(db: try XCTUnwrap(loaded, "\(station.stopId) \(time)"))
                XCTAssertEqual(part.db.stations.all, db.stations.all)
                XCTAssertEqual(part.db.routes, db.routes)
                let expected = await whole.arrivals(for: station, at: clock.now)
                let board = await part.arrivals(for: station, at: clock.now)
                XCTAssertEqual(board.map { [$0.id, $0.departureTime, $0.arrivalTime, $0.platformId] },
                               expected.map { [$0.id, $0.departureTime, $0.arrivalTime, $0.platformId] }, "\(station.stopId) \(time)")
                XCTAssertEqual(board.map(\.serviceDay), expected.map(\.serviceDay))
                for stopTime in board {
                    let trip = part.db.trips.byTripID(stopTime.tripId), other = db.trips.byTripID(stopTime.tripId)
                    XCTAssertEqual([trip?.routeId, trip?.tripHeadsign], [other?.routeId, other?.tripHeadsign])
                    XCTAssertEqual(trip?.directionId, other?.directionId)
                }

                // Live updates for this station work the same way
                guard let first = expected.first, let second = expected.dropFirst().first else { continue }
                let live = RealtimeUpdates(day: clock.now, delays: [first.id: .init(arrival: 1200, departure: 1200)], cancelledTrips: [second.tripId])
                let expectedLive = await whole.arrivals(for: station, at: clock.now, realtime: live).map { [$0.departureDelay ?? 0] }
                let boardLive = await part.arrivals(for: station, at: clock.now, realtime: live).map { [$0.departureDelay ?? 0] }
                XCTAssertEqual(boardLive, expectedLive, "\(station.stopId) \(time)")
            }
        }

        try Data("{".utf8).write(to: folder.appendingPathComponent("boards_2.json"))
        let damaged = await store.loadBoard { $0.first }
        XCTAssertNil(damaged)
    }

    /// BART published the schedule for January 11 on December 23, and took the one before away.
    func testNewInstallKeepsTheBundledScheduleUntilTheNextStarts() async throws {
        let clock = Clock("20261223")
        publish("january", from: "20270111", to: "20270806")
        let store = makeStore(clock)
        let first = await store.load()
        let changed = try await store.update()
        XCTAssertNil(changed)
        let status = await store.status()
        XCTAssertNil(status?.current.name)
        XCTAssertEqual(status?.next?.firstDay, date("20270111 12:00"))

        // The next time the app opens, also with a quick board
        let again = makeStore(clock)
        let db = await again.load()
        XCTAssertEqual(db.trips.all.count, first.trips.all.count)
        try await again.saveBoards(for: db)
        let board = await again.loadBoard { $0.first { $0.stopId == "ROCK" } }
        let trains = await ArrivalGTFSCore(db: try XCTUnwrap(board)).arrivals(for: try XCTUnwrap(db.stations.byStopID("ROCK")), at: clock.now)
        XCTAssertFalse(trains.isEmpty)
        let nothing = try await again.update(force: true)
        XCTAssertNil(nothing)

        clock.now = date("20270111 12:00")
        let started = await makeStore(clock).load()
        XCTAssertEqual(started.trips.all.map(\.serviceId), ["january"])
    }

    /// Such as an install from before this was handled.
    func testRepairsAScheduleThatWasUsedTooEarly() async throws {
        publish("january", from: "20270111", to: "20270806")
        let clock = Clock("20270111")
        _ = try await makeStore(clock).update()
        clock.now = date("20261223 12:00")
        let store = makeStore(clock)
        let db = await store.load()
        XCTAssertGreaterThan(db.trips.all.count, 100)
        let status = await store.status()
        XCTAssertEqual(status?.next?.firstDay, date("20270111 12:00"))
        clock.now = date("20270111 12:00")
        let started = await makeStore(clock).load()
        XCTAssertEqual(started.trips.all.map(\.serviceId), ["january"])
    }

    func testReplacesDamagedSchedule() async throws {
        let clock = Clock("20260101")
        publish("winter", from: "20260101", to: "20260601")
        _ = try await makeStore(clock).update()

        for file in ["stop_times.txt", "calendar.txt"] {
            try Data().write(to: directory.appendingPathComponent("current/" + file))
            let store = makeStore(clock)
            let bundled = await store.load()
            XCTAssertGreaterThan(bundled.trips.all.count, 1, file)
            // BART still has the same version, but it is needed again
            let repaired = try await store.update()
            XCTAssertEqual(repaired?.trips.all.map(\.serviceId), ["winter"], file)
        }
    }

    func testDownloadsOnceAndSurvivesRelaunch() async throws {
        let clock = Clock("20260105")
        publish("winter", from: "20260101", to: "20260131")
        let store = makeStore(clock)

        let first = try await store.update()
        XCTAssertEqual(first?.trips.all.map(\.serviceId), ["winter"])
        XCTAssertEqual(first?.stopTimes.all.first?.stopId, "LAKE")
        XCTAssertEqual(first?.stopTimes.all.first?.arrivalTime, "05:48:00")

        // Within the hour nothing is requested; after it, only the small check is
        let status = await store.status()
        XCTAssertEqual(status?.current.name, "gtfs.zip")
        XCTAssertEqual(status?.current.lastDay, ServiceDay(gtfsDate: "20260131")?.noon)
        XCTAssertEqual(status?.current.downloaded, clock.now)
        XCTAssertEqual(status?.lastChecked, clock.now)
        XCTAssertNil(status?.next)

        let throttled = try await store.update()
        clock.now += 3601
        let unchanged = try await store.update()
        XCTAssertNil(throttled)
        XCTAssertNil(unchanged)
        XCTAssertEqual(StubFeed.methods, ["HEAD", "GET", "HEAD"])

        let reloaded = await makeStore(clock).load()
        XCTAssertEqual(reloaded.trips.all.map(\.serviceId), ["winter"])
    }

    func testNextScheduleWaitsUntilItStarts() async throws {
        let clock = Clock("20260105")
        let store = makeStore(clock)
        publish("winter", from: "20260101", to: "20260131")
        _ = try await store.update()

        publish("spring", from: "20260201", to: "20260430")
        let early = try await store.update(force: true)
        XCTAssertNil(early)
        let status = await store.status()
        XCTAssertEqual(status?.next?.firstDay, ServiceDay(gtfsDate: "20260201")?.noon)
        let stillCurrent = await store.load()
        XCTAssertEqual(stillCurrent.trips.all.map(\.serviceId), ["winter"])

        // It takes over on its first day, even with no connection
        StubFeed.status = 503
        clock.now = date("20260201 12:00")
        let started = try await store.update(force: true)
        XCTAssertEqual(started?.trips.all.map(\.serviceId), ["spring"])
    }

    func testNextScheduleCanBeAdded() async throws {
        let store = makeStore(Clock("20260105"))
        publish("winter", from: "20260101", to: "20260131")
        let current = try await store.update()
        let db = try XCTUnwrap(current)
        let none = await store.next(), nothing = await store.addingNext(to: db)
        XCTAssertNil(none)
        XCTAssertNil(nothing)

        // It starts before the other one ends, and has a trip with the same id
        publish("spring", from: "20260130", to: "20260430")
        _ = try await store.update(force: true)
        let next = await store.next(), added = await store.addingNext(to: db)
        XCTAssertEqual(next?.start, date("20260130 03:00"))
        let both = try XCTUnwrap(added)
        func services(_ day: String) throws -> Set<String> { both.activeServices(on: try XCTUnwrap(ServiceDay(gtfsDate: day))) }
        XCTAssertEqual(try services("20260129"), ["winter"])
        XCTAssertEqual(try services("20260130"), ["spring"])
        XCTAssertEqual(try services("20260430"), ["spring"])
        XCTAssertEqual(both.stations.all, db.stations.all)
        XCTAssertEqual(both.routes.all.count, 1)
        XCTAssertEqual(Set(both.trips.all.map { $0.id + $0.serviceId }), ["t1winter", "t1-nextspring"])
        XCTAssertEqual(both.stopTimes.byTripID("t1"), db.stopTimes.byTripID("t1"))
        XCTAssertEqual(both.stopTimes.byTripID("t1-next")?.map(\.stopId), ["LAKE"])

        try Data().write(to: directory.appendingPathComponent("next/stop_times.txt"))
        let damaged = await store.addingNext(to: db), left = await store.next()
        XCTAssertNil(damaged)
        XCTAssertNil(left)
    }

    func testRevisedScheduleReplacesCurrent() async throws {
        let store = makeStore(Clock("20260105"))
        publish("winter", from: "20260101", to: "20260131")
        _ = try await store.update()
        publish("winter-fixed", from: "20260101", to: "20260131")
        let revised = try await store.update(force: true)
        XCTAssertEqual(revised?.trips.all.map(\.serviceId), ["winter-fixed"])
    }

    func testBadDownloadsLeaveTheScheduleAlone() async throws {
        let store = makeStore(Clock("20260105"))
        publish("winter", from: "20260101", to: "20260131")
        _ = try await store.update()

        let noTrips = zip(["agency.txt": "agency_id\nBART\n", "stops.txt": "stop_id\n", "routes.txt": "route_id,route_type\n",
                           "trips.txt": "wrong\n", "stop_times.txt": "wrong\n"])
        for (index, bad) in [Data("<html>".utf8), Data(StubFeed.archive.dropLast(40)), noTrips].enumerated() {
            StubFeed.archive = bad
            StubFeed.lastModified = "bad \(index)"
            do {
                _ = try await store.update(force: true)
                XCTFail("bad archive \(index) was accepted")
            } catch {}
            let kept = await store.load()
            XCTAssertEqual(kept.trips.all.map(\.serviceId), ["winter"])
        }
    }

    func testExpiredScheduleDoesntReplaceAnything() async throws {
        publish("autumn", from: "20250901", to: "20251231")
        let fresh = makeStore(Clock("20260105"))
        let nothing = try await fresh.update()
        XCTAssertNil(nothing)
        let bundled = await fresh.load()
        XCTAssertGreaterThan(bundled.trips.all.count, 1)

        let store = makeStore(Clock("20260105"))
        publish("winter", from: "20260101", to: "20260131")
        _ = try await store.update()
        publish("autumn", from: "20250901", to: "20260104")
        let changed = try await store.update(force: true)
        XCTAssertNil(changed)
        let kept = await store.load()
        XCTAssertEqual(kept.trips.all.map(\.serviceId), ["winter"])
        // One that ends today still has trains
        publish("today", from: "20250901", to: "20260105")
        let last = try await store.update(force: true)
        XCTAssertEqual(last?.trips.all.map(\.serviceId), ["today"])
    }

    func testBundledScheduleReplacesAnExpiredOne() async throws {
        let clock = Clock("20261120")
        publish("autumn", from: "20261101", to: "20261130")
        _ = try await makeStore(clock).update()
        clock.now = date("20261130 23:00")
        let last = await makeStore(clock).load()
        XCTAssertEqual(last.trips.all.map(\.serviceId), ["autumn"])
        // Even with no connection
        clock.now = date("20261223 12:00")
        let store = makeStore(clock)
        let db = await store.load()
        XCTAssertGreaterThan(db.trips.all.count, 100)
        let status = await store.status()
        XCTAssertEqual(status?.current.hasEnded(at: clock.now), false)
    }

    func testKnowsWhenAScheduleHasEnded() async throws {
        let clock = Clock("20270105")
        publish("winter", from: "20270101", to: "20270110")
        let store = makeStore(clock)
        _ = try await store.update()
        let found = await store.status(), current = try XCTUnwrap(found).current
        XCTAssertFalse(current.hasEnded(at: date("20270110 12:00")))
        // The last trains run past midnight
        XCTAssertFalse(current.hasEnded(at: date("20270111 01:00")))
        XCTAssertTrue(current.hasEnded(at: date("20270111 04:00")))
        // Neither one has any trains by now, so it stays until there is a new one
        clock.now = date("20270201 12:00")
        let kept = await makeStore(clock).load()
        XCTAssertEqual(kept.trips.all.map(\.serviceId), ["winter"])
        publish("spring", from: "20270201", to: "20270601")
        let new = try await makeStore(clock).update()
        XCTAssertEqual(new?.trips.all.map(\.serviceId), ["spring"])
    }

    func testReportsStages() async throws {
        let stages = Stages()
        publish("winter", from: "20260101", to: "20260131")
        let clock = Clock("20260105")
        let store = makeStore(clock)
        _ = try await store.update { stages.add($0) }
        XCTAssertEqual(stages.all.first, .checking)
        XCTAssertTrue(stages.all.contains(.downloading(0)))
        XCTAssertEqual(stages.all.last, .installing)

        let quiet = Stages()
        _ = try await store.update { quiet.add($0) }
        XCTAssertEqual(quiet.all, [])
        clock.now += 3601
        _ = try await store.update { quiet.add($0) }
        XCTAssertEqual(quiet.all, [.checking])
    }

    func testBundledStatus() async {
        let store = makeStore(Clock("20260105"))
        _ = await store.load()
        let status = await store.status()
        XCTAssertNotNil(status)
        XCTAssertNil(status?.current.name)
        XCTAssertNil(status?.lastChecked)
    }

    func testReadsDeflatedFiles() throws {
        let archive = try ZipArchive(data: Data(base64Encoded: "UEsDBBQAAAAIABmIll3BSEJZDAAAACwBAAAFAAAAYS50eHTLSM3JyVfIGCWJIAFQSwECFAMUAAAACAAZiJZdwUhCWQwAAAAsAQAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAALwAAAAAA")!)
        XCTAssertEqual(try archive.contents(of: "a.txt"), Data(String(repeating: "hello ", count: 50).utf8))
        XCTAssertNil(try archive.contents(of: "b.txt"))
    }
}

final class ScheduleTests: XCTestCase {
    private static let core = ArrivalGTFSCore() // the schedule bundled with the package
    private var core: ArrivalGTFSCore { Self.core }

    func testCSVQuoting() throws {
        let table = try CSVTable(data: Data("\u{FEFF}a,b\r\n\"x, \"\"y\"\"\",\r\n\r\n 1 ,2".utf8))
        XCTAssertEqual(table.header, ["a", "b"])
        XCTAssertEqual(table.rows.map(\.values), [["x, \"y\"", ""], ["1", "2"]])
    }

    func testServiceDayRunsPastMidnight() {
        let day = ServiceDay(containing: date("20261224 00:20"))
        XCTAssertEqual(day.gtfsDate, "20261223")
        XCTAssertEqual(day.date(at: "24:30:00"), date("20261224 00:30"))
        XCTAssertEqual(ServiceDay(containing: date("20261224 03:00")).gtfsDate, "20261224")
        XCTAssertNil(day.date(at: ""))
        // The clocks go forward on this day
        XCTAssertEqual(ServiceDay(containing: date("20260308 12:00")).date(at: "10:00:00"), date("20260308 10:00"))
    }

    func testPlatformsBecomeStations() {
        XCTAssertEqual(core.db.stations.all.count, 50)
        XCTAssertEqual(core.db.stations.byStopID("ROCK")?.stopName, "Rockridge")
        XCTAssertEqual(core.db.stations.stationID(forStop: "A10-1"), "LAKE")
        XCTAssertTrue(core.db.stopTimes.all.allSatisfy { core.db.stations.byStopID($0.stopId) != nil })
    }

    func testCalendarDates() throws {
        let keys = GTFSCalendar.requiredColumns
        func calendar(_ start: String, _ end: String) -> GTFSCalendar {
            GTFSCalendar(line: CSVLine(keys: keys, values: ["a", "1", "1", "1", "1", "1", "1", "1", start, end]))
        }
        let service = calendar("20260307", "20261225")
        XCTAssertEqual(service.startDate, date("20260307 00:00"))
        XCTAssertEqual(service.endDate, date("20261225 00:00"))
        for (day, runs) in [("20260306", false), ("20260307", true), ("20261225", true), ("20261226", false)] {
            XCTAssertEqual(service.runs(on: try XCTUnwrap(ServiceDay(gtfsDate: day))), runs, day)
        }
        XCTAssertFalse(calendar("bad", "bad").runs(on: try XCTUnwrap(ServiceDay(gtfsDate: "20261225"))))
    }

    func testHolidaysUseTheCalendarExceptions() {
        let christmas = core.db.activeServices(on: ServiceDay(containing: date("20261225 12:00")))
        XCTAssertFalse(christmas.isEmpty)
        XCTAssertTrue(christmas.contains("2026_08_10-SU-MVS-Sunday-015"))
        XCTAssertFalse(christmas.contains("2026_08_10-DX-MVS-Weekday-015"))
        // A schedule that starts and ends on the same day
        let newYearsEve = core.db.activeServices(on: ServiceDay(containing: date("20261231 12:00")))
        XCTAssertTrue(newYearsEve.contains("2026_08_10-DX-MVS-Weekday-102"))
    }

    func testTrainsThatEndHereArentShown() async throws {
        let at = date("20261223 10:00")
        for station in core.db.stations.all {
            let board = await core.arrivals(for: station, at: at)
            XCTAssertFalse(board.isEmpty, station.stopId)
            for stopTime in board {
                XCTAssertNotEqual(stopTime.id, core.db.stopTimes.byTripID(stopTime.tripId)?.last?.id, station.stopId)
            }
        }
        // The end of the line, so trains only go south
        let antioch = await core.arrivals(for: try XCTUnwrap(core.db.stations.byStopID("ANTC")), at: at)
        let routes = antioch.map { core.db.routes.byRouteID(core.db.trips.byTripID($0.tripId)!.routeId)!.routeShortName }
        XCTAssertEqual(Set(routes), ["Yellow-S"])
    }

    func testFindsTripByWhenItLeaves() async throws {
        let antioch = try XCTUnwrap(core.db.stations.byStopID("ANTC"))
        let board = await core.arrivals(for: antioch, at: date("20261223 10:00"))
        for stopTime in board {
            let leaves = Date(bartTime: stopTime.departureTime, on: stopTime.serviceDay!)
            for minutes in [-2.0, 0, 2] {
                XCTAssertEqual(core.departures(from: stopTime.platformId, around: leaves + minutes * 60).map(\.tripId), [stopTime.tripId])
            }
        }
        // Between trains, which are 20 minutes apart
        let first = try XCTUnwrap(board.first)
        XCTAssertTrue(core.departures(from: first.platformId, around: Date(bartTime: first.departureTime, on: first.serviceDay!) + 600).isEmpty)
    }

    func testOvernightArrivalsAreTheMorningsFirst() async throws {
        // Before a weekday, a holiday, a Saturday and a Sunday, which all start at different times
        for time in ["20261223 02:00", "20261225 02:30", "20261226 02:00", "20261227 02:00"] {
            let at = date(time)
            let morning = ServiceDay(containing: at.addingTimeInterval(6 * 3600))
            let services = core.db.activeServices(on: morning)
            for station in core.db.stations.all {
                let expected = (core.db.stopTimes.byStopID(station.stopId) ?? [])
                    .filter { services.contains(core.db.trips.byTripID($0.tripId)!.serviceId) }
                    .filter { $0.id != core.db.stopTimes.byTripID($0.tripId)!.last!.id }
                    // Where a train turns around at SFO, it leaves from the second of its two stops
                    .filter { stop in !core.db.stopTimes.byTripID(stop.tripId)!.contains { $0.stopId == stop.stopId && $0.stopSequence == stop.stopSequence + 1 } }
                    .compactMap { morning.date(at: $0.departureTime) }.min()
                let board = await core.arrivals(for: station, at: at)
                let first = try XCTUnwrap(board.first, "\(station.stopId) \(time)")
                XCTAssertEqual(Date(bartTime: first.departureTime, on: first.serviceDay!), expected, "\(station.stopId) \(time)")
                XCTAssertEqual(Set(board.map(\.id)).count, board.count)
            }
        }
    }

    func testBoardsGoOnWithTheMorning() async throws {
        let longer = ArrivalGTFSCore(db: core.db)
        longer.defaultResultLength = 30
        func times(_ station: Stop, _ at: Date, pastNight: Bool) async -> [(day: Date, leaves: Date)] {
            await longer.arrivals(for: station, at: at, pastNight: pastNight).map { ($0.serviceDay!, Date(bartTime: $0.departureTime, on: $0.serviceDay!)) }
        }
        var nights = 0
        for time in ["20261223 12:00", "20261223 20:30", "20261223 21:00", "20261223 22:30", "20261224 00:30", "20261224 01:15", "20261224 02:30", "20261224 04:00"] {
            let at = date(time), today = ServiceDay(containing: at).noon
            for station in core.db.stations.all {
                let usual = await times(station, at, pastNight: false), board = await times(station, at, pastNight: true)
                XCTAssertEqual(board.map(\.leaves), board.map(\.leaves).sorted())
                // Whatever was there before still is, in the same order
                XCTAssertEqual(board.prefix(usual.count).map(\.leaves), usual.map(\.leaves), "\(station.stopId) \(time)")
                guard let first = board.firstIndex(where: { $0.day > today }) else { continue }
                nights += 1
                // Nothing of tonight is missing before the morning, and nothing comes after it
                let services = core.db.activeServices(on: ServiceDay(containing: at))
                let left = (core.db.stopTimes.byStopID(station.stopId) ?? []).filter { stop in
                    let trip = core.db.stopTimes.byTripID(stop.tripId)!
                    return services.contains(core.db.trips.byTripID(stop.tripId)!.serviceId) && trip.last!.id != stop.id && Date(bartTime: stop.departureTime, on: today) >= at
                        && !trip.contains { $0.stopId == stop.stopId && $0.stopSequence == stop.stopSequence + 1 }
                }
                XCTAssertEqual(first, left.count, "\(station.stopId) \(time)")
                XCTAssertTrue(board[first...].allSatisfy { $0.day > today })
                // Full, or as far as a board looks. Few trains start at the ends of the lines
                XCTAssertTrue(board.count == 30 || board.last!.leaves > at.addingTimeInterval(TripPlanner.longestBoardSearch - 3600), "\(station.stopId) \(time)")
            }
            if ["20261223 12:00", "20261223 20:30", "20261224 04:00"].contains(time) { XCTAssertEqual(nights, 0, time); nights = 0 }
            if time == "20261224 01:15" { XCTAssertGreaterThan(nights, 50); nights = 0 }
            if time == "20261224 02:30" { XCTAssertEqual(nights, core.db.stations.all.count); nights = 0 }
        }
    }

    func testArrivalsThroughTheDay() async {
        let station = core.db.stations.byStopID("ROCK")!
        for time in ["20261223 08:00", "20261223 13:30", "20261224 00:10", "20261225 12:00"] {
            let at = date(time)
            let times = await core.arrivals(for: station, at: at).map { Date(bartTime: $0.departureTime, on: $0.serviceDay!) }
            XCTAssertFalse(times.isEmpty, time)
            XCTAssertEqual(times, times.sorted())
            XCTAssertTrue(times.allSatisfy { $0 >= at })
        }
    }

    private func station(_ id: String) -> Stop { core.db.stations.byStopID(id)! }

    /// Checks each trip is one a person could take, whatever way it was found.
    private func check(_ trips: [[Connection]], from: String, to: String, line: UInt = #line) {
        for trip in trips {
            XCTAssertEqual(trip.first?.startStation, from, line: line)
            XCTAssertEqual(trip.last?.endStation, to, line: line)
            for (a, b) in zip(trip, trip.dropFirst()) {
                XCTAssertEqual(a.endStation, b.startStation, line: line)
                XCTAssertGreaterThanOrEqual(b.startTime.timeIntervalSince(a.endTime), a.tripId == b.tripId ? 0 : 60, line: line)
            }
            for connection in trip {
                let service = core.db.trips.byTripID(connection.tripId)!.serviceId
                let day = ServiceDay(containing: connection.serviceDay)
                XCTAssertTrue(core.db.activeServices(on: day).contains(service), line: line)
            }
        }
        for (a, b) in zip(trips, trips.dropFirst()) {
            XCTAssertLessThan(a.first!.startTime, b.first!.startTime, line: line)
            // One that leaves later and arrives at the same time is only better if it has no more changes
            XCTAssertLessThanOrEqual(a.last!.endTime, b.last!.endTime, line: line)
        }
    }

    func testLeaveAtAnotherDay() async {
        for time in ["20261223 08:00", "20261225 13:30", "20261226 18:00", "20261231 09:00"] {
            let trips = await core.findPaths(from: station("ROCK"), to: station("WARM"), at: date(time))
            XCTAssertEqual(trips.count, 5, time)
            XCTAssertTrue(trips.allSatisfy { $0.first!.startTime >= date(time) }, time)
            XCTAssertLessThan(trips[0].first!.startTime, date(time).addingTimeInterval(3600), time)
            check(trips, from: "ROCK", to: "WARM")
        }
    }

    func testArriveBy() async {
        for time in ["20261223 09:00", "20261225 13:30", "20261227 00:15"] {
            let by = date(time)
            let trips = await core.findPaths(from: station("ROCK"), to: station("WARM"), arriveBy: by)
            XCTAssertEqual(trips.count, 5, time)
            XCTAssertTrue(trips.allSatisfy { $0.last!.endTime <= by }, time)
            check(trips, from: "ROCK", to: "WARM")

            // Leaving any later than the last trip must miss the deadline
            let later = await core.findPaths(from: station("ROCK"), to: station("WARM"),
                                             at: trips.last!.first!.startTime.addingTimeInterval(1), count: 1)
            XCTAssertTrue(later.allSatisfy { $0.last!.endTime > by }, time)
        }
    }

    func testLeaveAndArriveAgree() async {
        // Planning forwards then back from the arrival must give a trip at least as good
        for (from, to) in [("ANTC", "BERY"), ("DUBL", "OAKL"), ("RICH", "MLBR"), ("SFIA", "WARM"), ("12TH", "19TH")] {
            let leave = await core.findPaths(from: station(from), to: station(to), at: date("20261223 10:00"), count: 1)
            guard let trip = leave.first else { XCTFail("\(from) to \(to)"); continue }
            check(leave, from: from, to: to)
            let back = await core.findPaths(from: station(from), to: station(to), arriveBy: trip.last!.endTime, count: 1)
            check(back, from: from, to: to)
            XCTAssertEqual(back.first?.last?.endTime, trip.last!.endTime)
            XCTAssertGreaterThanOrEqual(back.first?.first?.startTime ?? .distantPast, trip.first!.startTime)
        }
    }

    func testOvernightFindsTheNextMorning() async {
        // After the last train on a Saturday night. Sunday service starts around 8am.
        let trips = await core.findPaths(from: station("ROCK"), to: station("EMBR"), at: date("20261227 02:30"))
        XCTAssertEqual(trips.first.map { ServiceDay.gtfsDate($0[0].startTime) }, "20261227")
        check(trips, from: "ROCK", to: "EMBR")
    }

    func testNoServiceAfterTheScheduleEnds() async {
        let trips = await core.findPaths(from: station("ROCK"), to: station("WARM"), at: date("20270301 12:00"))
        XCTAssertTrue(trips.isEmpty)
    }
}

/// Builds an uncompressed zip archive.
private func zip(_ files: [String: String]) -> Data {
    func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
    func crc32(_ data: [UInt8]) -> Int {
        var crc = ~UInt32(0)
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? 0xEDB88320 ^ (crc >> 1) : crc >> 1 }
        }
        return Int(~crc)
    }
    var body: [UInt8] = [], directory: [UInt8] = []
    for (name, text) in files {
        let contents = Array(text.utf8)
        let common = bytes(20, 2) + bytes(0, 8) + bytes(crc32(contents), 4)
            + bytes(contents.count, 4) + bytes(contents.count, 4) + bytes(name.utf8.count, 2) + bytes(0, 2)
        directory += bytes(0x02014b50, 4) + bytes(20, 2) + common + bytes(0, 10) + bytes(body.count, 4) + Array(name.utf8)
        body += bytes(0x04034b50, 4) + common + Array(name.utf8) + contents
    }
    let end = bytes(0x06054b50, 4) + bytes(0, 4) + bytes(files.count, 2) + bytes(files.count, 2)
        + bytes(directory.count, 4) + bytes(body.count, 4) + bytes(0, 2)
    return Data(body + directory + end)
}
