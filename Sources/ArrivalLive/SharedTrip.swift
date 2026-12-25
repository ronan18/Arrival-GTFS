import Foundation

/// Asks the server for a link that shows when someone gets there, or changes the trip behind it.
public struct ShareRequest: Codable, Hashable, Sendable {
    /// The page shows the same times as this kind of app does.
    public var channel: UsageChannel?
    public var plan: LiveTripPlan
    /// When the trip was started. The wait for the first train counts from then.
    public var began: Int?
    /// False when someone turned off usage statistics, so that the link stays out of `UsageShare` too.
    public var isCounted: Bool?

    public init(channel: UsageChannel? = nil, plan: LiveTripPlan, began: Int? = nil, isCounted: Bool? = nil) {
        self.channel = channel
        self.plan = plan
        self.began = began
        self.isCounted = isCounted
    }
}

// Only the real app can make links. Each copy has a key that never leaves the phone's security chip, and Apple vouches that
// it belongs to Arrival (App Attest). The server checks that once and gives out a pass, and the key then signs every new link.

/// What to sign, good for a few minutes and for one use.
public struct AppChallenge: Codable, Hashable, Sendable {
    public let challenge: String
    public init(challenge: String) { self.challenge = challenge }
}
/// Apple's word for a new key.
public struct AppAttestation: Codable, Hashable, Sendable {
    public let keyID: String
    public let challenge: String
    public let attestation: Data
    public init(keyID: String, challenge: String, attestation: Data) {
        self.keyID = keyID
        self.challenge = challenge
        self.attestation = attestation
    }
}
/// Shows the server that it has checked a key before, so that it doesn't have to remember any.
public struct AppPass: Codable, Hashable, Sendable {
    public let pass: Data
    public init(pass: Data) { self.pass = pass }
}
/// Lets the app ask for trains and times for about a day. The key signs `request` to get one. Everyone who gets one in the same hour
/// gets the same, so it doesn't tell the server who is asking.
public struct AppTicket: Codable, Hashable, Sendable {
    public static let request = Data("ticket".utf8)
    public let ticket: String
    /// A Unix time.
    public let expires: Int
    public init(ticket: String, expires: Int) {
        self.ticket = ticket
        self.expires = expires
    }
}
/// Says that reports about one train come from one phone, so that nobody can pretend to be many. The key signs `request` to get one.
///
/// A phone always gets the same one for the same train, and another for the next. The server makes it up from the phone's key and the train, and doesn't
/// keep which phone it's for. Nobody can tell that two of them are from the same phone.
public struct TrainPass: Codable, Hashable, Sendable {
    public let pass: String
    public init(pass: String) { self.pass = pass }
    /// - Parameter day: the day of service, such as "20261225".
    public static func request(trip: String, day: String) -> Data { Data("train|\(day)|\(trip)".utf8) }
    public static func train(of request: Data) -> (trip: String, day: String)? {
        let parts = String(decoding: request, as: UTF8.self).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard request.count <= 60, parts.count == 3, parts[0] == "train", parts[1].utf8.count == 8, parts[1].utf8.allSatisfy({ (48...57).contains($0) }), !parts[2].isEmpty else { return nil }
        return (parts[2], parts[1])
    }
}
/// Asks for a link, a ticket or a pass for a train, signed by the app.
public struct SignedShareRequest: Codable, Hashable, Sendable {
    public struct Signature: Codable, Hashable, Sendable {
        public let challenge: String
        public let pass: Data
        public let assertion: Data
        public init(challenge: String, pass: Data, assertion: Data) {
            self.challenge = challenge
            self.pass = pass
            self.assertion = assertion
        }
    }
    /// A `ShareRequest` as JSON, `AppTicket.request` or `TrainPass.request`, exactly as it was signed.
    public let request: Data
    /// Nil in the simulator, which can't sign. Only a server for testing takes that.
    public let signature: Signature?
    public init(request: Data, signature: Signature?) {
        self.request = request
        self.signature = signature
    }
    /// What the phone signs the SHA-256 of.
    public static func signed(_ request: Data, challenge: String) -> Data { Data(challenge.utf8) + request }
}

/// The server's answer.
public struct ShareRegistration: Codable, Hashable, Sendable {
    /// What the link ends with. Whoever has it can see the trip.
    public let id: String
    /// Needed to change or stop it, and stays on the phone.
    public let key: String

    public init(id: String, key: String) {
        self.id = id
        self.key = key
    }
}

