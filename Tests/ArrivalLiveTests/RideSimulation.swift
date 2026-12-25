import Foundation
@testable import ArrivalLive

// Rides made up from the real timetable and tracks, for `RideSimulationTests`: trains that run late or stand still, a phone whose locations are
// wrong in the ways that happen on BART, and BART's predictions, which can be old or miss that a train is held.

struct SimRandom: RandomNumberGenerator {
    var s: UInt64
    init(_ seed: Int) { s = UInt64(truncatingIfNeeded: seed) &* 0x9E3779B97F4A7C15 &+ 0x1234567 }
    mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
    mutating func u(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &self) }
    mutating func i(_ a: Int, _ b: Int) -> Int { Int.random(in: a...b, using: &self) }
    mutating func p(_ x: Double) -> Bool { u(0, 1) < x }
    mutating func gauss() -> Double { (-2 * log(max(u(0, 1), 1e-12))).squareRoot() * cos(2 * .pi * u(0, 1)) }
}

struct SimTrip { let trip: String, stops: [(station: String, arr: Int, dep: Int)] }

/// The timetable with the most trains in it that runs for months, from the one that comes with the app. Others are for a few days of construction.
let timetable: [SimTrip] = {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/ArrivalGTFS/db/gtfs").standardizedFileURL
    func rows(_ name: String) -> [[Substring]] {
        let text = (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).dropFirst().map { line in
            // Only names have commas in them, and those aren't used
            line.contains("\"") ? line.replacingOccurrences(of: ", ", with: " ").replacingOccurrences(of: "\"", with: "").split(separator: ",", omittingEmptySubsequences: false).map { Substring(String($0)) }
                : line.split(separator: ",", omittingEmptySubsequences: false)
        }
    }
    var place: [Substring: String] = [:], services: [Substring: Set<Substring>] = [:], stops: [Substring: [(Int, String, Int, Int)]] = [:]
    for row in rows("stops.txt") where row.count > 9 && !row[9].isEmpty { place[row[0]] = String(row[9]) }
    for row in rows("trips.txt") { services[row[1], default: []].insert(row[2]) }
    let regular = Set(rows("calendar.txt").filter { Int($0[9])! - Int($0[8])! > 200 }.map { $0[0] })
    let trips = services.filter { regular.contains($0.key) }.sorted { $0.key < $1.key }.max { $0.value.count < $1.value.count }?.value ?? []
    func seconds(_ time: Substring) -> Int { time.split(separator: ":").reduce(0) { $0 * 60 + Int($1)! } }
    for row in rows("stop_times.txt") where trips.contains(row[0]) { if let station = place[row[3]] { stops[row[0], default: []].append((Int(row[4])!, station, seconds(row[1]), seconds(row[2]))) } }
    return stops.map { id, list in
        var merged: [(station: String, arr: Int, dep: Int)] = []
        // A train that turns around is in there twice
        for (_, station, arrives, departs) in list.sorted(by: { $0.0 < $1.0 }) { if merged.last?.station == station { merged[merged.count - 1].dep = departs } else { merged.append((station, arrives, departs)) } }
        return SimTrip(trip: String(id), stops: merged)
    }.filter { $0.stops.count >= 2 }.sorted { ($0.trip.count, $0.trip) < ($1.trip.count, $1.trip) }
}()

struct SimMap: Decodable { struct T: Decodable { let from: String, to: String, path: [[Double]] }; let tracks: [T] }
let trackMap: [String: [LivePlace]] = {
    let m = try! JSONDecoder().decode(SimMap.self, from: Data(BARTTracks.json.utf8)); var d: [String: [LivePlace]] = [:]
    for t in m.tracks { let p = t.path.map { LivePlace(latitude: $0[0], longitude: $0[1]) }; d["\(t.from)-\(t.to)"] = p; d["\(t.to)-\(t.from)"] = p.reversed() }
    return d
}()
func shiftPlace(_ p: LivePlace, _ x: Double, _ y: Double) -> LivePlace { LivePlace(latitude: p.latitude + y / 110_574, longitude: p.longitude + x / (111_320 * cos(p.latitude * .pi / 180))) }

struct SimHold { let stretch: Int, time: Int, share: Double }

/// What a train really does.
struct SimTrain {
    let stations: [String], leg: LiveTripPlan.Leg
    var arrives: [Int] = [], departs: [Int] = [], runs: [Double] = [], lengths: [Double] = [], paths: [[LivePlace]] = []
    var hold: SimHold?, stationHold = 0
    static let base = 1_800_000_000

