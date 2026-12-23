import Foundation

/// How BART is running right now, for the admin app.
public struct SystemNow: Codable, Equatable, Sendable {
    /// From when a train counts as late, in seconds. BART counts it the same way.
    public static let late = 300

    public struct Line: Codable, Equatable, Sendable {
        /// Such as "Yellow-S".
        public var line: String
        public var trains = 0
        public var late = 0
        /// Added up over its trains, in seconds.
        public var delay = 0
        public init(line: String) { self.line = line }
        public var averageDelay: Int { trains == 0 ? 0 : delay / trains }
    }
    public struct Train: Codable, Equatable, Sendable {
        /// The day and trip, such as "20261222_1965520".
        public let id: String
        public let line: String
        public let destination: String
        /// The next station's name, or where it starts.
        public let station: String
        /// When it's due there by the timetable (a Unix time).
        public let due: Int
        /// In seconds.
        public let delay: Int
        public init(id: String, line: String, destination: String, station: String, due: Int, delay: Int = 0) {
            (self.id, self.line, self.destination, self.station, self.due, self.delay) = (id, line, destination, station, due, delay)
        }
    }
    /// Where a train is, as far as anyone can tell: between two stations, by when it left one and gets to the next.
    public struct Position: Codable, Equatable, Sendable {
        /// The day and trip, such as "20261222_1965520".
        public let id: String
        public let line: String
        public let destination: String
        /// The last station, such as "ROCK". Nil for a train that is still where it starts.
        public let from: String?
        /// The next station, or where it is.
        public let to: String
        /// Unix times.
        public let left: Int
        public let arrives: Int
        /// When it should leave the next station again. Nil from a server that doesn't have this yet.
        public let leaves: Int?
        /// In seconds.
        public let delay: Int
        public init(id: String, line: String, destination: String, from: String?, to: String, left: Int, arrives: Int, leaves: Int? = nil, delay: Int) {
            (self.id, self.line, self.destination, self.from, self.to) = (id, line, destination, from, to)
            (self.left, self.arrives, self.leaves, self.delay) = (left, arrives, leaves, delay)
        }
        /// How much of the way to the next station it has done, from 0 to 1.
        /// - Parameter length: how far it is, in meters.
        public func progress(at time: Double, length: Double) -> Double {
            guard from != nil, arrives > left else { return 1 }
            return TrainMotion.share(after: time - Double(left), of: Double(arrives - left), length: length)
        }
        /// It should have left by now but hasn't, so it could be waiting anywhere before the station too.
        public func isOverdue(at time: Double) -> Bool { leaves.map { time > Double($0 + 60) } ?? false }
    }
    public struct Alert: Codable, Equatable, Sendable {
        public let text: String
        /// Unix times.
        public let first: Int
        public let last: Int
        public init(text: String, first: Int, last: Int) { (self.text, self.first, self.last) = (text, first, last) }
    }

    /// How far off the estimates were, by phones that were on the train.
    public struct Check: Codable, Equatable, Sendable {
        /// From one station to the next.
        public let stretches: Int
        /// On average, in meters.
        public let off: Int
        public init(stretches: Int, off: Int) { (self.stretches, self.off) = (stretches, off) }
    }

    /// How it was at one moment.
    public struct Point: Codable, Equatable, Sendable {
        /// A Unix time.
        public let time: Int
        public let trains: Int
        public let late: Int
        /// In seconds.
        public let averageDelay: Int
        public init(time: Int, trains: Int, late: Int, averageDelay: Int) {
            (self.time, self.trains, self.late, self.averageDelay) = (time, trains, late, averageDelay)
        }
    }

    /// When BART's feed was last read, as a Unix time. 0 if it hasn't been yet.
    public var time: Int
    public var lines: [Line] = []
    /// Nil from a server that doesn't have this yet.
    public var positions: [Position]?
    /// Nil until someone has shared a ride.
    public var check: Check?
    /// The latest ones first.
    public var lateTrains: [Train] = []
    /// BART says these don't run.
    public var canceled: [Train] = []
    /// Should have left in the last 90 minutes, but never were in the feed.
    public var missing: [Train] = []
    /// Trains that pass a station they should stop at, which is `station`.
    public var skipping: [Train] = []
    public var alerts: [Alert] = []
    /// Every 5 minutes since the day started.
    public var today: [Point] = []

