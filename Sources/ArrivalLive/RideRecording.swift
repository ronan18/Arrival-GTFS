import Foundation

/// Something that whoever recorded a ride saw happen.
public struct RideMark: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// The doors opened at `station`.
        case opened
        /// The train started to move.
        case moved
        /// It stopped between two stations.
        case halted
        /// Something before this is wrong, such as after not paying attention. Then the ride doesn't count.
        case unsure
        /// The mark before this was a mistake.
        case undo
    }
    public let kind: Kind
    public let station: String?
    public init(_ kind: Kind, station: String? = nil) { (self.kind, self.station) = (kind, station) }
}

/// Everything the app got to go by during a ride, and what really happened, to run it again later. One JSON object for each line, so that a ride
/// is still good when the app stops in the middle of one.
///
/// It says where someone was. The app only makes these in builds from Xcode, keeps them on the phone, and never sends them anywhere.
public struct RideRecording: Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        /// When the app got it, as a Unix time.
        public var time: Int
        /// The train that someone is on or waits for from now on, and what `RideEstimator` starts with.
        public var leg: LiveTripPlan.Leg?
        public var usual: [String: Int]?
        public var spot: LiveSpot?
        /// What the phone measured in the second before, from `MotionSecond.pack`.
        public var samples: Data?
        /// The same summed up, where there is nothing else.
        public var motion: MotionSecond?
        /// In hPa.
        public var pressure: Double?
        /// What BART says about the train.
        public var train: LiveTrain?
        public var mark: RideMark?
        /// Such as the kind of phone, or that the app was opened again.
        public var note: String?

        public init(time: Int, leg: LiveTripPlan.Leg? = nil, usual: [String: Int]? = nil, spot: LiveSpot? = nil, samples: Data? = nil, motion: MotionSecond? = nil,
                    pressure: Double? = nil, train: LiveTrain? = nil, mark: RideMark? = nil, note: String? = nil) {
            (self.time, self.leg, self.usual, self.spot, self.samples, self.motion) = (time, leg, usual, spot, samples, motion)
            (self.pressure, self.train, self.mark, self.note) = (pressure, train, mark, note)
        }
        public var second: MotionSecond? { samples.flatMap { MotionSecond(time: time, samples: MotionSecond.unpack($0)) } ?? motion }
        /// Ends with a new line.
        public func encoded() -> Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(self)).map { $0 + Data("\n".utf8) }
        }
    }
    public var lines: [Line]

    public init(lines: [Line]) { self.lines = lines }
    /// Leaves out marks that were undone, and lines that can't be read, such as the last one when the app was stopped.
    public init(_ data: Data) {
        let decoder = JSONDecoder()
        lines = []
        for part in data.split(separator: UInt8(ascii: "\n")) {
            guard let line = try? decoder.decode(Line.self, from: part) else { continue }
            if line.mark?.kind == .undo {
                if let last = lines.lastIndex(where: { $0.mark != nil }) { lines.remove(at: last) }
            } else {
                lines.append(line)
            }
        }
    }
    public var data: Data { lines.reduce(into: Data()) { $0 += $1.encoded() ?? Data() } }

    /// Takes over what someone else marked on the same train. Holding a phone to do that changes how it moves, so it's better when one person marks
    /// and another only has their phone with them.
    public func marked(by other: RideRecording) -> RideRecording {
        guard let start = lines.first?.time, let end = lines.last?.time else { return self }
        let marks = other.lines.filter { $0.mark != nil && (start...end).contains($0.time) }.map { Line(time: $0.time, mark: $0.mark) }
        let own = lines.map { line in var line = line; line.mark = nil; return line }
        return RideRecording(lines: (own + marks).enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element))
    }

    /// When the train really was at each stop of a leg, by what was marked. Nil for stops that weren't.
    public func visits(of leg: LiveTripPlan.Leg) -> [(arrives: Int?, departs: Int?)] {
        var found = leg.stops.map { _ in (arrives: Int?.none, departs: Int?.none) }, at: Int?
        for line in lines {
            guard let mark = line.mark else { continue }
            switch mark.kind {
            case .opened:
                at = leg.stops.firstIndex { $0.station == mark.station }
                if let at, found[at].arrives == nil { found[at].arrives = line.time }
            case .moved:
                if let at { found[at].departs = line.time }
                at = nil
            case .halted, .unsure, .undo:
                break
            }
        }
        return found
    }
    public var isUnsure: Bool { lines.contains { $0.mark?.kind == .unsure } }
}