    init(_ tt: SimTrip, _ a: Int, _ b: Int, _ r: inout SimRandom, late: Int? = nil, holds: Bool = true) {
        let part = Array(tt.stops[a...b])
        stations = part.map(\.station)
        let stops = part.enumerated().map { LiveTripPlan.Stop(station: $1.station, name: $1.station, sequence: a + $0, arrives: SimTrain.base + $1.arr, departs: SimTrain.base + $1.dep) }
        var leg = LiveTripPlan.Leg(trip: tt.trip, day: "20261223", destination: "", color: nil, stops: stops); leg.isBoarded = true
        self.leg = leg
        let k = r.u(0, 1)
        var t = stops[0].arrives + (late ?? (k < 0.6 ? r.i(0, 60) : k < 0.92 ? r.i(60, 300) : r.i(300, 1200)))
        if holds, r.p(0.2), b - a >= 1 { hold = SimHold(stretch: r.i(0, b - a - 1), time: r.i(60, 600), share: r.u(0.1, 0.9)) }
        let stand = holds && r.p(0.12) ? (r.i(0, b - a), r.i(60, 400)) : (-1, 0); stationHold = stand.1
        for i in part.indices {
            arrives.append(t); t = max(t + r.i(18, 40), stops[i].departs - 5) + (stand.0 == i ? stand.1 : 0); departs.append(t)
            guard i + 1 < part.count else { break }
            let track = BARTTracks.shared.stretch(from: stations[i], to: stations[i + 1])
            let length = track?.length ?? 1000, run = max(Double(stops[i + 1].arrives - stops[i].departs) * r.u(0.92, 1.12), length / 32 + 25)
            lengths.append(length); runs.append(run.rounded()); paths.append(trackMap["\(stations[i])-\(stations[i + 1])"]!)
            t += Int(run.rounded()) + (hold?.stretch == i ? hold!.time : 0)
        }
    }
    func along(_ time: Double) -> (stretch: Int, along: Double, speed: Double) {
        let i = min(departs.lastIndex { Double($0) <= time } ?? 0, runs.count - 1)
        func at(_ t: Double) -> Double {
            var after = t - Double(departs[i])
            if let hold, hold.stretch == i {
                let h = runs[i] * hold.share
                // two legs of its own, with braking before and after
                let first = lengths[i] * hold.share
                if after < h { return TrainMotion.share(after: after, of: h, length: first) * first }
                if after < h + Double(hold.time) { return first }
                after -= Double(hold.time)
                return first + TrainMotion.share(after: after - h, of: runs[i] - h, length: lengths[i] - first) * (lengths[i] - first)
            }
            return TrainMotion.share(after: after, of: runs[i], length: lengths[i]) * lengths[i]
        }
        return (i, at(time), max(0, at(time + 0.5) - at(time - 0.5)))
    }
    func place(_ time: Double) -> LivePlace {
        let (i, along, _) = along(time); return Self.point(paths[i], along)
    }
    static func point(_ path: [LivePlace], _ along: Double) -> LivePlace {
        var left = along
        for (a, b) in zip(path, path.dropFirst()) {
            let l = a.distance(to: b)
            if left <= l, l > 0 { return LivePlace(latitude: a.latitude + (b.latitude - a.latitude) * left / l, longitude: a.longitude + (b.longitude - a.longitude) * left / l) }
            left -= l
        }
        return path.last!
    }
}

/// What BART's feed says, including that it can miss that a train stands still, and never lists the last stop of the line.
struct SimFeed {
    let truth: SimTrain, creep: Bool, latency: Int, noise: Int
    init(_ t: SimTrain, _ r: inout SimRandom) { truth = t; creep = r.p(0.7); latency = r.i(8, 35); noise = r.i(0, 25) }
    func feed(_ now: Int) -> LiveTrain {
        let asOf = now - now % 20 - latency / 3, seen = asOf - latency / 2
        let left = truth.departs.lastIndex { $0 <= seen } ?? -1
        var train = LiveTrain(asOf: asOf), late = 0
        if left >= 0 { late = truth.departs[left] - truth.leg.stops[left].departs } else { late = max(0, truth.arrives[0] - truth.leg.stops[0].arrives) }
        for i in truth.leg.stops.indices where i > left {
            let s = truth.leg.stops[i]
            var a = max(s.arrives + late, i == left + 1 && truth.arrives[i] > seen ? (creep ? seen + 25 : 0) : 0)
            if i == left + 1, truth.arrives[i] <= seen { a = truth.arrives[i] }
            a += ((i * 7 + asOf / 60) % 3 - 1) * noise / 2
            let d = max(a + 20, s.departs + (a - s.arrives), i == left + 1 && truth.arrives[i] <= seen ? seen + 10 : 0)
            late = max(late, a - s.arrives)
            train.stops[s.station] = .init(arrives: a, departs: d, isLive: true)
        }
        return train
    }
}

