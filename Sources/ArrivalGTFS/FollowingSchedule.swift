import Foundation

extension GTFSDB {
    /// A schedule along with the one that replaces it, for looking further ahead than either of them goes.
    /// - Parameter first: the day the new one starts. From then on, only its trains run.
    init(_ current: GTFSDB, followedBy next: GTFS, from first: ServiceDay) {
        var trips = next.trips, stopTimes = next.stopTimes
        var calendar = next.calendar ?? [], changes = next.calendarDates ?? []

        // BART gives everything a new id, but isn't obliged to. What is in use already keeps the ids that predictions go by
        let usedTrips = Set(trips.map(\.tripId).filter { current.trips.byTripID($0) != nil })
        if !usedTrips.isEmpty {
            for index in trips.indices where usedTrips.contains(trips[index].tripId) {
                trips[index].tripId += "-next"
                trips[index].id = trips[index].tripId
            }
            for index in stopTimes.indices where usedTrips.contains(stopTimes[index].tripId) { stopTimes[index].tripId += "-next" }
        }
        let services = Set(current.trips.all.map(\.serviceId)).union(current.calendar.all.map(\.serviceId))
            .union((current.calendarDates ?? []).map(\.serviceId))
        for index in trips.indices where services.contains(trips[index].serviceId) { trips[index].serviceId += "-next" }
        for index in calendar.indices where services.contains(calendar[index].serviceId) { calendar[index].serviceId += "-next" }
        for index in changes.indices where services.contains(changes[index].serviceId) { changes[index].serviceId += "-next" }

        // They can overlap, and then the new one counts
        let lastDay = ServiceDay.calendar.startOfDay(for: first.noon.addingTimeInterval(-24 * 60 * 60))
        let ending = current.calendar.all.map { service in
            var service = service
            service.endDate = min(service.endDate, lastDay)
            return service
        }
        let start = first.gtfsDate
        let earlier = (current.calendarDates ?? []).filter { $0.date < start }

        let stops = Set(current.stops.map(\.stopId)), routes = Set(current.routes.all.map(\.routeId))
        self.init(from: GTFS(
            stops: current.stops + next.stops.filter { !stops.contains($0.stopId) },
            routes: current.routes.all + next.routes.filter { !routes.contains($0.routeId) },
            trips: current.trips.all + trips, stopTimes: current.stopTimes.all + stopTimes,
            calendar: ending + calendar, calendarDates: earlier + changes,
            agencies: current.agencies, transfers: current.transfers.all + (next.transfers ?? []),
            fareAttributes: current.fareAttributes, fareRules: current.fareRules, frequencies: current.frequencies,
            feedInformation: current.feedInformation))
    }
}
