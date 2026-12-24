import Foundation

/// How much of a trip there was a location to go by, and what that did to the battery. Only counted, once for each trip. See `UsageRide`.
public struct RideCoverage: Codable, Equatable, Sendable {
    /// In seconds.
    private var riding = 0, located = 0
    private var last: Int?
    private var battery: Battery?
    private struct Battery: Codable, Equatable { let start: Int, level: Double, isExact: Bool; var end: Int, endLevel: Double, isBroken = false }

    /// The app can stop for a while. What happened then isn't known, in seconds.
    static let longestGap = 60
    /// Shorter trips say nothing about these, in seconds.
    static let leastRiding = 3 * 60, leastBattery = 20 * 60

    public init() {}

    /// Call every few seconds while someone is on a train, also when the app doesn't know which one yet.
    /// - Parameter isLocated: whether there is a good location right now.
    public mutating func ride(isLocated: Bool, at now: Int) {
        defer { last = now }
        guard let last, (1...Self.longestGap).contains(now - last) else { return }
        riding += now - last
        if isLocated { located += now - last }
    }
    /// Call when nobody is on a train, such as between two of them.
    public mutating func wait() { last = nil }
    /// - Parameters:
    ///   - level: from 0 to 1. Nil while it's charging or not known.
    ///   - isExact: whether the exact location is followed because of this. Trips where that changes don't count.
    public mutating func power(_ level: Double?, isExact: Bool, at now: Int) {
        guard let level else { battery?.isBroken = true; return }
        guard var known = battery else { return battery = Battery(start: now, level: level, isExact: isExact, end: now, endLevel: level) }
        if known.isExact != isExact || level > known.endLevel { known.isBroken = true }
        (known.end, known.endLevel) = (now, level)
        battery = known
    }
    /// What to count when the trip is over.
    public var found: [UsageRide] {
        var found: [UsageRide] = []
        if riding >= Self.leastRiding {
            let share = Double(located) / Double(riding)
            found.append(located == 0 ? .locatedNever : share < 1.0 / 3 ? .locatedLittle : share < 2.0 / 3 ? .locatedHalf : .locatedMost)
        }
        if let battery, !battery.isBroken, battery.end - battery.start >= Self.leastBattery {
            let perHour = (battery.level - battery.endLevel) * 100 * 3600 / Double(battery.end - battery.start)
            found.append(battery.isExact ? (perHour < 10 ? .exactLow : perHour < 20 ? .exactMedium : .exactHigh) : (perHour < 10 ? .roughLow : perHour < 20 ? .roughMedium : .roughHigh))
        }
        return found
    }
}
