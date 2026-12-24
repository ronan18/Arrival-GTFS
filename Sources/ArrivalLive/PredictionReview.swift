import Foundation

/// Which copies of the app add to BART's times, and by how much, for the admin app.
public struct CorrectionStatus: Codable, Equatable, Sendable {
    /// What it learned, also when it's off.
    public var table: PredictionCorrection
    /// How many whole days it had to learn from, and how many it needs before it stops using `PredictionCorrection.standard`.
    public var days: Int
    public var needed: Int
    /// These show BART's own times.
    public var off: Set<UsageChannel>
    /// Whether the server's own settings turn it off for everyone, whatever `off` says.
    public var isStopped: Bool
    /// Adjusting for each train by how it's going right now. Nil while there are too few days for that.
    public var live: Live?

    public struct Live: Codable, Equatable, Sendable {
        /// How many days it learned from.
        public var days: Int
        /// How much better it was than the table alone on days it didn't learn from, as a share.
        public var gain: Double
        /// Only when it's enough better.
        public var isUsed: Bool
        /// Whether it may add over 2 minutes when the trains right before were very late too. Nil from an older server.
        public var isRaising: Bool?
        /// Whether it goes by how the whole system, the line and the track ahead are doing too. Nil from an older server.
        public var isSpreading: Bool?
        public init(days: Int, gain: Double, isUsed: Bool, isRaising: Bool? = nil, isSpreading: Bool? = nil) {
            (self.days, self.gain, self.isUsed, self.isRaising, self.isSpreading) = (days, gain, isUsed, isRaising, isSpreading)
        }
    }

    public init(table: PredictionCorrection, days: Int, needed: Int, off: Set<UsageChannel>, isStopped: Bool, live: Live? = nil) {
        (self.table, self.days, self.needed, self.off, self.isStopped, self.live) = (table, days, needed, off, isStopped, live)
    }
}

/// Turns it on or off for one kind of copy, and leaves the others as they are.
public struct CorrectionSwitch: Codable, Equatable, Sendable {
    public var channel: UsageChannel
    public var isOn: Bool
    public init(channel: UsageChannel, isOn: Bool) { (self.channel, self.isOn) = (channel, isOn) }
}

/// Whether Arrival's times were better than BART's, over a number of days.
public struct PredictionReview: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case better, same, worse
        /// Closer, but too many trains leave before the time shown.
        case early
        /// Not enough days to say.
        case unsure
    }
    /// `PredictionCorrection.standard` was made from these, so it looks better on them than it is.
    public static let practice: Set<String> = ["20261222", "20261223"]
    /// How many other days it takes to say anything.
    public static let enough = 3
    /// How much closer it has to be to call it better, and how much further off to call it worse.
    public static let margin = 0.03
    /// The most trains that may leave over 30 seconds early.
    public static let earliest = 0.15

    public let verdict: Verdict
    /// Over the days that count, or over all of them while there are none.
    public let sum: SystemCounts.Comparison
    /// How many days count, and on how many of those Arrival was closer.
    public let days: Int
    public let closer: Int

    /// Nil when nothing was compared.
    public init?(_ history: SystemHistory) {
        let all = history.days.compactMap { day in day.compared.map { (day: day.day, found: $0) } }.filter { $0.found.bart.count > 0 }
        guard !all.isEmpty else { return nil }
        let fair = all.filter { !Self.practice.contains($0.day) }
        sum = (fair.isEmpty ? all : fair).reduce(into: .init()) { $0 += $1.found }
        days = fair.count
        closer = fair.count { $0.found.gain > 0 }
        verdict = if days < Self.enough { .unsure }
            else if sum.gain <= -Self.margin { .worse }
            else if sum.arrival.share(\.sooner30) > Self.earliest { .early }
            // One very good day shouldn't hide that it usually isn't
            else if sum.gain >= Self.margin, closer * 3 >= days * 2 { .better }
            else { .same }
    }
}
