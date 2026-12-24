import Foundation

/// How Arrival is used, as counts that say nothing about who did what. There is no id for a person or a phone, no
/// location, and no time more exact than a part of the day. The server adds every count to the day's totals and keeps
/// only those, so what came from the same phone can't be put together again.
public struct UsageReport: Codable, Hashable, Sendable {
    /// Made up for every report, so that one that's sent twice is counted once.
    public var id: String
    public var channel: UsageChannel
    /// Such as "4.0.0 (20231)".
    public var version: String
    /// The counts of each day, by the day as "20261225".
    public var days: [String: [String: Int]]
    public var crashes: [UsageCrash]

    public init(id: String = UUID().uuidString, channel: UsageChannel, version: String, days: [String: [String: Int]], crashes: [UsageCrash] = []) {
        self.id = id
        self.channel = channel
        self.version = version
        self.days = days
        self.crashes = crashes
    }
}

/// Where a copy of the app came from, to leave out test runs.
public enum UsageChannel: String, Codable, CaseIterable, Sendable {
    case appstore, testflight
    /// From Xcode.
    case development
}

/// Where a crash or a hang happened in the app's code.
public struct UsageCrash: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case crash, hang
    }
    public var kind: Kind
    /// The version that it happened in, which can be older than the one that reports it.
    public var version: String
    /// Such as "27.3".
    public var system: String
    /// Such as "EXC_BREAKPOINT, SIGTRAP".
    public var reason: String
    /// The latest call first, such as "Arrival 73A1…C9 +48212", to look up in the build's dSYM.
    public var frames: [String]

    public init(kind: Kind, version: String, system: String, reason: String, frames: [String]) {
        self.kind = kind
        self.version = version
        self.system = system
        self.reason = reason
        self.frames = frames
    }
}

/// What a count is about. Its name starts with one of these, such as "feature/trip.start".
public enum UsageKind: String, CaseIterable, Sendable {
    /// Phones that opened the app: "day", "week" and "month" are each counted once in that time, and "new" once ever.
    case active
    case feature
    /// What went wrong, and why.
    case fail
    /// Trips that were started, such as "ROCK-EMBR/weekday.morning".
    case trip
    /// What happened on a trip that was started, at most once for each trip. See `UsageRide`.
    case ride
    /// Trips that were only looked up, the same way.
    case search
    case transfers, minutes, line
    /// How long it took until there were trains on screen.
    case launch
    case setting, system
    /// Links to a trip. The server counts these itself. See `UsageShare`.
    case share

    public func key(_ name: String) -> String { "\(rawValue)/\(name)" }
}

/// The features that are counted.
public enum UsageFeature: String, CaseIterable, Sendable {
    case station = "station.choose", destination = "destination.choose", direction = "direction.choose", time = "time.choose"
    case train = "train.open", trip = "trip.open", alerts = "alerts.open", settings = "settings.open"
    case start = "trip.start", arrive = "trip.arrive", end = "trip.end", share = "trip.share"
    case aboard = "trip.aboard", missed = "trip.missed", switched = "trip.switch", quicker = "trip.quicker"
    case noticedAboard = "trip.noticed.aboard", noticedMissed = "trip.noticed.missed", noticedOther = "trip.noticed.other", replanned = "trip.replanned"
    case liveStation = "live.station"
    case siriTrains = "siri.trains", siriPlan = "siri.plan", siriArrival = "siri.arrival", siriAlerts = "siri.alerts"
    case siriOpen = "siri.open", siriSearch = "siri.search", siriStatus = "siri.status", siriStart = "siri.start", siriEnd = "siri.end"
    case widgetTrip = "widget.trip", widgetAhead = "widget.ahead", widgetStation = "widget.station"
    /// Opened a way back that was only guessed, from either of the widgets with trips. Counted along with that one.
    case widgetReturn = "widget.return"
    /// Not something people do: iOS let the app update its widgets while it wasn't open.
    case widgetRefresh = "widget.refresh"
    // Also not what people do: how the trips that widgets recommend compare to the ones that were looked up, by the day after.
    case predictedFirst = "widget.predicted.first", predictedListed = "widget.predicted.listed"
    case predictedMissed = "widget.predicted.missed", predictedNew = "widget.predicted.new"
    case recommendedUsed = "widget.recommended.used", recommendedUnused = "widget.recommended.unused"
    case guessedUsed = "widget.guessed.used", guessedUnused = "widget.guessed.unused"
    // Why a trip wasn't recommended, and which way a guess was off
    case missedUnsure = "widget.missed.unsure", missedTime = "widget.missed.time", missedDay = "widget.missed.day"
    case guessedEarly = "widget.guessed.early", guessedLate = "widget.guessed.late"
    /// Days on which what a phone tuned for itself did better or worse than the usual settings.
    case tunedBetter = "widget.tuned.better", tunedSame = "widget.tuned.same", tunedWorse = "widget.tuned.worse"

