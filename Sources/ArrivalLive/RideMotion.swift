import Foundation

/// How a phone moved during a second, without which way is north. In m/s², and without gravity.
public struct MotionSecond: Codable, Equatable, Sendable {
    /// A Unix time.
    public let time: Int
    /// The average along the ground, in two directions that stay the same for a while. A train that speeds up or brakes pushes one way for many
    /// seconds. Steps and hands go back and forth, so they're close to nothing here.
    public let x: Double, y: Double
    /// How much it shook around that.
    public let shake: Double

    public init(time: Int, x: Double, y: Double, shake: Double) { (self.time, self.x, self.y, self.shake) = (time, x, y, shake) }

    /// How many times a second to measure.
    public static let rate = 25
    /// - Parameter samples: x, y and up, one after the other.
    public init?(time: Int, samples: [SIMD3<Double>]) {
        // The phone was busy, or only just started
        guard samples.count >= Self.rate / 3 else { return nil }
        let mean = samples.reduce(.zero, +) / Double(samples.count)
        let shake = (samples.reduce(0.0) { sum, one in let off = one - mean; return sum + (off * off).sum() } / Double(samples.count)).squareRoot()
        self.init(time: time, x: mean.x, y: mean.y, shake: shake)
    }
    /// Two bytes for each number, in mm/s². A second takes 150 bytes.
    public static func pack(_ samples: [SIMD3<Double>]) -> Data {
        var data = Data(capacity: samples.count * 6)
        for sample in samples {
            for value in [sample.x, sample.y, sample.z] {
                let bits = UInt16(bitPattern: Int16(max(-32_000, min(32_000, (value * 1000).rounded()))))
                data.append(UInt8(bits & 0xFF))
                data.append(UInt8(bits >> 8))
            }
        }
        return data
    }
    public static func unpack(_ data: Data) -> [SIMD3<Double>] {
        let bytes = [UInt8](data)
        func value(_ index: Int) -> Double { Double(Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8)) / 1000 }
        return stride(from: 0, to: bytes.count - bytes.count % 6, by: 6).map { SIMD3(value($0), value($0 + 2), value($0 + 4)) }
    }
}

/// Follows a train through a tunnel by how the phone in it moves: it counts stations, and tells them from stops in the tunnel by how long the
/// train was on its way.
///
/// It keeps how likely every place along the way is, and moves all of them along every few seconds. So it can also say how sure it is, and makes up
/// for something it got wrong when more of the ride fits another place better. The idea is from "Cooperative Transit Tracking using Smart-phones"
/// (Thiagarajan and others, 2010) and SubwayPS (Stockx and others, 2014).
///
/// **Nothing shown to anyone goes by this yet.** What it expects of a train's movements is a guess until there are recordings (`RideRecording`) to
/// compare it with.
public struct MotionTracker: Sendable {
    public struct Guess: Equatable, Sendable {
        /// The stop where the train stands, or gets to next.
        public let stop: Int
        public let isStanding: Bool
        /// How likely that `stop` is right, from 0 to 1.
        public let chance: Double
        /// The first and last stop that are still likely.
        public let stops: ClosedRange<Int>
    }
    /// How many seconds go by between looks.
    static let step = 5
    /// How many of the `step`s the doors are at least open for.
    private static let dwell = 3
    private struct Stretch {
        /// How hard the train speeds up or brakes in each step, in m/s².
        let push: [Double]
        let along: [Double]
    }
    private struct Place { var moving: [Double], held: [Double] }

    public let leg: LiveTripPlan.Leg
    private let stretches: [Stretch]
    /// How likely it is to be on the way from each stop, and to stand at it.
    private var ways: [Place]
    private var stands: [[Double]]
    private var seconds: [MotionSecond] = []
    /// When it was last brought up to date. Nil until there's a place to start from.
    private var time: Int?
    private var fixed: Int?

    /// Nil when there isn't a track for all of it.
    public init?(leg: LiveTripPlan.Leg, usual: [String: Int] = [:]) {
        var stretches: [Stretch] = []
        for (from, to) in zip(leg.stops, leg.stops.dropFirst()) {
            guard let length = BARTTracks.shared.stretch(from: from.station, to: to.station)?.length else { return nil }
            let run = max(Double(usual["\(from.station)-\(to.station)"] ?? to.arrives - from.departs), length / 36 + 20, 30)
            let count = max(Int((run / Double(Self.step)).rounded()), 4)
            func place(_ step: Double) -> Double { TrainMotion.share(after: step * run / Double(count), of: run, length: length) * length }
            let long = run / Double(count)
            stretches.append(Stretch(push: (0..<count).map { step in
                let (a, b, c) = (place(Double(step)), place(Double(step) + 0.5), place(Double(step) + 1))
                return abs((c - b) - (b - a)) / (long * long / 4)
            }, along: (0..<count).map { place(Double($0) + 0.5) }))
        }
        guard !stretches.isEmpty else { return nil }
        self.leg = leg
        self.stretches = stretches
        ways = stretches.map { Place(moving: Array(repeating: 0, count: $0.push.count), held: Array(repeating: 0, count: $0.push.count)) }
        stands = leg.stops.map { _ in Array(repeating: 0, count: Self.dwell) }
    }

    // MARK: What it goes by

