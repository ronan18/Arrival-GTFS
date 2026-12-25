import Foundation

/// How often times were good enough, by Transit's ETA Accuracy Benchmark (github.com/TransitApp/ETA-Accuracy-Benchmark).
///
/// It's stricter the closer a train is, and about trains that come sooner than was said, because people miss those. For someone who is on the
/// train that's the same: too soon and they're past their stop.
public struct ETABenchmark: Codable, Equatable, Sendable {
    public struct Bucket: Equatable, Sendable {
        /// How long before the train came the time was given, in seconds. Not including the end.
        public let ahead: Range<Int>
        /// How much later than said the train can come, in seconds. Less than 0 is sooner. Including both ends.
        public let allowed: ClosedRange<Int>
    }
    public static let buckets = [
        Bucket(ahead: 0..<180, allowed: -30...90), Bucket(ahead: 180..<360, allowed: -60...150),
        Bucket(ahead: 360..<600, allowed: -60...210), Bucket(ahead: 600..<900, allowed: -90...270),
    ]
    /// For each bucket.
    public private(set) var good = [0, 0, 0, 0], all = [0, 0, 0, 0]
    /// How many of the ones that weren't good came sooner than was said.
    public private(set) var early = [0, 0, 0, 0]

    public init() {}
    /// - Parameters:
    ///   - said: when the train was said to come.
    ///   - came: when it did.
    ///   - now: when that was said.
    public mutating func add(said: Int, came: Int, at now: Int) {
        guard let index = Self.buckets.firstIndex(where: { $0.ahead.contains(came - now) }) else { return }
        all[index] += 1
        if Self.buckets[index].allowed.contains(came - said) { good[index] += 1 } else if came < said { early[index] += 1 }
    }
    public mutating func add(_ other: ETABenchmark) {
        for index in all.indices {
            good[index] += other.good[index]
            all[index] += other.all[index]
            early[index] += other.early[index]
        }
    }
    /// From 0 to 1 for each bucket. Nil for one that has nothing in it.
    public var shares: [Double?] { zip(good, all).map { $1 == 0 ? nil : Double($0) / Double($1) } }
    /// Every bucket counts the same, though there are fewer times in the ones close by. Nil without any.
    public var score: Double? {
        let known = shares.compactMap { $0 }
        return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
    }
}
