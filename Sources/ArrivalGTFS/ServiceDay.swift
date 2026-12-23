import Foundation

extension TimeZone {
    static let bart = TimeZone(identifier: "America/Los_Angeles")!
}

/// A day of BART service.
///
/// GTFS counts trains after midnight as part of the day before (as "24:30:00"), so a service day
/// runs from 3am to 3am in the Bay Area. BART's last trains finish before 3am and its first start after 4am.
struct ServiceDay {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .bart
        return calendar
    }()

    /// Noon on the calendar day this service day is named after.
    let noon: Date

    init(containing date: Date) {
        let calendar = ServiceDay.calendar
        var day = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        if day.hour! < 3 {
            day.day! -= 1
        }
        day.hour = 12
        self.noon = calendar.date(from: day)!
    }

    /// The days with trains that could be running between two times. Starts a day early for any that finish after 3am.
    static func days(from start: Date, to end: Date) -> [ServiceDay] {
        let last = ServiceDay(containing: end)
        var days = [ServiceDay(containing: ServiceDay(containing: start).noon.addingTimeInterval(-24 * 60 * 60))]
        while let day = days.last, day.noon < last.noon {
            // Two hours extra stays on the next day even when the clocks change
            days.append(ServiceDay(containing: day.noon.addingTimeInterval(26 * 60 * 60)))
        }
        return days
    }

    /// Reads a day as GTFS writes it, for example "20261225".
    init?(gtfsDate: String) {
        guard gtfsDate.count == 8, let number = Int(gtfsDate) else { return nil }
        let parts = DateComponents(year: number / 10000, month: number / 100 % 100, day: number % 100, hour: 12)
        guard let noon = ServiceDay.calendar.date(from: parts) else { return nil }
        self.noon = noon
    }

    /// The day as GTFS writes it, for example "20261225".
    var gtfsDate: String {
        ServiceDay.gtfsDate(noon)
    }

    static func gtfsDate(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year!, parts.month!, parts.day!)
    }

    /// 1 is Sunday and 7 is Saturday.
    var weekday: Int {
        ServiceDay.calendar.component(.weekday, from: noon)
    }

    /// The moment a GTFS time such as "24:30:00" falls on this service day, or nil if it isn't a time.
    func date(at gtfsTime: String) -> Date? {
        guard let seconds = ServiceDay.seconds(gtfsTime) else {
            return nil
        }
        // GTFS times are measured from "noon minus 12 hours" so they hold on daylight saving days
        return noon.addingTimeInterval(TimeInterval(seconds - 12 * 3600))
    }

    /// Reads "24:30:00" or "24:30" as seconds. Planning a trip reads thousands, so this goes straight through the text.
    private static func seconds(_ gtfsTime: String) -> Int? {
        var total = 0, part = 0, digits = 0, parts = 1
        for character in gtfsTime.utf8 {
            switch character {
            case UInt8(ascii: "0")...UInt8(ascii: "9") where digits < 4:
                part = part * 10 + Int(character - UInt8(ascii: "0"))
                digits += 1
            case UInt8(ascii: ":") where digits > 0 && parts < 3:
                total = total * 60 + part
                part = 0
                digits = 0
                parts += 1
            default:
                return nil
            }
        }
        guard digits > 0, parts > 1 else { return nil }
        total = total * 60 + part
        return parts == 2 ? total * 60 : total
    }
}

extension GTFSCalendar {
    func runs(on day: ServiceDay) -> Bool {
        // endDate is midnight at the start of the last day, and that day is included
        guard startDate <= day.noon, day.noon < endDate.addingTimeInterval(24 * 60 * 60) else {
            return false
        }
        switch day.weekday {
        case 1: return sunday == .availableForAll
        case 2: return monday == .availableForAll
        case 3: return tuesday == .availableForAll
        case 4: return wednesday == .availableForAll
        case 5: return thursday == .availableForAll
        case 6: return friday == .availableForAll
        default: return saturday == .availableForAll
        }
    }
}

extension GTFSDB {
    /// The services running on a day, including holiday changes from calendar_dates.txt.
    func activeServices(on day: ServiceDay) -> Set<String> {
        day.activeServices(calendar: calendar.all, changes: calendarDates ?? [])
    }
}

extension ServiceDay {
    func activeServices(calendar: [GTFSCalendar], changes: [CalendarDate]) -> Set<String> {
        var active = Set(calendar.filter { $0.runs(on: self) }.map(\.serviceId))
        let date = gtfsDate
        for change in changes where change.date == date {
            switch change.exceptionType {
            case .serviceAdded: active.insert(change.serviceId)
            case .serviceRemoved: active.remove(change.serviceId)
            }
        }
        return active
    }
}