    public mutating func add(_ second: MotionSecond) {
        guard second.time > seconds.last?.time ?? 0 else { return }
        seconds.append(second)
        if seconds.count > 60 { seconds.removeFirst(seconds.count - 60) }
    }
    /// Starts over from where a good location says that the train is.
    mutating func set(stretch: Int, along: Double, standing: Int?, at time: Int) {
        guard time > fixed ?? 0, stretches.indices.contains(stretch) else { return }
        clear()
        if let standing {
            stands[standing][Self.dwell - 1] = 1
        } else {
            let step = stretches[stretch].along.lastIndex { $0 <= along } ?? 0
            // Not quite sure
            for (off, share) in [(-1, 0.2), (0, 0.6), (1, 0.2)] { ways[stretch].moving[min(max(step + off, 0), stretches[stretch].push.count - 1)] += share }
        }
        (self.time, fixed) = (time, time)
    }
    /// The same from what already follows the train. Vague locations aren't used, because those are often from the station before.
    public mutating func follow(_ estimator: RideEstimator) {
        guard let place = estimator.lastGoodPlace else { return }
        set(stretch: place.stretch, along: place.along, standing: place.standing, at: place.time)
    }
    private mutating func clear() {
        for index in ways.indices { ways[index] = Place(moving: ways[index].moving.map { _ in 0 }, held: ways[index].held.map { _ in 0 }) }
        for index in stands.indices { stands[index] = stands[index].map { _ in 0 } }
    }

    // MARK: Where that is

    private struct Look { let push: Double, shake: Double }
    private func look(from start: Int, to end: Int) -> Look? {
        let some = seconds.filter { $0.time > start && $0.time <= end }
        guard some.count * 2 >= end - start else { return nil }
        let count = Double(some.count), x = some.reduce(0) { $0 + $1.x } / count, y = some.reduce(0) { $0 + $1.y } / count
        return Look(push: (x * x + y * y).squareRoot(), shake: some.map(\.shake).sorted()[some.count / 2])
    }
    /// How well a look fits a train that stands still, or one that speeds up or brakes this hard.
    private static func fit(_ look: Look?, push: Double?) -> Double {
        // Nothing to go by. Then it goes at the usual speed
        guard let look else { return 1 }
        func bell(_ off: Double, _ wide: Double) -> Double { exp(-off * off / (2 * wide * wide)) }
        // Curves push too
        let pushed = push.map { 0.1 + 0.9 * bell(look.push - $0, look.push > $0 ? 0.35 : 0.25) } ?? 0.05 + 0.95 * bell(look.push, 0.15)
        // Someone who walks or uses their phone shakes it more than any train
        guard look.shake < 1.2 else { return pushed }
        let quiet = 1 / (1 + pow(look.shake / 0.12, 4))
        return pushed * (push == nil ? 0.25 + 0.75 * quiet : 1 - 0.9 * quiet)
    }
    public mutating func update(to now: Int) {
        guard var time else { return }
        while time + Self.step <= now {
            advance(look(from: time, to: time + Self.step))
            time += Self.step
        }
        self.time = time
    }
    private mutating func advance(_ look: Look?) {
        var ways = ways.map { Place(moving: $0.moving.map { _ in 0 }, held: $0.held.map { _ in 0 }) }, stands = stands.map { $0.map { _ in 0.0 } }
        for (index, stretch) in stretches.enumerated() {
            let count = stretch.push.count
            for step in 0..<count {
                let moving = self.ways[index].moving[step], held = self.ways[index].held[step]
                if moving > 0 {
                    // Trains stop between stations now and then, mostly not right after they left
                    let stops = step > 0 && step < count - 1 ? 0.004 : 0
                    ways[index].held[step] += moving * stops
                    for (more, share) in [(0, 0.12), (1, 0.76), (2, 0.12)] {
                        let to = step + more, part = moving * (1 - stops) * share
                        if to < count { ways[index].moving[to] += part } else { stands[index + 1][0] += part }
                    }
                }
                if held > 0 {
                    ways[index].held[step] += held * 0.93
                    ways[index].moving[step] += held * 0.07
                }
            }
        }
        for index in stands.indices {
            for (step, chance) in self.stands[index].enumerated() where chance > 0 {
                let isLast = step == Self.dwell - 1
                if isLast, index < ways.count {
                    ways[index].moving[0] += chance * 0.25
                    stands[index][step] += chance * 0.75
                } else {
                    stands[index][isLast ? step : step + 1] += chance
                }
            }
        }
        // Looks right after each other say much of the same, so each counts a little less
        let still = pow(Self.fit(look, push: nil), 0.8)
        var all = 0.0
        for (index, stretch) in stretches.enumerated() {
            for step in stretch.push.indices {
                ways[index].moving[step] *= pow(Self.fit(look, push: stretch.push[step]), 0.8)
                ways[index].held[step] *= still
                all += ways[index].moving[step] + ways[index].held[step]
            }
        }
        for index in stands.indices {
            // At the last stop people get off, so anything goes
            for step in stands[index].indices { stands[index][step] *= index == stands.count - 1 ? max(still, 0.3) : still }
            all += stands[index].reduce(0, +)
        }
        guard all > 0 else { return }
        self.ways = ways.map { Place(moving: $0.moving.map { $0 / all }, held: $0.held.map { $0 / all }) }
        self.stands = stands.map { $0.map { $0 / all } }
    }

    /// Nil until there was a good location to start from.
    public var guess: Guess? {
        guard time != nil else { return nil }
        let standing = stands.map { $0.reduce(0, +) }
        let coming = [0] + ways.map { $0.moving.reduce(0, +) + $0.held.reduce(0, +) }
        let each = zip(standing, coming).map(+)
        // Rather too late than too soon: getting off a stop early is worse than being told a moment later
        var sum = 0.0
        let stop = each.firstIndex { sum += $0; return sum >= 0.45 } ?? each.count - 1
        sum = 0
        let first = each.firstIndex { sum += $0; return sum >= 0.05 } ?? stop
        sum = 0
        let last = each.lastIndex { sum += $0; return sum >= 0.05 } ?? stop
        return Guess(stop: stop, isStanding: standing[stop] > coming[stop], chance: each[stop], stops: min(first, stop)...max(last, stop))
    }
}
