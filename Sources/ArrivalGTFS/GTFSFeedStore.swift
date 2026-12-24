#if canImport(Compression)
import Foundation

public enum GTFSFeedError: Error {
    case badResponse(Int)
    case missingFile(String)
    case incompleteFeed
}

/// What the store is doing during an update.
public enum GTFSUpdateStage: Equatable, Sendable {
    case checking
    /// How much has arrived, from 0 to 1.
    case downloading(Double)
    case installing
}

/// What is stored on this device.
public struct GTFSFeedStatus: Equatable, Sendable {
    public struct Feed: Equatable, Sendable {
        /// The name of BART's archive, or nil for the copy bundled with the package.
        public let name: String?
        /// Noon on the first and last days with service.
        public let firstDay: Date
        public let lastDay: Date
        public let downloaded: Date?
        /// Space used on this device, in bytes.
        public let size: Int?

        /// Whether its last day of service is over, so there are no more trains in it.
        public func hasEnded(at time: Date = Date()) -> Bool {
            ServiceDay(containing: time).noon > lastDay
        }
    }

    public let current: Feed
    /// A schedule that is downloaded but hasn't started yet.
    public let next: Feed?
    /// When BART was last successfully asked for a new schedule.
    public let lastChecked: Date?
}

/// Keeps a local copy of BART's published schedule up to date, straight from bart.gov.
///
/// BART's download link redirects to the current archive, so a small HEAD request shows whether there
/// is anything new. If BART publishes a schedule before it takes effect, it is kept as `next` and
/// replaces `current` on the day it starts. Until then a new install goes on using the copy bundled with
/// the package, because BART no longer has the schedule from before.
public actor GTFSFeedStore {
    public static let bartFeedURL = URL(string: "https://www.bart.gov/dev/schedules/google_transit.zip")!

    struct FeedInfo: Codable, Equatable {
        /// Identifies a published archive: the address it was served from and when it last changed.
        let version: String
        /// First and last days with service, written as "20261225".
        let firstDay: String
        let lastDay: String
        /// Missing from schedules saved before this was recorded.
        var downloaded: Date?
    }

    private enum Slot: String {
        case current, next
    }

    private static let requiredFiles = ["agency.txt", "stops.txt", "routes.txt", "trips.txt", "stop_times.txt"]
    private static let optionalFiles = ["calendar.txt", "calendar_dates.txt", "fare_attributes.txt", "fare_rules.txt",
                                        "frequencies.txt", "transfers.txt", "feed_info.txt"]
    private static let infoFile = "arrival_feed.json"
    private static let lastCheckFile = "last_check"

    private let directory: URL
    private let feedURL: URL
    private let session: URLSession
    private let now: @Sendable () -> Date
    private let checkInterval: TimeInterval = 60 * 60
    private let retryInterval: TimeInterval = 5 * 60
    private var nextCheck = Date.distantPast
    private var isUpdating = false
    private var bundled: FeedInfo?

    /// - Parameter directory: a folder that only this store uses.
    public init(directory: URL, feedURL: URL = GTFSFeedStore.bartFeedURL, session: URLSession = .shared) {
        self.init(directory: directory, feedURL: feedURL, session: session, now: { Date() })
    }

    init(directory: URL, feedURL: URL, session: URLSession, now: @escaping @Sendable () -> Date) {
        self.directory = directory
        self.feedURL = feedURL
        self.session = session
        self.now = now
    }

    /// The schedule to use now: the downloaded one, or the copy bundled with the package before the first download.
    public func load() -> GTFSDB {
        _ = activateNextIfDue()
        if let installed = installedDB() { return installed }
        let db = GTFSDB(from: GTFS())
        bundled = Self.bundledInfo(calendar: db.calendar.all, changes: db.calendarDates ?? [])
        return db
    }

    /// One station's trains, which is much quicker than `load()`. Anything else has to wait for that.
    /// - Parameter station: picks one of the stations.
    /// - Returns: a schedule with only the trains leaving from that station, or nil if they weren't saved yet.
    public func loadBoard(for station: @Sendable ([Stop]) -> Stop?) -> GTFSDB? {
        _ = activateNextIfDue()
        guard info(.current) != nil else { return nil }
        return StationBoards.read(from: url(.current), at: now(), choosing: station)
    }

    /// Makes `loadBoard(for:)` work the next time, if it doesn't already.
    /// - Parameter db: the schedule that was last loaded or updated.
    public nonisolated func saveBoards(for db: GTFSDB) async throws {
        guard let version = await versionWithoutBoards() else { return }
        // This takes a while, so nothing else waits for it
        let boards = try StationBoards(db: db)
        try await save(boards, version: version)
    }

    private func versionWithoutBoards() -> String? {
        StationBoards.exist(in: url(.current)) ? nil : info(.current)?.version
    }

    private func save(_ boards: StationBoards, version: String) throws {
        guard info(.current)?.version == version else { return }
        try boards.write(to: url(.current))
    }

    /// A schedule that is downloaded but hasn't started yet.
    public struct Next: Equatable, Sendable {
        /// When its first day of service starts, at 3am.
        public let start: Date
        /// Changes when BART publishes it again.
        public let version: String
    }

    /// The schedule after the one in use, if there is one.
    public func next() -> Next? {
        guard let next = info(.next), let first = ServiceDay(gtfsDate: next.firstDay) else { return nil }
        return Next(start: first.noon.addingTimeInterval(-9 * 60 * 60), version: next.version)
    }

    /// Adds the trains of the next schedule to the one in use, to look further ahead. That takes a while and more memory, so
    /// only do it when someone needs them.
    /// - Parameter db: the schedule that was last loaded or updated.
    /// - Returns: nil if there is no next schedule, or it can't be read.
    public nonisolated func addingNext(to db: GTFSDB) async -> GTFSDB? {
        guard let (gtfs, first) = await loadNext() else { return nil }
        return GTFSDB(db, followedBy: gtfs, from: first)
    }

    private func loadNext() -> (GTFS, ServiceDay)? {
        guard let next = info(.next), let first = ServiceDay(gtfsDate: next.firstDay) else { return nil }
        if let gtfs = try? GTFS(path: url(.next).path), Self.days(calendar: gtfs.calendar ?? [], changes: gtfs.calendarDates ?? []) != nil {
            return (gtfs, first)
        }
        // Damaged since it was saved. Without it, the next check downloads it again
        try? FileManager.default.removeItem(at: url(.next))
        nextCheck = .distantPast
        return nil
    }

    /// What is stored now, or nil before `load()`.
    public func status() -> GTFSFeedStatus? {
        let current = info(.current).flatMap { feed($0, in: .current) } ?? bundled.flatMap { feed($0, in: nil) }
        guard let current else { return nil }
        let checked = (try? String(contentsOf: directory.appendingPathComponent(Self.lastCheckFile), encoding: .utf8))
            .flatMap(TimeInterval.init)
        return GTFSFeedStatus(current: current, next: info(.next).flatMap { feed($0, in: .next) },
                              lastChecked: checked.map { Date(timeIntervalSince1970: $0) })
    }

    private func feed(_ info: FeedInfo, in slot: Slot?) -> GTFSFeedStatus.Feed? {
        guard let first = ServiceDay(gtfsDate: info.firstDay), let last = ServiceDay(gtfsDate: info.lastDay) else {
            return nil
        }
        let files = slot.flatMap {
            try? FileManager.default.contentsOfDirectory(at: url($0), includingPropertiesForKeys: [.fileSizeKey])
        }
        // The version is the archive's address followed by when it changed
        let address = info.version.split(separator: " ").first.flatMap { URL(string: String($0)) }
        return GTFSFeedStatus.Feed(
            name: address?.lastPathComponent, firstDay: first.noon, lastDay: last.noon, downloaded: info.downloaded,
            size: files.map { $0.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) } }
        )
    }

    /// Checks for a new schedule, at most once an hour unless forced, so this is cheap to call often.
    /// - Parameter onStage: called as the update moves along. It isn't called when there is nothing to do.
    /// - Returns: the new schedule if the one in use changed, otherwise nil.
    public func update(force: Bool = false,
                       onStage: @escaping @Sendable (GTFSUpdateStage) -> Void = { _ in }) async throws -> GTFSDB? {
        guard !isUpdating else { return nil }
        isUpdating = true
        defer { isUpdating = false }

        var changed = activateNextIfDue()
        if changed { onStage(.installing) }
        if force || now() >= nextCheck {
            // Replaced below on success, so a failure (such as being offline) is retried sooner
            nextCheck = now().addingTimeInterval(retryInterval)
            do {
                if try await downloadIfNew(onStage: onStage) { changed = true }
                nextCheck = now().addingTimeInterval(checkInterval)
                try? String(now().timeIntervalSince1970).write(
                    to: directory.appendingPathComponent(Self.lastCheckFile), atomically: true, encoding: .utf8)
            } catch where changed {
                // The check can wait: there is already a schedule to hand back
            }
        }
        return changed ? installedDB() : nil
    }

    // MARK: Downloading

    private func downloadIfNew(onStage: @escaping @Sendable (GTFSUpdateStage) -> Void) async throws -> Bool {
        onStage(.checking)
        var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "HEAD"
        let latest = try version(of: try await session.data(for: request).1)
        guard latest != info(.current)?.version, latest != info(.next)?.version else {
            return false
        }

        request.httpMethod = "GET"
        onStage(.downloading(0))
        let progress = DownloadProgress { onStage(.downloading($0)) }
        let (data, response) = try await session.data(for: request, delegate: progress)
        onStage(.installing)
        return try install(archive: data, version: version(of: response))
    }

    private func version(of response: URLResponse) throws -> String {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw GTFSFeedError.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let changed = http.value(forHTTPHeaderField: "Last-Modified") ?? http.value(forHTTPHeaderField: "ETag") ?? ""
        return "\(http.url?.absoluteString ?? "") \(changed)"
    }

    /// Unpacks and checks an archive before it replaces anything.
    /// - Returns: whether the schedule in use changed.
    func install(archive data: Data, version: String) throws -> Bool {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true // it can always be downloaded again
        try? folder.setResourceValues(values)

        let unpacked = directory.appendingPathComponent("incoming", isDirectory: true)
        try? files.removeItem(at: unpacked)
        try files.createDirectory(at: unpacked, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: unpacked) }

        let archive = try ZipArchive(data: data)
        for name in Self.requiredFiles + Self.optionalFiles {
            if let contents = try archive.contents(of: name) {
                try contents.write(to: unpacked.appendingPathComponent(name))
            } else if Self.requiredFiles.contains(name) {
                throw GTFSFeedError.missingFile(name)
            }
        }

        let feed = try Self.checkedInfo(for: GTFS(path: unpacked.path), version: version, downloaded: now())
        try JSONEncoder().encode(feed).write(to: unpacked.appendingPathComponent(Self.infoFile))

        let today = ServiceDay(containing: now()).gtfsDate
        // Without any trains left, it is no better than whatever there is already
        guard feed.lastDay >= today else { return false }
        if let current = info(.current), feed.firstDay > today, current.lastDay >= today {
            try move(unpacked, to: .next)
            return false
        }
        if feed.firstDay > today, installBundled() {
            try move(unpacked, to: .next)
            return false
        }
        try move(unpacked, to: .current)
        try? files.removeItem(at: url(.next))
        return true
    }

    private static func checkedInfo(for gtfs: GTFS, version: String, downloaded: Date) throws -> FeedInfo {
        // The days come from the service calendar because the dates in BART's feed_info.txt are often wrong
        let days = days(calendar: gtfs.calendar ?? [], changes: gtfs.calendarDates ?? [])
        let tripIDs = Set(gtfs.trips.map(\.tripId))

        guard let days, !gtfs.stops.isEmpty, !gtfs.routes.isEmpty,
              gtfs.stopTimes.contains(where: { tripIDs.contains($0.tripId) }) else {
            throw GTFSFeedError.incompleteFeed
        }
        return FeedInfo(version: version, firstDay: days.first, lastDay: days.last, downloaded: downloaded)
    }

    /// The first and last days with service.
    private static func days(calendar: [GTFSCalendar], changes: [CalendarDate]) -> (first: String, last: String)? {
        let added = changes.filter { $0.exceptionType == .serviceAdded }.map(\.date)
        guard let first = (calendar.map { ServiceDay.gtfsDate($0.startDate) } + added).min(),
              let last = (calendar.map { ServiceDay.gtfsDate($0.endDate) } + added).max() else { return nil }
        return (first, last)
    }

    // MARK: Files

    /// Puts the bundled copy in the place of a downloaded one, for when all there is to download hasn't started yet.
    /// - Returns: false if the bundled copy has no service today either.
    private func installBundled() -> Bool {
        if bundled == nil {
            let gtfs = GTFS()
            bundled = Self.bundledInfo(calendar: gtfs.calendar ?? [], changes: gtfs.calendarDates ?? [])
        }
        let today = ServiceDay(containing: now()).gtfsDate
        guard let bundled, bundled.firstDay <= today, bundled.lastDay >= today else { return false }
        let files = FileManager.default
        let copy = directory.appendingPathComponent("bundled", isDirectory: true)
        try? files.removeItem(at: copy)
        defer { try? files.removeItem(at: copy) }
        do {
            try files.createDirectory(at: copy, withIntermediateDirectories: true)
            for name in Self.requiredFiles + Self.optionalFiles {
                if let file = GTFS.bundle.url(forResource: name, withExtension: nil) {
                    try files.copyItem(at: file, to: copy.appendingPathComponent(name))
                }
            }
            try JSONEncoder().encode(bundled).write(to: copy.appendingPathComponent(Self.infoFile))
            try move(copy, to: .current)
            return true
        } catch {
            return false
        }
    }

    private static func bundledInfo(calendar: [GTFSCalendar], changes: [CalendarDate]) -> FeedInfo? {
        days(calendar: calendar, changes: changes).map { FeedInfo(version: "", firstDay: $0.first, lastDay: $0.last) }
    }

    /// Switches to the next schedule once it has started, or if the current one has run out.
    private func activateNextIfDue() -> Bool {
        let today = ServiceDay(containing: now()).gtfsDate
        // Older versions of the app used a schedule that hadn't started right away, which left them without trains
        if let current = info(.current), current.firstDay > today {
            let early = directory.appendingPathComponent("early", isDirectory: true)
            try? FileManager.default.removeItem(at: early)
            guard (try? FileManager.default.copyItem(at: url(.current), to: early)) != nil else { return false }
            defer { try? FileManager.default.removeItem(at: early) }
            guard installBundled() else { return false }
            if info(.next) == nil { try? move(early, to: .next) }
            return true
        }
        // An update of the app can come with a newer one than was downloaded
        if let current = info(.current), current.lastDay < today, info(.next).map({ $0.firstDay > today }) ?? true, installBundled() {
            return true
        }
        guard let next = info(.next) else { return false }
        if info(.current) == nil, next.firstDay > today, installBundled() { return true }
        if let current = info(.current), next.firstDay > today, current.lastDay >= today {
            return false
        }
        return (try? move(url(.next), to: .current)) != nil
    }

    private func installedDB() -> GTFSDB? {
        guard info(.current) != nil else { return nil }
        if let gtfs = try? GTFS(path: url(.current).path),
           Self.days(calendar: gtfs.calendar ?? [], changes: gtfs.calendarDates ?? []) != nil {
            return GTFSDB(from: gtfs)
        }
        // It was checked before it was saved, so it has been damaged since. Without it, the next check downloads it again
        try? FileManager.default.removeItem(at: url(.current))
        nextCheck = .distantPast
        return nil
    }

    private func url(_ slot: Slot) -> URL {
        directory.appendingPathComponent(slot.rawValue, isDirectory: true)
    }

    private func info(_ slot: Slot) -> FeedInfo? {
        guard let data = try? Data(contentsOf: url(slot).appendingPathComponent(Self.infoFile)) else { return nil }
        return try? JSONDecoder().decode(FeedInfo.self, from: data)
    }

    private func move(_ source: URL, to slot: Slot) throws {
        let destination = url(slot)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: source)
        } else {
            try FileManager.default.moveItem(at: source, to: destination)
        }
    }
}

/// Reports how much of a download has arrived.
private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    @available(iOS 16.0, macOS 13.0, *)
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        observation = task.progress.observe(\.fractionCompleted) { progress, _ in
            report(min(progress.fractionCompleted, 1))
        }
    }
}
#endif
