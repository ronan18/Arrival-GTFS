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
    /// The most for a train with numbers of its own. Only when the trains right before it were just as late.
    public static let mostForTrain = 300
    /// Where each number counts in full, in seconds ahead. In between it changes little by little, so that times don't jump.
    private static let middles = [120, 210, 450, 900, 1500, 2700]

    /// In seconds, for each of `minutes`. The first one isn't used: when a train is almost there BART knows best.
    public var all: [Int]
    /// The same for lines that are different enough, such as "Yellow-S".
    public var lines: [String: [Int]]

    /// What to add on top of that at some stops, by `key(line:station:)`. Can be less than 0. Counts in full from 7 minutes ahead.
    /// Nil from a server that doesn't have this yet.
    public var stations: [String: Int]?
    /// The most one of those can be, either way.
    public static let mostByStation = 60
    /// Such as "Yellow-S ROCK".
    public static func key(line: String, station: String) -> String { "\(line) \(station)" }

    public init(all: [Int], lines: [String: [Int]] = [:], stations: [String: Int]? = nil) { (self.all, self.lines, self.stations) = (all, lines, stations) }

    /// From trains on December 22 and 23, 2026. For until the server knows better.
    public static let standard = PredictionCorrection(all: [0, 12, 25, 35, 41, 45])
    /// Leaves everything as BART says it.
    public static let none = PredictionCorrection(all: [0, 0, 0, 0, 0, 0])

    /// Whether it has as many numbers as it should.
    public var isValid: Bool { all.count == Self.minutes.count && lines.values.allSatisfy { $0.count == Self.minutes.count } }

    /// What to add to a time that BART predicts, in seconds.
    ///
    /// At one station a later time always stays later than an earlier one. For the stops of a train, use `CorrectedTrain`.
    /// - Parameters:
    ///   - ahead: how long that is after BART said it, in seconds.
    ///   - station: such as "ROCK".
    public func seconds(ahead: Int, line: String? = nil, station: String? = nil) -> Int {
        let usual = usual(ahead: ahead, line: line)
        guard ahead > Self.middles[0], let line, let station, let own = stations?[Self.key(line: line, station: station)] else { return usual }
        let share = min(ahead - Self.middles[0], 300)
        return min(max(usual + min(max(own, -Self.mostByStation), Self.mostByStation) * share / 300, 0), Self.most)
    }
    private func usual(ahead: Int, line: String?) -> Int {
        let values = line.flatMap { lines[$0] } ?? all, middles = Self.middles
        guard values.count == middles.count, ahead > middles[0] else { return 0 }
        func value(_ index: Int) -> Int { index == 0 ? 0 : min(max(values[index], 0), Self.most) }
        guard let next = middles.firstIndex(where: { ahead < $0 }) else { return value(middles.count - 1) }
        let from = value(next - 1), to = value(next)
        return from + (to - from) * (ahead - middles[next - 1]) / (middles[next] - middles[next - 1])
    }
}

/// What to add for the trains that are running, by how each of them is doing right now. Only the server knows that. For anything that isn't
/// in here, `PredictionCorrection` counts.
public struct LiveCorrections: Codable, Equatable, Sendable {
    /// How long they can be used, in seconds.
    public static let lasts = 180
    /// When BART made the predictions they are for, as a Unix time.
    public var time: Int
    /// By trip, such as "1965520", and then by station.
    public var trains: [String: [String: Int]]
    /// What to add on top of that by the phones on a train, by trip. Nil from an older server, or when this kind of app doesn't use it.
    public var rides: [String: RideShift]?
    public init(time: Int, trains: [String: [String: Int]], rides: [String: RideShift]? = nil) { (self.time, self.trains, self.rides) = (time, trains, rides) }
}

extension PredictionCorrection {
    /// What a train's own number comes to. Nothing under 2 minutes, and from there little by little.
    public static func own(_ seconds: Int, ahead: Int) -> Int { min(max(seconds, 0), mostForTrain, max(ahead - middles[0], 0)) }
}

/// Corrects the times of one train, from stop to stop. Stations can have different numbers, and this keeps the train from getting
/// to one before it has left the last.
public struct CorrectedTrain {
    private let correction: PredictionCorrection
    private let line: String?
    private let own: [String: Int]
    private let ride: [String: Int]
    /// The latest time so far, as BART gave it and as it's shown.
    private var last: (given: Int, shown: Int)?

    /// - Parameters:
    ///   - own: its numbers from `LiveCorrections`, by station.
    ///   - ride: what the phones on it say, on top of that. Can be less than 0, and also counts right before the train is there.
    public init(_ correction: PredictionCorrection, line: String?, own: [String: Int]? = nil, ride: RideShift? = nil) {
        (self.correction, self.line, self.own, self.ride) = (correction, line, own ?? [:], ride?.stops ?? [:])
    }

    /// What to add to the next time, in seconds. Never over `PredictionCorrection.mostForTrain`, without `ride`.
    /// - Parameter ahead: how long that time is after BART said it, in seconds.
    public mutating func seconds(ahead: Int, station: String?) -> Int {
        var added = station.flatMap { own[$0] }.map { PredictionCorrection.own($0, ahead: ahead) } ?? correction.seconds(ahead: ahead, line: line, station: station)
        if let shift = station.flatMap({ ride[$0] }) { added = max(added + shift, min(-ahead, 0)) }
        // Times that BART itself has out of order stay that way
        if let last, ahead >= last.given { added = min(max(added, last.shown - ahead), max(added, PredictionCorrection.mostForTrain)) }
        if ahead >= last?.given ?? .min { last = (ahead, ahead + added) }
        return added
    }
}
