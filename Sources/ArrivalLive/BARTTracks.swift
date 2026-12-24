import Foundation

/// Where BART's tracks are, to know how far along a train is.
public struct BARTTracks: Sendable {
    /// The track from one station to the next.
    public struct Stretch: Sendable {
        public let from: String
        public let to: String
        /// In meters.
        public let length: Double
        private let origin: LivePlace
        /// In meters from `origin`, and how far along each one is.
        private let points: [(x: Double, y: Double, along: Double)]

        init(from: String, to: String, path: [LivePlace]) {
            (self.from, self.to, origin) = (from, to, path[0])
            var points: [(x: Double, y: Double, along: Double)] = []
            for place in path {
                let (x, y) = place.offset(from: path[0])
                points.append((x, y, points.last.map { $0.along + hypot(x - $0.x, y - $0.y) } ?? 0))
            }
            self.points = points
            length = points.last!.along
        }
        /// The closest point of the track: how far along it is, and how far away, in meters.
        public func locate(_ place: LivePlace) -> (along: Double, off: Double) {
            let (x, y) = place.offset(from: origin)
            var best = (along: 0.0, off: Double.infinity)
            for (a, b) in zip(points, points.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y, square = dx * dx + dy * dy
                let share = square == 0 ? 0 : min(max(((x - a.x) * dx + (y - a.y) * dy) / square, 0), 1)
                let off = hypot(x - a.x - share * dx, y - a.y - share * dy)
                if off < best.off { best = (a.along + (b.along - a.along) * share, off) }
            }
            return best
        }
    }
    private var stretches: [String: Stretch] = [:]
    /// Where the stations are.
    public private(set) var places: [String: LivePlace] = [:]

    public static let shared = BARTTracks()
    private init() {
        struct Map: Decodable {
            struct Track: Decodable { let from: String, to: String, path: [[Double]] }
            struct Station: Decodable { let at: [Double] }
            let tracks: [Track]
            let stations: [String: Station]
        }
        guard let map = try? JSONDecoder().decode(Map.self, from: Data(Self.json.utf8)) else { return }
        places = map.stations.mapValues { LivePlace(latitude: $0.at[0], longitude: $0.at[1]) }
        for track in map.tracks where track.path.count > 1 {
            let path = track.path.map { LivePlace(latitude: $0[0], longitude: $0[1]) }
            stretches["\(track.from)-\(track.to)"] = Stretch(from: track.from, to: track.to, path: path)
            stretches["\(track.to)-\(track.from)"] = Stretch(from: track.to, to: track.from, path: path.reversed())
        }
    }
    /// Nil when the stations aren't next to each other.
    public func stretch(from: String, to: String) -> Stretch? { stretches["\(from)-\(to)"] }
}

/// How a train moves between two stations: it speeds up, keeps its speed and brakes.
public enum TrainMotion {
    /// How quickly BART's trains speed up and brake, in m/s².
    static let push = 1.0

    /// How much of the way it has done, from 0 to 1.
    /// - Parameters:
    ///   - time: since it left, in seconds.
    ///   - total: how long it takes.
    ///   - length: how far it is, in meters.
    public static func share(after time: Double, of total: Double, length: Double) -> Double {
        guard total > 0, time < total else { return 1 }
        guard time > 0 else { return 0 }
        // The time it needs for getting to the speed that makes it arrive just then. Half of all when that's not possible
        let rest = total * total - 4 * length / push
        let ramp = max(rest > 0 ? (total - rest.squareRoot()) / 2 : total / 2, 0.001)
        let speed = 1 / (total - ramp)
        if time < ramp { return speed * time * time / (2 * ramp) }
        if time > total - ramp { return 1 - speed * (total - time) * (total - time) / (2 * ramp) }
        return speed * (time - ramp / 2)
    }
}

/// Keeps trains on a map from jumping when their times change: they catch up little by little, and never go back.
public struct TrainGlide: Sendable {
    private struct Shown {
        var train: SystemNow.Position
        var share: Double
        var time: Double
    }
    private var shown: [String: Shown] = [:]
    /// How long getting to the right place takes, in seconds.
    private static let pace = 12.0
    /// The same for getting to a station that a train has already left.
    private static let hurry = 4.0
    public init() {}

    /// Where to show a train: on its way from and to these stations, and how much of that it has done.
    /// - Parameter length: how far it is between two stations, in meters.
    public mutating func show(_ train: SystemNow.Position, at time: Double, length: (SystemNow.Position) -> Double) -> (train: SystemNow.Position, share: Double) {
        let target = train.progress(at: time, length: length(train))
        guard var last = shown[train.id], (0..<30).contains(time - last.time) else {
            shown[train.id] = Shown(train: train, share: target, time: time)
            return (train, target)
        }
        let passed = time - last.time
        if last.train.from == train.from, last.train.to == train.to {
            // How far off it was by the newest times gets less and less
            let off = last.share - train.progress(at: last.time, length: length(train))
            last.share = min(max(target + off * exp(-passed / Self.pace), last.share), 1)
            last.train = train
        } else if last.train.to == train.from {
            // First to the station it has already left
            last.share += passed / Self.hurry
            if last.train.from == nil || last.share >= 1 { (last.train, last.share) = (train, 0) }
        } else {
            (last.train, last.share) = (train, target)
        }
        last.time = time
        shown[train.id] = last
        return (last.train, last.share)
    }
}
