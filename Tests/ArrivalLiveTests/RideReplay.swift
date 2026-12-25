import Foundation
@testable import ArrivalLive

/// Runs a recorded ride again, with the same steps as `ActiveTrip` in the app: every location when it came in, and everything else every 5 seconds.
/// Made-up rides are turned into recordings first, so that both go through the same.
struct RideReplay {
    struct Look {
        let now: Int
        /// When it's at each stop, without and with the phone's location.
        let base: [LiveTripPlan.Visit], own: [LiveTripPlan.Visit]
        let status: LiveTripStatus, baseStatus: LiveTripStatus
        let guess: MotionTracker.Guess?
        /// How long ago anything was heard about the train.
        let age: Int
        /// The next stop, or where the train stands.
        var next: Int { (own.lastIndex { $0.hasLeft } ?? -1) + 1 }
        var baseNext: Int { (base.lastIndex { $0.hasLeft } ?? -1) + 1 }
    }
    let leg: LiveTripPlan.Leg
    private(set) var looks: [Look] = []
    /// When the train really was at each stop.
    var truth: [(arrives: Int?, departs: Int?)] = []
    /// What went wrong that never should.
    private(set) var problems: [String] = []

    /// One for each train in the recording.
    /// - Parameters:
    ///   - isOnline: whether there was a network. Without one, what BART said isn't used.
    ///   - restarts: closes the app and opens it again every so many seconds.
    static func run(_ recording: RideRecording, isOnline: (Int) -> Bool = { _ in true }, restarts: Int? = nil, followsMotion: Bool = false) -> [RideReplay] {
        var found: [RideReplay] = [], index = 0
        let lines = recording.lines
        guard let start = lines.first?.time, let end = lines.last?.time else { return [] }
        var replay: RideReplay?, plan: LiveTripPlan!, estimator: RideEstimator!, tracker: MotionTracker?
        var latest: LiveTrain?, train: LiveTrain?, bare: LiveTrain?, isOver = false
        func finish() {
            guard var one = replay else { return }
            one.truth = recording.visits(of: one.leg)
            found.append(one)
            replay = nil
        }
        for now in start...end + 900 {
            while index < lines.count, lines[index].time <= now {
                let line = lines[index]
                index += 1
                if let leg = line.leg {
                    if replay == nil || !estimator.isFor(leg) {
                        finish()
                        (replay, estimator) = (RideReplay(leg: leg), RideEstimator(leg: leg, usual: line.usual ?? [:]))
                        tracker = followsMotion ? MotionTracker(leg: leg, usual: line.usual ?? [:]) : nil
                        (latest, train, bare, isOver) = (nil, nil, nil, false)
                    }
                    plan = LiveTripPlan(legs: [leg])
                }
                if let newer = line.train, isOnline(now) { latest = newer }
                if let spot = line.spot, plan?.legs[0].isBoarded == true { estimator.add(spot, at: now) }
                if let second = line.second { tracker?.add(second) }
            }
            guard replay != nil, now % 5 == 0 else { continue }
            if let restarts, now % restarts < 5 {
                let again = try? JSONDecoder().decode(RideEstimator.self, from: JSONEncoder().encode(estimator))
                if again != estimator { replay!.problems.append("changed by saving it") }
                estimator = again ?? estimator
            }
            // The app keeps what it knows, and adds what's new
            func merge(_ known: LiveTrain?) -> LiveTrain? { latest == known ? known : plan.updating([known], with: [latest])[0] }
            let merged = merge(train), plain = merge(bare)
            let shown = plan.legs[0].isBoarded == true ? estimator.applied(to: merged, at: now)?.train ?? merged : merged
            train = plan.remembering([merged], shown: [shown], at: now)[0]
            bare = plan.remembering([plain], at: now)[0]
            if var one = tracker {
                one.follow(estimator)
                one.update(to: now)
                tracker = one
            }
            let look = Look(now: now, base: plan.visits(leg: 0, train: plain, at: now), own: plan.visits(leg: 0, train: shown, at: now),
                            status: plan.status(trains: [shown], at: now), baseStatus: plan.status(trains: [plain], at: now), guess: tracker?.guess, age: now - max(shown?.asOf ?? start, shown?.seen ?? start))
            if zip(look.own, look.own.dropFirst()).contains(where: { $0.arrives > $0.departs || $0.departs > $1.arrives }) { replay!.problems.append("stops out of order at \(now)") }
            if !isOver { replay!.looks.append(look) }
            isOver = look.status.phase == .arrived && look.baseStatus.phase == .arrived
            if isOver, index == lines.count { break }
        }
        if !isOver { replay?.problems.append("never over") }
        finish()
        return found
    }

