import Foundation
@testable import ArrivalLive

/// Everything that can go wrong on a made-up ride. Any of them can come together, which finds things that nobody thought of trying.
enum SimFault: String, CaseIterable {
    // Locations
    case tunnelsSilent, tunnelsStuck, tunnelsVague, jumps, drifts, noSpeed, delayed, dropouts, wrongWifi, repeats, startsLate, startsAtTheEnd, coarse
    // The network and BART
    case offline, flapping, oldFeed, feedStops
    // The train
    case held, waitsAtStation, late
    // The phone
    case restarts, noMotion, motionGaps, handled
}

/// A ride with any faults, always the same for the same number. Each fault has its own randomness, so leaving one out doesn't change the others.
struct SimRide {
    let number: Int, faults: Set<SimFault>, train: SimTrain, feed: SimFeed
    let recording: RideRecording
    var restarts: Int? { faults.contains(.restarts) ? 97 : nil }

    init(_ number: Int, _ faults: Set<SimFault>, usual: [String: Int], motion: Bool = false, trips: [SimTrip] = timetable) {
        func random(_ fault: SimFault) -> SimRandom { SimRandom(number &* 1009 &+ SimFault.allCases.firstIndex(of: fault)! &* 7919) }
        var pick = SimRandom(number)
        let trip = trips[pick.i(0, trips.count - 1)], first = pick.i(0, trip.stops.count - 2), last = pick.i(first + 1, trip.stops.count - 1)
        var lateness = random(.late), train = SimTrain(trip, first, last, &pick, late: faults.contains(.late) ? lateness.i(120, 1200) : pick.i(0, 60), holds: false)
        if faults.contains(.held) { var r = random(.held); train.stop(for: r.i(60, 600), on: r.i(0, train.runs.count - 1), share: r.u(0.1, 0.9)) }
        if faults.contains(.waitsAtStation) { var r = random(.waitsAtStation); train.wait(for: r.i(60, 400), at: r.i(0, train.runs.count - 1)) }
        let feed = SimFeed(train, &pick)
        (self.number, self.faults, self.train, self.feed) = (number, faults, train, feed)

        let start = train.departs[0] - 60, end = train.arrives.last!, stations = train.stations
        var lines = [RideRecording.Line(time: start, leg: train.leg, usual: usual)]
        func has(_ fault: SimFault) -> Bool { faults.contains(fault) }
        var gps = random(.drifts), jumps = random(.jumps), delays = random(.delayed), holes = random(.dropouts), wifi = random(.wrongWifi), late = random(.startsLate)
        var network = random(.flapping), vague = random(.tunnelsVague), coarse = random(.coarse), stops = random(.feedStops)
        let hole = holes.i(60, 240), wifiFrom = wifi.i(start, end), wifiTo = wifiFrom + wifi.i(20, 200), wifiPlace = BARTTracks.shared.places[stations[wifi.i(0, stations.count - 1)]]!
        let startsAt = has(.startsLate) ? late.i(train.departs[0], max(end - 60, train.departs[0])) : start, feedEnds = has(.feedStops) ? stops.i(start, end) : Int.max, gap = network.i(60, 300)
        var bias = (0.0, 0.0), wentIn: LivePlace?, before: LiveSpot?
        for time in start...end + 60 {
            let (index, along, speed) = train.along(Double(time)), place = train.place(Double(time))
            // BART first, as in the app
            if time % 15 == 0, !has(.offline) || time < train.departs[0], !has(.flapping) || time / gap % 3 == 0, time < feedEnds {
                lines.append(.init(time: time, train: feed.feed(has(.oldFeed) ? time - 90 : time)))
            }
            for (stop, arrives) in train.arrives.enumerated() {
                if time == arrives { lines.append(.init(time: time, mark: .init(.opened, station: stations[stop]))) }
                if time == train.departs[stop], stop < stations.count - 1 { lines.append(.init(time: time, mark: .init(.moved))) }
            }
            guard time >= startsAt else { continue }
            if has(.startsAtTheEnd), time < end - 90 { continue }
            var spot: LiveSpot? = LiveSpot(place: place, accuracy: 10, time: time, speed: speed)
            let isUnder = BARTTracks.isTunnel(from: stations[index], to: stations[index + 1]) && along > 120 && along < train.lengths[index] - 5 || along <= 120 && undergroundStations.contains(stations[index])
            if isUnder {
                wentIn = wentIn ?? place
                if has(.tunnelsVague) { spot = vague.p(0.1) ? LiveSpot(place: shiftPlace(BARTTracks.shared.places[stations[vague.p(0.8) ? index : index + 1]]!, vague.gauss() * 60, vague.gauss() * 60), accuracy: vague.u(70, 250), time: time) : nil }
                if has(.tunnelsStuck) { spot = LiveSpot(place: wentIn!, accuracy: 40, time: time, speed: 0) }
                if has(.tunnelsSilent) { spot = nil }
            } else { wentIn = nil }
            if has(.drifts), let one = spot {
                bias = (bias.0 * 0.95 + gps.gauss() * 10, bias.1 * 0.95 + gps.gauss() * 10)
                spot = LiveSpot(place: shiftPlace(one.place, bias.0, bias.1), accuracy: max(one.accuracy, 20), time: time, speed: one.speed.map { max(0, $0 + gps.gauss()) })
            }
            if has(.jumps), jumps.p(0.12), let one = spot { spot = LiveSpot(place: shiftPlace(one.place, jumps.gauss() * 500, jumps.gauss() * 500), accuracy: one.accuracy, time: time, speed: one.speed) }
            if has(.coarse), time / 60 % 2 == 0 { spot = time % 10 == 0 ? LiveSpot(place: shiftPlace(place, coarse.gauss() * 300, coarse.gauss() * 300), accuracy: coarse.u(300, 1500), time: time) : nil }
            if has(.wrongWifi), (wifiFrom..<wifiTo).contains(time) { spot = LiveSpot(place: shiftPlace(wifiPlace, wifi.gauss() * 15, wifi.gauss() * 15), accuracy: 40, time: time, speed: 0) }
            if has(.dropouts), time / hole % 3 == 1 { spot = nil }
            if has(.noSpeed), let one = spot { spot = LiveSpot(place: one.place, accuracy: one.accuracy, time: one.time) }
            if has(.delayed), let one = spot { spot = LiveSpot(place: one.place, accuracy: one.accuracy, time: time - delays.i(0, 14), speed: one.speed) }
            if let spot { lines.append(.init(time: time, spot: spot)) }
            if has(.repeats), let before { lines.append(.init(time: time, spot: before)) }
            before = spot ?? before
        }
        if motion, !has(.noMotion) { lines = Self.merge(lines, Self.motion(of: train, from: start, to: end + 60, faults: faults, random: random(.handled))) }
        recording = RideRecording(lines: lines)
    }
    private static func merge(_ a: [RideRecording.Line], _ b: [RideRecording.Line]) -> [RideRecording.Line] {
        (a + b).enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }
    /// How a phone would move. How hard trains push is known. How much they shake and curve is a guess.
    private static func motion(of train: SimTrain, from start: Int, to end: Int, faults: Set<SimFault>, random: SimRandom) -> [RideRecording.Line] {
        var r = random, angle = r.u(0, 2 * .pi), curve = 0.0, busyUntil = 0, isWalking = false
        let shaky = exp(r.u(-0.7, 0.7)), hole = r.i(40, 150)
        return (start...end).compactMap { time in
            let speed = train.along(Double(time)).speed
            let push = train.along(Double(time) + 1).speed - train.along(Double(time) - 1).speed
            angle += r.gauss() * 0.01
            curve = curve * 0.93 + r.gauss() * 0.12
            if faults.contains(.handled), time >= busyUntil, r.p(0.03) { (busyUntil, isWalking) = (time + r.i(5, 60), r.p(0.3)) }
            let side = speed > 5 ? min(max(curve, -0.7), 0.7) : 0, isBusy = time < busyUntil
            var x = push / 2 + r.gauss() * 0.04, y = side + r.gauss() * 0.04
            var shake = (0.03 + 0.012 * min(speed, 30)) * shaky * exp(r.gauss() * 0.3)
            if isBusy { (x, y, shake) = (x + r.gauss() * 0.15, y + r.gauss() * 0.15, shake + (isWalking ? r.u(1.5, 3) : r.u(0.1, 0.8))) }
            if faults.contains(.motionGaps), time / hole % 4 == 1 { return nil }
            return .init(time: time, motion: MotionSecond(time: time, x: x * cos(angle) - y * sin(angle), y: x * sin(angle) + y * cos(angle), shake: shake))
        }
    }
}
extension SimTrain {
    mutating func stop(for time: Int, on stretch: Int, share: Double) {
        hold = SimHold(stretch: stretch, time: time, share: share)
        shift(by: time, after: stretch)
    }
    mutating func wait(for time: Int, at stop: Int) {
        departs[stop] += time
        shift(by: time, after: stop)
    }
    private mutating func shift(by time: Int, after stop: Int) {
        for index in arrives.indices where index > stop { arrives[index] += time; departs[index] += time }
    }
}
