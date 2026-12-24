import Foundation

/// How much later trains usually leave than BART says, by how far ahead it says it.
///
/// BART is too optimistic, and more so further ahead. The server works this out every night from what trains really did, and the app
/// uses the same numbers, so that both show the same times. It's less than the usual difference on purpose: a time that is too late
/// makes people miss their train.
///
/// Not for the first stop of a train, where it waits until it has to leave, or for Antioch shuttles. BART is right about those more often.
public struct PredictionCorrection: Codable, Equatable, Sendable {
    /// From how many minutes ahead each of the numbers is.
    public static let minutes = [0, 2, 5, 10, 20, 30]
    /// Further ahead than this nobody has looked, and the last number is used.
    public static let furthest = 60
    /// The most it can be, in seconds, whatever the server says.
    public static let most = 120
    /// Where each number counts in full, in seconds ahead. In between it changes little by little, so that times don't jump.
    private static let middles = [120, 210, 450, 900, 1500, 2700]

    /// In seconds, for each of `minutes`. The first one isn't used: when a train is almost there BART knows best.
    public var all: [Int]
    /// The same for lines that are different enough, such as "Yellow-S".
    public var lines: [String: [Int]]

    public init(all: [Int], lines: [String: [Int]] = [:]) { (self.all, self.lines) = (all, lines) }

    /// From trains on December 22 and 23, 2026. For until the server knows better.
    public static let standard = PredictionCorrection(all: [0, 12, 25, 35, 41, 45])
    /// Leaves everything as BART says it.
    public static let none = PredictionCorrection(all: [0, 0, 0, 0, 0, 0])

    /// Whether it has as many numbers as it should.
    public var isValid: Bool { all.count == Self.minutes.count && lines.values.allSatisfy { $0.count == Self.minutes.count } }

    /// What to add to a time that BART predicts, in seconds.
    ///
    /// A later time always stays later than an earlier one, so a train's stops stay in order.
    /// - Parameter ahead: how long that is after BART said it, in seconds.
    public func seconds(ahead: Int, line: String? = nil) -> Int {
        let values = line.flatMap { lines[$0] } ?? all, middles = Self.middles
        guard values.count == middles.count, ahead > middles[0] else { return 0 }
        func value(_ index: Int) -> Int { index == 0 ? 0 : min(max(values[index], 0), Self.most) }
        guard let next = middles.firstIndex(where: { ahead < $0 }) else { return value(middles.count - 1) }
        let from = value(next - 1), to = value(next)
        return from + (to - from) * (ahead - middles[next - 1]) / (middles[next] - middles[next - 1])
    }
}