/// What whoever has the link gets to see. The website (Arrival-Share) reads this, so renaming anything here breaks it.
/// All times are Unix times.
public struct SharedTrip: Codable, Hashable, Sendable {
    public struct Stop: Codable, Hashable, Sendable {
        public let name: String
        public let arrives: Int
        public let departs: Int
        /// The same in the schedule.
        public let plannedArrival: Int
        public let plannedDeparture: Int
        public let hasLeft: Bool
        /// Whether BART is predicting this.
        public let isLive: Bool
        public let isSkipped: Bool
    }
    public struct Leg: Codable, Hashable, Sendable {
        public let destination: String
        /// Such as "FFFF33".
        public let color: String?
        /// Whether this is the smaller train to or from Antioch that meets the one before it.
        public let isConnector: Bool
        public let stops: [Stop]
        /// Getting to the next train. Nil for the last one.
        public let connection: LiveTripStatus.Connection?
    }
    public let status: LiveTripStatus
    public let legs: [Leg]
    public let began: Int?
    /// When BART said this.
    public let updated: Int
}

extension LiveTripPlan {
    /// - Parameters:
    ///   - trains: what is known about each leg's train, in the same order.
    ///   - updated: when BART said that.
    public func shared(trains: [LiveTrain?], began: Int?, updated: Int, at now: Int) -> SharedTrip {
        SharedTrip(status: status(trains: trains, at: now), legs: legs.enumerated().map { index, leg in
            let visits = visits(leg: index, train: trains.indices.contains(index) ? trains[index] : nil, at: now)
            return SharedTrip.Leg(destination: leg.destination, color: leg.color, isConnector: leg.isConnector, stops: zip(leg.stops, visits).map { stop, visit in
                SharedTrip.Stop(name: stop.name, arrives: visit.arrives, departs: visit.departs, plannedArrival: stop.arrives, plannedDeparture: stop.departs,
                                hasLeft: visit.hasLeft, isLive: visit.isLive, isSkipped: visit.isSkipped)
            }, connection: connection(after: index, trains: trains, at: now))
        }, began: began, updated: updated)
    }
}

// MARK: For the app

extension SharedTrip {
    /// Where they are going.
    public var destination: String { legs.last?.stops.last?.name ?? "" }
    public var hasArrived: Bool { status.phase == .arrived }

    /// The trip as the app shows its own. There are no stations or train numbers in it, because those aren't shared.
    public var plan: LiveTripPlan? {
        LiveTripPlan(legs: legs.map { leg in
            LiveTripPlan.Leg(trip: "", day: "", destination: leg.destination, color: leg.color, isConnector: leg.isConnector, stops: leg.stops.enumerated().map { index, stop in
                LiveTripPlan.Stop(station: "", name: stop.name, sequence: index, arrives: stop.plannedArrival, departs: stop.plannedDeparture)
            })
        })
    }
    public func visits(leg index: Int) -> [LiveTripPlan.Visit] {
        legs[index].stops.map { .init(arrives: $0.arrives, departs: $0.departs, hasLeft: $0.hasLeft, isLive: $0.isLive, isSkipped: $0.isSkipped) }
    }

    /// What they're doing now, in the same words as the website (`activity` in Arrival-Share).
    public func activity(at now: Int) -> (title: String, detail: String) {
        guard !hasArrived, legs.indices.contains(status.leg), let from = legs[status.leg].stops.first, let to = legs[status.leg].stops.last else { return ("Arrived", "") }
        let train = "the \(legs[status.leg].destination) train"
        guard status.phase == .riding else {
            let left = status.departs - now
            let platform = status.platform.map { ", platform \($0)" } ?? ""
            return ("\(status.phase == .changing ? "Changing to" : "Waiting for") \(train)",
                    "Leaves \(left < 60 ? "now" : "in \(Self.duration(left))") from \(from.name)\(platform)")
        }
        guard status.stopsLeft <= 1 else { return ("On \(train)", "Next stop is \(status.nextStop ?? ""), \(status.stopsLeft) stops to \(to.name)") }
        return ("On \(train)", status.isArriving == true ? "Arriving at \(to.name) now" : "Next stop is \(to.name)")
    }
    /// Such as "24 min" or "1 hr 5 min".
    public static func duration(_ seconds: Int) -> String {
        let minutes = max(0, seconds / 60)
        guard minutes >= 1 else { return "less than a minute" }
        return [minutes >= 60 ? "\(minutes / 60) hr" : nil, minutes % 60 > 0 ? "\(minutes % 60) min" : nil].compactMap { $0 }.joined(separator: " ")
    }
    /// The trip that a link is for. Nil if it's a link to something else.
    public static func id(in link: URL, site: URL) -> String? {
        let parts = link.pathComponents.filter { $0 != "/" }
        guard let host = link.host, host.lowercased() == site.host?.lowercased(), parts.count == 1, (6...20).contains(parts[0].utf8.count),
              parts[0].utf8.allSatisfy({ 97...122 ~= $0 || 48...57 ~= $0 }) else { return nil }
        return parts[0]
    }
}