    public var isWidget: Bool { rawValue.hasPrefix("widget.") }

    public var title: String {
        switch self {
        case .station: "Chose a station"
        case .destination: "Chose a destination"
        case .direction: "Chose a direction"
        case .time: "Chose a time"
        case .train: "Opened a train"
        case .trip: "Opened a trip"
        case .alerts: "Opened alerts"
        case .settings: "Opened settings"
        case .start: "Started a trip"
        case .arrive: "Arrived"
        case .end: "Ended a trip early"
        case .share: "Shared a trip"
        case .aboard: "Said they're on the train"
        case .missed: "Said they missed it"
        case .switched: "Took a different train"
        case .quicker: "Took the quicker way"
        case .noticedAboard: "Noticed they're on the train"
        case .noticedMissed: "Noticed a missed train"
        case .noticedOther: "Noticed a different train"
        case .replanned: "Changed a trip that wouldn't work"
        case .liveStation: "Put a station on the Lock Screen"
        case .siriTrains: "Siri: next trains"
        case .siriPlan: "Siri: plan a trip"
        case .siriArrival: "Siri: when a train arrives"
        case .siriAlerts: "Siri: alerts"
        case .siriOpen: "Siri: open a station"
        case .siriSearch: "Siri: search stations"
        case .siriStatus: "Siri: trip status"
        case .siriStart: "Siri: start a trip"
        case .siriEnd: "Siri: end a trip"
        case .widgetTrip: "Next Trip"
        case .widgetAhead: "Trips Ahead"
        case .widgetStation: "Your Station"
        case .widgetReturn: "Guessed ride back"
        case .widgetRefresh: "Updated in the background"
        case .predictedFirst: "Recommended first"
        case .predictedListed: "Recommended, but not first"
        case .predictedMissed: "Not recommended"
        case .predictedNew: "Never looked up before"
        case .recommendedUsed: "Recommended trips"
        case .recommendedUnused: "Recommended trips that weren't"
        case .guessedUsed: "Guessed rides back"
        case .guessedUnused: "Guessed rides back that weren't"
        case .missedUnsure: "Not sure enough"
        case .missedTime: "Usually at another time"
        case .missedDay: "Usually on other days"
        case .guessedEarly: "They left earlier"
        case .guessedLate: "They left later"
        case .tunedBetter: "Better"
        case .tunedSame: "The same"
        case .tunedWorse: "Worse"
        }
    }
}

/// Which widgets someone has, counted once a day as settings such as "widget.trip.on".
public enum UsageWidget: String, CaseIterable, Sendable {
    case any, trip, ahead, station
    // Only counted for people with a widget
    case small = "size.small", medium = "size.medium", large = "size.large", lockScreen = "size.lock"
    /// Whether there are habits to recommend trips from.
    case hasTrips = "recommends"
    /// Whether they picked a station themselves.
    case chosen

    public static let prefix = "widget."
    public static let kinds: [Self] = [.trip, .ahead, .station]
    public static let sizes: [Self] = [.small, .medium, .large, .lockScreen]

    /// The settings to count.
    /// - Parameter widgets: what is on the Home Screen and Lock Screen.
    public static func settings(_ widgets: Set<Self>, hasTrips: Bool) -> [String] {
        func setting(_ widget: Self, _ isOn: Bool) -> String { "\(prefix)\(widget.rawValue).\(isOn ? "on" : "off")" }
        guard !widgets.isEmpty else { return [setting(.any, false)] }
        return [setting(.any, true)] + (kinds + sizes + [.chosen]).map { setting($0, widgets.contains($0)) } + [setting(.hasTrips, hasTrips)]
    }

