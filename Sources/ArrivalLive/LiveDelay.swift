import Foundation

/// How someone wants to hear about delays on their trip.
public struct LiveDelayAlerts: Codable, Hashable, Sendable {
    /// What to choose from. 0 is for never.
    public static let choices = [5, 10, 15]
    public static let standard = 10

    /// How late a train has to be, in minutes, and how much later to say it again. 0 for never.
    public var minutes: Int
    /// Where Apple delivers notifications to this phone. Without it the Live Activity alerts them instead.
    public var token: String?

    public init(minutes: Int = Self.standard, token: String? = nil) {
        self.minutes = minutes
        self.token = token
    }
}

/// How late one of the trains on a trip is.
public struct LiveDelay: Hashable, Sendable {
    /// Tells the trains of a trip apart. The Antioch trains have the same number as the one they meet.
    public let train: String
    public let minutes: Int
    public let notice: LiveNotice
}

extension LiveTripPlan {
    /// How late each train is that someone is on or still has to take, by when it leaves or gets to where they get off.
    public func delays(trains: [LiveTrain?], at now: Int) -> [LiveDelay] {
        let status = status(trains: trains, at: now)
        // A problem is worse than a delay, and is said instead
        guard status.phase != .arrived, status.problem == nil else { return [] }
        return legs.indices[status.leg...].map { index in
            let leg = legs[index], visits = visits(leg: index, train: trains.indices.contains(index) ? trains[index] : nil, at: now)
            let isRiding = index == status.leg && status.phase == .riding
            let leaves = isRiding ? 0 : visits[0].departs - leg.from.departs, arrives = visits.last!.arrives - leg.to.arrives
            let minutes = max(0, leaves, arrives) / 60
            let body = !isRiding && leaves / 60 >= arrives / 60
                ? "The \(leg.destination) train now leaves \(leg.from.name) at \(Self.time(visits[0].departs))."
                : "\(isRiding ? "You" : "The \(leg.destination) train") should get to \(leg.to.name) at \(Self.time(visits.last!.arrives))."
            return LiveDelay(train: "\(leg.day)_\(leg.trip)_\(leg.from.station)", minutes: minutes,
                             notice: LiveNotice(title: "Your \(index == status.leg ? "" : "next ")train is \(minutes) min late", body: body, isDelay: true))
        }
    }
    /// In the Bay Area, such as "8:05 AM".
    static func time(_ time: Int) -> String {
        let parts = UsageDay.calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(time)))
        let hour = parts.hour!, minute = parts.minute!
        return "\((hour + 11) % 12 + 1):\(minute < 10 ? "0" : "")\(minute) \(hour < 12 ? "AM" : "PM")"
    }
}

/// Remembers which delays someone knows about, so that each is only said once.
public struct LiveDelayWatch: Codable, Hashable, Sendable {
    /// How many minutes late each train was when that was last said.
    private var known: [String: Int] = [:]
    public init() {}

    /// Someone sees how late a train is when they choose it, so only what changes after that is news.
    /// - Returns: whether there were any new trains.
    @discardableResult
    public mutating func meet(_ delays: [LiveDelay]) -> Bool {
        let new = delays.filter { known[$0.train] == nil }
        for delay in new { known[delay.train] = delay.minutes }
        return !new.isEmpty
    }
    /// The first delay worth saying. Once for every so many minutes, and not again when a prediction goes back and forth.
    public func news(in delays: [LiveDelay], every minutes: Int) -> LiveDelay? {
        guard minutes > 0 else { return nil }
        return delays.first { $0.minutes / minutes > (known[$0.train] ?? $0.minutes) / minutes }
    }
    public mutating func said(_ delay: LiveDelay) { known[delay.train] = max(delay.minutes, known[delay.train] ?? 0) }
}