enum SimGPS: String, CaseIterable {
    case none, perfect, real, tunnelStuck, tunnelStation, tunnelVagueStuck, sparse, dropouts, jumps, lying, coarse, noSpeed, delayed, wrongWifi, startsLate, restart
}
/// What the phone says about where it is.
struct SimPhone {
    let truth: SimTrain, mode: SimGPS
    var r: SimRandom
    var bias = (0.0, 0.0), last: LiveSpot?, away: ((Int) -> LivePlace?)?
    var wifi: (from: Int, to: Int, place: LivePlace)?, wentIn: LivePlace?
    let startAt: Int
    init(_ t: SimTrain, _ m: SimGPS, _ rng: inout SimRandom) {
        truth = t; mode = m; r = SimRandom(Int(rng.next() >> 2))
        let end = t.arrives.last!
        startAt = m == .startsLate ? rng.i(t.departs[0], max(end - 60, t.departs[0])) : 0
        if m == .wrongWifi { let f = rng.i(t.departs[0], end); wifi = (f, f + rng.i(20, 200), BARTTracks.shared.places[t.stations[rng.i(0, t.stations.count - 1)]]!) }
    }
    mutating func spots(_ now: Int) -> [LiveSpot] {
        guard mode != .none, now >= startAt else { return [] }
        if let away, let p = away(now) { return [LiveSpot(place: shiftPlace(p, r.gauss() * 8, r.gauss() * 8), accuracy: r.u(6, 20), time: now, speed: r.u(0, 1.5))] }
        let (i, along, speed) = truth.along(Double(now)), p = truth.place(Double(now))
        if mode == .perfect || mode == .restart { return [LiveSpot(place: p, accuracy: 10, time: now, speed: speed)] }
        let inTunnel = BARTTracks.isTunnel(from: truth.stations[i], to: truth.stations[i + 1]) && along > 120
        func under(_ s: String) -> Bool { undergroundStations.contains(s) }
        let atStop = now >= truth.arrives[0] && now < truth.departs[0] ? truth.stations[0] : along >= truth.lengths[i] - 5 ? truth.stations[i + 1] : along < 5 ? truth.stations[i] : nil
        if inTunnel || atStop.map(under) == true {
            defer { if wentIn == nil { wentIn = p } }
            switch mode {
            case .tunnelStuck: return now % 3 == 0 ? [LiveSpot(place: wentIn ?? p, accuracy: r.u(20, 65), time: now, speed: 0)] : []
            case .tunnelVagueStuck: return now % 5 == 0 ? [LiveSpot(place: wentIn ?? p, accuracy: r.u(66, 400), time: now)] : []
            case .tunnelStation, .real:
                // Wi-Fi and cell at stations, sometimes that of the station before for a while
                guard let s = atStop ?? (r.p(0.1) ? truth.stations[i] : nil), now % 6 == 0 else { return [] }
                return [LiveSpot(place: shiftPlace(BARTTracks.shared.places[s]!, r.gauss() * 60, r.gauss() * 60), accuracy: r.u(50, 250), time: now)]
            case .coarse: break
            default: return []
            }
        } else { wentIn = nil }
        if let wifi, (wifi.from..<wifi.to).contains(now) { return [LiveSpot(place: shiftPlace(wifi.place, r.gauss() * 15, r.gauss() * 15), accuracy: r.u(25, 65), time: now, speed: r.p(0.5) ? 0 : nil)] }
        if mode == .sparse, now % 37 > 1 { return [] }
        if mode == .dropouts, (now / 90) % 3 == 1 { return [] }
        if mode == .coarse { return now % 10 == 0 ? [LiveSpot(place: shiftPlace(p, r.gauss() * 300, r.gauss() * 300), accuracy: r.u(300, 1500), time: now)] : [] }
        let accuracy = r.u(5, 35)
        bias = (bias.0 * 0.95 + r.gauss() * accuracy * 0.2, bias.1 * 0.95 + r.gauss() * accuracy * 0.2)
        let lie = mode == .lying ? 4.0 : 1.0
        var at = shiftPlace(p, bias.0 * lie, bias.1 * lie)
        if mode == .jumps, r.p(0.15) { at = shiftPlace(p, r.gauss() * 500, r.gauss() * 500) }
        let s = LiveSpot(place: at, accuracy: accuracy, time: mode == .delayed ? now - r.i(0, 14) : now, speed: mode == .noSpeed ? nil : r.p(0.04) ? nil : max(0, speed + r.gauss() * 0.7))
        return [s]
    }
}
let undergroundStations: Set<String> = ["EMBR", "MONT", "POWL", "CIVC", "16TH", "24TH", "GLEN", "BALB", "12TH", "19TH", "LAKE", "ASHB", "DBRK", "NBRK", "MLPT", "BERY", "SSAN", "SBRN"]