    public var title: String {
        switch self {
        case .any: "Have a widget"
        case .trip: "Next Trip"
        case .ahead: "Trips Ahead"
        case .station: "Your Station"
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .lockScreen: "Lock Screen"
        case .hasTrips: "Have trips to recommend"
        case .chosen: "Chose a station"
        }
    }
}

/// How often each version of the forecasts was right, counted as features such as "widget.model.1.right".
public enum UsageModel {
    public static let prefix = "widget.model."
    public static func name(version: Int, isRight: Bool) -> String { "\(prefix)\(version).\(isRight ? "right" : "wrong")" }
    /// The counts of every version that there are any of, the newest first.
    public static func versions(in counts: [UsageSummary.Count]) -> [(version: Int, right: Int, total: Int)] {
        let found = Dictionary(grouping: counts.filter { $0.name.hasPrefix(prefix) }) { Int($0.name.dropFirst(prefix.count).prefix { $0 != "." }) }
        return found.compactMap { version, counts in
            guard let version else { return nil }
            return (version, counts.filter { $0.name == name(version: version, isRight: true) }.reduce(0) { $0 + $1.count }, counts.reduce(0) { $0 + $1.count })
        }.sorted { $0.version > $1.version }
    }
}

/// What happens with links to a trip.
public enum UsageShare: String, CaseIterable, Sendable {
    case made
    /// Opened by anyone, once for each link.
    case opened
    /// Every time that a page is opened.
    case views

    public var title: String {
        switch self {
        case .made: "Links made"
        case .opened: "Links opened"
        case .views: "Page views"
        }
    }
}

/// What can happen on a trip, to see how many trips it happens on. Nothing says what else happened on the same one.
public enum UsageRide: String, CaseIterable, Sendable {
    // How it ended
    case arrived, ended
    /// It was over by the time the app was opened again.
    case unfinished
    /// Arrived without any trouble.
    case smooth
    // Other trains
    case looked = "other.looked", chose = "other.chose", sooner = "other.sooner", later = "other.later", useless = "other.useless"
    case quicker = "other.quicker", noticed = "other.noticed"
    // Trouble
    case late = "trouble.late", missed = "trouble.missed", canceled = "trouble.canceled", skipped = "trouble.skipped"
    case connection = "trouble.connection", stuck = "trouble.stuck", quit = "trouble.quit"
    // How much of the time on trains there was a good location
    case locatedNever = "located.never", locatedLittle = "located.little", locatedHalf = "located.half", locatedMost = "located.most"
    // How much battery the phone used in an hour, with the exact location and without. iOS can round it to 5%, so only many trips say something
    case exactLow = "battery.exact.low", exactMedium = "battery.exact.medium", exactHigh = "battery.exact.high"
    case roughLow = "battery.rough.low", roughMedium = "battery.rough.medium", roughHigh = "battery.rough.high"

    public enum Group: String, CaseIterable, Sendable {
        case end = "How they ended", other = "Other trains", trouble = "Trouble", located = "Good location while riding", battery = "Battery used"
    }
    public var group: Group {
        switch rawValue.prefix(while: { $0 != "." }) {
        case "other": .other
        case "trouble": .trouble
        case "located": .located
        case "battery": .battery
        default: .end
        }
    }

    public var title: String {
        switch self {
        case .arrived: "Arrived"
        case .ended: "Ended early"
        case .unfinished: "App wasn't opened again"
        case .smooth: "Arrived without trouble"
        case .looked: "Looked at other trains"
        case .chose: "Took a different train"
        case .sooner: "Took one that gets there sooner"
        case .later: "Took one that gets there later"
        case .useless: "Chose one that doesn't go there"
        case .quicker: "Took the quicker way"
        case .noticed: "Was on a different train"
        case .late: "Train 5 minutes late or more"
        case .missed: "Missed a train"
        case .canceled: "Train canceled"
        case .skipped: "Train skipped a stop"
        case .connection: "Couldn't make a change of train"
        case .stuck: "No other way found"
        case .quit: "Ended early after trouble"
        case .locatedNever: "Never"
        case .locatedLittle: "Under a third of the time"
        case .locatedHalf: "Under two thirds"
        case .locatedMost: "Most of the time"
        case .exactLow: "Exact location: under 10% an hour"
        case .exactMedium: "Exact location: 10 to 20%"
        case .exactHigh: "Exact location: over 20%"
        case .roughLow: "Without: under 10% an hour"
        case .roughMedium: "Without: 10 to 20%"
        case .roughHigh: "Without: over 20%"
        }
    }
}