    public init(time: Int) { self.time = time }
    public var trains: Int { lines.reduce(0) { $0 + $1.trains } }
    public var late: Int { lines.reduce(0) { $0 + $1.late } }
    public var averageDelay: Int { trains == 0 ? 0 : lines.reduce(0) { $0 + $1.delay } / trains }
}

/// Counts that can be added up over days.
public struct SystemCounts: Codable, Equatable, Sendable {
    /// Actual arrivals next to the timetable.
    public struct Delays: Codable, Equatable, Sendable {
        public var count = 0
        /// In seconds.
        public var total = 0
        /// By 5 minutes or more.
        public var late = 0
        public init() {}
        public mutating func add(_ delay: Int) {
            count += 1
            total += delay
            if delay >= SystemNow.late { late += 1 }
        }
        public static func += (a: inout Self, b: Self) { a.count += b.count; a.total += b.total; a.late += b.late }
        public var average: Double { count == 0 ? 0 : Double(total) / Double(count) }
        public var onTime: Double { count == 0 ? 0 : 1 - Double(late) / Double(count) }
    }
    /// Actual arrivals next to what BART predicted some time before.
    public struct Predictions: Codable, Equatable, Sendable {
        public var count = 0
        /// Without a sign, in seconds.
        public var off = 0
        public var withinMinute = 0
        /// The train came over a minute sooner than predicted, which is how people miss it.
        public var sooner = 0
        public var later = 0
        public init() {}
        /// - Parameter error: positive when the train came later than predicted.
        public mutating func add(_ error: Int) {
            count += 1
            off += abs(error)
            if error < -60 { sooner += 1 } else if error > 60 { later += 1 } else { withinMinute += 1 }
        }
        public static func += (a: inout Self, b: Self) {
            a.count += b.count; a.off += b.off; a.withinMinute += b.withinMinute; a.sooner += b.sooner; a.later += b.later
        }
        public var averageOff: Double { count == 0 ? 0 : Double(off) / Double(count) }
        public func share(_ value: KeyPath<Self, Int>) -> Double { count == 0 ? 0 : Double(self[keyPath: value]) / Double(count) }
    }
    public var delays = Delays()
    /// By how many minutes ahead of the arrival the prediction was made.
    public var predictions: [String: Predictions] = [:]
    public init() {}
    public static func += (a: inout Self, b: Self) {
        a.delays += b.delays
        for (minutes, counts) in b.predictions { a.predictions[minutes, default: .init()] += counts }
    }
}

/// How BART ran over a number of finished days, for the admin app.
public struct SystemHistory: Codable, Equatable, Sendable {
    public struct Day: Codable, Equatable, Sendable {
        /// Such as "20261225".
        public let day: String
        public let delays: SystemCounts.Delays
        public let trains: Int
        public let canceled: Int
        /// Scheduled but never in the feed. Nothing when the recording has gaps, because then nobody knows.
        public let missing: Int?
        public init(day: String, delays: SystemCounts.Delays, trains: Int, canceled: Int, missing: Int?) {
            (self.day, self.delays, self.trains, self.canceled, self.missing) = (day, delays, trains, canceled, missing)
        }
    }
    public var days: [Day] = []
    public var all = SystemCounts()
    /// By line, such as "Yellow-S".
    public var lines: [String: SystemCounts] = [:]
    /// By the station's name.
    public var stations: [String: SystemCounts] = [:]
    /// By the hour a train was due, "0" to "26": after midnight counts for the evening before.
    public var hours: [String: SystemCounts] = [:]
    /// The newest first.
    public var alerts: [SystemNow.Alert] = []
    public init() {}
}
