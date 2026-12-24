import Foundation

/// How full the recorder's database is, for the admin app.
public struct StorageStatus: Codable, Equatable, Sendable {
    /// What the recordings and their indexes take up, in bytes, and when that was, as a Unix time. Nil before it was first looked at.
    public var used: Int?
    public var time: Int?
    /// Past this many bytes the server removes the oldest prediction histories.
    public var limit: Int
    /// How much is added in a day, on average over the last week. Nil until it has watched for a day.
    public var perDay: Int?
    /// How many whole days until it's at the limit. Nil when that isn't known, or it isn't growing.
    public var daysLeft: Int?
    /// The finished days that can be downloaded, such as "20261222", and how many.
    public var from: String?
    public var to: String?
    public var days: Int
    /// How many of those have already lost their prediction histories.
    public var pruned: Int
    /// How many phones get a notification.
    public var phones: Int

    public init(used: Int?, time: Int?, limit: Int, perDay: Int?, daysLeft: Int?, from: String?, to: String?, days: Int, pruned: Int, phones: Int) {
        (self.used, self.time, self.limit, self.perDay, self.daysLeft) = (used, time, limit, perDay, daysLeft)
        (self.from, self.to, self.days, self.pruned, self.phones) = (from, to, days, pruned, phones)
    }

    /// How many days before it's full to send a notification.
    public static let warnings = [10, 5]
    public var isLow: Bool { daysLeft.map { $0 <= Self.warnings[0] } ?? false }
}

/// Whether a phone with the admin app wants to know when the database is almost full.
public struct StorageAlerts: Codable, Equatable, Sendable {
    /// For Apple's push notifications, in hex.
    public var token: String
    /// Whether the app was installed from Xcode, which Apple has another server for.
    public var isDevelopment: Bool
    public var isOn: Bool
    public init(token: String, isDevelopment: Bool, isOn: Bool) { (self.token, self.isDevelopment, self.isOn) = (token, isDevelopment, isOn) }
}

/// How a test notification went.
public struct StorageTest: Codable, Equatable, Sendable {
    public var sent: Int
    public var problem: String?
    public init(sent: Int, problem: String?) { (self.sent, self.problem) = (sent, problem) }
}