    // MARK: How good it was

    /// Every 15 seconds, for every stop that the train still had to get to.
    var benchmarks: (base: ETABenchmark, own: ETABenchmark) {
        var base = ETABenchmark(), own = ETABenchmark()
        for look in looks where look.now % 15 == 0 {
            for (stop, visit) in truth.enumerated().dropFirst() {
                guard let came = visit.arrives, came > look.now else { continue }
                base.add(said: look.base[stop].arrives, came: came, at: look.now)
                own.add(said: look.own[stop].arrives, came: came, at: look.now)
            }
        }
        return (base, own)
    }
    /// When the train got to the last stop.
    var end: Int? { truth.last?.arrives }
    /// How long after that it said to get off, and that the trip is over. Less than 0 is before.
    var alert: Int? { end.flatMap { end in looks.first { $0.status.isArriving == true || $0.status.phase == .arrived }.map { $0.now - end } } }
    var baseAlert: Int? { end.flatMap { end in looks.first { $0.baseStatus.isArriving == true || $0.baseStatus.phase == .arrived }.map { $0.now - end } } }
    var over: Int? { end.flatMap { end in looks.first { $0.status.phase == .arrived }.map { $0.now - end } } }
    var baseOver: Int? { end.flatMap { end in looks.first { $0.baseStatus.phase == .arrived }.map { $0.now - end } } }
    /// Where the train really was: the next stop, or the one it stands at. Nil while it's just getting there or leaving, or when nobody marked it.
    func really(at now: Int) -> (stop: Int, isTunnel: Bool)? {
        for (index, visit) in truth.enumerated() {
            guard let arrives = visit.arrives else { continue }
            if now >= arrives - 10, now < arrives + 10 { return nil }
            let isTunnel = index > 0 && BARTTracks.isTunnel(from: leg.stops[index - 1].station, to: leg.stops[index].station)
            if now < arrives { return index == 0 || truth[index - 1].departs.map { now > $0 + 10 } == true ? (index, isTunnel) : nil }
            guard let departs = visit.departs else { return nil }
            if now < departs - 5 { return (index, isTunnel) }
            if now <= departs + 10 { return nil }
        }
        return nil
    }
    /// When it went back to a stop that the train had really left, and that it had already passed. Going back is right when the clock alone had said
    /// that the train left, and the location knows better.
    var wentBack: Int? {
        var passed = 0, passedBase = 0
        for look in looks {
            let really = (truth.lastIndex { $0.departs.map { $0 <= look.now - 20 } ?? false } ?? -1) + 1
            if look.next < passed, look.baseNext >= passedBase, look.next < really { return look.now }
            (passed, passedBase) = (max(passed, look.next), max(passedBase, look.baseNext))
        }
        return nil
    }
    /// How often the next stop was right in tunnels, by the times shown and by how the phone moved.
    var stops: (looks: Int, shown: Int, moved: Int, within: Int) {
        var found = (looks: 0, shown: 0, moved: 0, within: 0)
        for look in looks {
            guard let really = really(at: look.now), really.isTunnel, let guess = look.guess else { continue }
            found.looks += 1
            if look.next == really.stop { found.shown += 1 }
            if guess.stop == really.stop { found.moved += 1 }
            if guess.stops.contains(really.stop) { found.within += 1 }
        }
        return found
    }
}
