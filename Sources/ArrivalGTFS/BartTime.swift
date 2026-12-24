//
//  BartTime.swift
//  Arrival-GTFS
//
//  Created by Ronan Furuta on 8/8/23.
//

import Foundation
public extension Date {
    /// The moment a GTFS time such as "24:30:00" falls on the current day of service.
    /// Text that isn't a time gives the current moment.
    init(bartTime: String) {
        self.init(bartTime: bartTime, on: Date())
    }
    /// The moment a GTFS time falls on the day of service that contains `day`.
    /// Text that isn't a time gives `day` itself.
    init(bartTime: String, on day: Date) {
        self = ServiceDay(containing: day).date(at: bartTime) ?? day
    }
    /// Whether this is part of the current day of service, which runs from 3am to 3am in the Bay Area.
    var isInCurrentServiceDay: Bool { isInServiceDay(of: Date()) }
    /// Whether this and some other time are part of the same day of service.
    func isInServiceDay(of time: Date) -> Bool {
        ServiceDay(containing: self).noon == ServiceDay(containing: time).noon
    }
}
public extension Date {
    public var bayTime: String {
        var formatter = DateFormatter()
        formatter.timeZone = TimeZone(abbreviation: "PST")
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(for: self) ?? ""
    }
    public var bayTimeFull: String {
        var formatter = DateFormatter()
        formatter.timeZone = TimeZone(abbreviation: "PST")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(for: self) ?? ""
    }
}
public extension Date {
    /// The day of service this is part of, as GTFS writes it. For example "20261225".
    var bartServiceDay: String {
        ServiceDay(containing: self).gtfsDate
    }
}