/// What can go wrong.
public enum UsageFailure: String, CaseIterable, Sendable {
    case schedule, realtime, alerts
    case noWay = "noway", tripStart = "trip.start"
    case activity = "live.start", liveServer = "live.server"
    case widgets

    public var title: String {
        switch self {
        case .schedule: "Schedule update"
        case .realtime: "BART's predictions"
        case .alerts: "BART's alerts"
        case .noWay: "No trips found"
        case .tripStart: "Trip didn't start"
        case .activity: "Live Activity didn't start"
        case .liveServer: "Live Activity server"
        case .widgets: "Widgets couldn't be updated"
        }
    }
}

/// A calendar for the Bay Area, wherever the phone is.
public enum UsageDay {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    /// Such as "20261225".
    public static func name(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(parts.year! * 10000 + parts.month! * 100 + parts.day!)
    }
    public static func date(_ name: String) -> Date? {
        guard name.utf8.count == 8, name.utf8.allSatisfy({ 48...57 ~= $0 }), let number = Int(name),
              let date = calendar.date(from: DateComponents(year: number / 10000, month: number / 100 % 100, day: number % 100, hour: 12)),
              self.name(date) == name else { return nil }
        return date
    }
    /// The Monday that its week starts with.
    public static func week(_ date: Date) -> String {
        name(calendar.dateInterval(of: .weekOfYear, for: date)!.start)
    }
    /// Such as "202612".
    public static func month(_ date: Date) -> String { String(name(date).prefix(6)) }
    public static func adding(_ days: Int, to date: Date) -> Date { calendar.date(byAdding: .day, value: days, to: date)! }

    /// The parts of a day that trips are counted by.
    public static let parts = ["weekday.early", "weekday.morning", "weekday.midday", "weekday.evening", "weekday.night",
                               "weekend.early", "weekend.morning", "weekend.midday", "weekend.evening", "weekend.night"]
    /// Such as "weekday.morning".
    public static func part(_ date: Date) -> String {
        let hour = calendar.component(.hour, from: date)
        let part = switch hour {
        case ..<6: "early"
        case ..<10: "morning"
        case ..<15: "midday"
        case ..<19: "evening"
        default: "night"
        }
        return (calendar.isDateInWeekend(date) ? "weekend." : "weekday.") + part
    }
}

/// The counts that a phone hasn't sent yet.
public struct UsageLedger: Codable, Hashable, Sendable {
    /// Older than this isn't worth sending anymore.
    public static let keepDays = 14
    static let maxCrashes = 5

    private(set) var days: [String: [String: Int]] = [:]
    private(set) var crashes: [UsageCrash] = []
    /// What is on its way. It stays the same until it has arrived, so that it can't be counted twice.
    public private(set) var sending: UsageReport?
    // These never leave the phone. They are how it can say "first time today" without saying who it is.
    private var day: String?
    private var week: String?
    private var month: String?
    public private(set) var sent: Date?

    public init() {}

    public mutating func count(_ kind: UsageKind, _ name: String, at date: Date = Date()) {
        days[UsageDay.name(date), default: [:]][kind.key(name), default: 0] += 1
        guard let oldest = UsageDay.date(UsageDay.name(UsageDay.adding(-Self.keepDays, to: date))) else { return }
        days = days.filter { $0.key >= UsageDay.name(oldest) }
    }
    /// Call when the app opens.
    /// - Returns: whether that's the first time today.
    public mutating func open(at date: Date = Date()) -> Bool {
        let (day, week, month) = (UsageDay.name(date), UsageDay.week(date), UsageDay.month(date))
        guard self.day != day else { return false }
        if self.day == nil { count(.active, "new", at: date) }
        count(.active, "day", at: date)
        if self.week != week { count(.active, "week", at: date) }
        if self.month != month { count(.active, "month", at: date) }
        (self.day, self.week, self.month) = (day, week, month)
        return true
    }
    /// Counts a trip.
    /// - Parameter kind: `.trip` or `.search`.
    public mutating func count(_ kind: UsageKind, from: String, to: String, leaving: Date, at date: Date = Date()) {
        count(kind, "\(from)-\(to)/\(UsageDay.part(leaving))", at: date)
    }
    /// Counts how a trip that was started looks.
    public mutating func count(_ plan: LiveTripPlan, at date: Date = Date()) {
        guard let first = plan.legs.first, let last = plan.legs.last else { return }
        count(.trip, from: first.from.station, to: last.to.station, leaving: Date(timeIntervalSince1970: TimeInterval(first.from.departs)), at: date)
        count(.transfers, "\(plan.legs.count - 1)", at: date)
        let minutes = (last.to.arrives - first.from.departs) / 60
        count(.minutes, minutes < 15 ? "0-15" : minutes < 30 ? "15-30" : minutes < 45 ? "30-45" : minutes < 60 ? "45-60" : "60+", at: date)
        for color in Set(plan.legs.compactMap { $0.color?.uppercased() }) { count(.line, color, at: date) }
    }
    public mutating func add(_ crash: UsageCrash) {
        crashes = (crashes + [crash]).suffix(Self.maxCrashes)
    }

    /// What to send now: the last report if it never arrived, or else a new one. Nil if there is nothing.
    public mutating func take(channel: UsageChannel, version: String) -> UsageReport? {
        if let sending { return sending }
        guard !days.isEmpty || !crashes.isEmpty else { return nil }
        sending = UsageReport(channel: channel, version: version, days: days, crashes: crashes)
        (days, crashes) = ([:], [])
        return sending
    }
    /// Call when a report arrived, or never will.
    public mutating func finish(_ id: String, at date: Date = Date()) {
        guard sending?.id == id else { return }
        sending = nil
        sent = date
    }
    /// Drops everything that wasn't sent, for when someone turns this off.
    public mutating func clear() {
        (days, crashes, sending) = ([:], [], nil)
    }
}

// MARK: For the admin app

/// The totals of a few days.
public struct UsageSummary: Codable, Hashable, Sendable {
    public struct Count: Codable, Hashable, Sendable, Identifiable {
        public var name: String
        public var count: Int
        public var id: String { name }
        public init(name: String, count: Int) {
            self.name = name
            self.count = count
        }
    }
    public struct Day: Codable, Hashable, Sendable, Identifiable {
        /// Such as "20261225".
        public var day: String
        public var active = 0
        public var new = 0
        public var trips = 0
        public var searches = 0
        public var failures = 0
        public var crashes = 0
        public var id: String { day }
        public init(day: String) { self.day = day }
    }
    public struct Pair: Codable, Hashable, Sendable, Identifiable {
        public var from: String
        public var to: String
        public var count: Int
        /// By part of the day, without the rare ones.
        public var times: [Count]
        public var id: String { "\(from)-\(to)" }
        public init(from: String, to: String, count: Int, times: [Count]) {
            self.from = from
            self.to = to
            self.count = count
            self.times = times
        }
    }
    /// Trips between stations, the most common first.
    public struct Trips: Codable, Hashable, Sendable {
        public var total = 0
        public var pairs: [Pair] = []
        /// How many were between stations that are too rare to name.
        public var rare = 0
        public var times: [Count] = []
        public init() {}
    }
    /// Every day of it, also without any use.
    public var days: [Day] = []
    /// Since Monday, and since the first of the month.
    public var activeThisWeek = 0
    public var activeThisMonth = 0
    /// By kind, the most common first.
    public var counts: [String: [Count]] = [:]
    /// The versions in use, by how many days phones used them.
    public var versions: [Count] = []
    public var started = Trips()
    public var searched = Trips()
    /// The stations' names, such as "Rockridge" for "ROCK".
    public var stations: [String: String] = [:]
    public init() {}

    public func counts(_ kind: UsageKind) -> [Count] { counts[kind.rawValue] ?? [] }
}

/// Crashes in the same place, in the same version.
public struct UsageCrashGroup: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var channel: UsageChannel
    /// The latest one.
    public var crash: UsageCrash
    public var count: Int
    /// The first and last day, such as "20261225".
    public var first: String
    public var last: String

    public init(id: String, channel: UsageChannel, crash: UsageCrash, count: Int, first: String, last: String) {
        self.id = id
        self.channel = channel
        self.crash = crash
        self.count = count
        self.first = first
        self.last = last
    }
}
