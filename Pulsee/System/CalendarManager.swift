import Combine
import EventKit
import Foundation

/// Value-type representation of a local macOS Calendar event suitable for Sendable transfer,
/// Timeline display, smart meeting detection, and Ask Pulsee grounding.
public struct CalendarMeetingEvent: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let calendarTitle: String
    public let attendeeNames: [String]
    public let videoURL: URL?
    public let isSmartMeeting: Bool

    public init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool = false,
        calendarTitle: String = "Calendar",
        attendeeNames: [String] = [],
        videoURL: URL? = nil,
        isSmartMeeting: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.calendarTitle = calendarTitle
        self.attendeeNames = attendeeNames
        self.videoURL = videoURL
        self.isSmartMeeting = isSmartMeeting ?? CalendarManager.isSmartMeeting(
            isAllDay: isAllDay,
            attendeeCount: attendeeNames.count,
            videoURL: videoURL
        )
    }

    public func isInProgress(at now: Date = Date()) -> Bool {
        !isAllDay && startDate <= now && endDate > now
    }

    public func startsWithin(seconds: TimeInterval, at now: Date = Date()) -> Bool {
        guard !isAllDay else { return false }
        let delta = startDate.timeIntervalSince(now)
        return delta >= 0 && delta <= seconds
    }

    public var timeRangeLabel: String {
        if isAllDay { return "All Day" }
        let fmt = DateFormatter()
        fmt.timeStyle = .short
        fmt.dateStyle = .none
        return "\(fmt.string(from: startDate)) – \(fmt.string(from: endDate))"
    }
}

/// Local-only EventKit companion isolated strictly on `@MainActor`.
/// Never prompts for permission automatically — only reads events once authorized.
@MainActor
public final class CalendarManager: ObservableObject {
    nonisolated private static let supportedVideoHosts = [
        "zoom.us",
        "meet.google.com",
        "teams.microsoft.com",
        "teams.live.com",
        "webex.com",
        "whereby.com",
        "facetime.apple.com"
    ]

    private let eventStore = EKEventStore()
    @Published public private(set) var todayEvents: [CalendarMeetingEvent] = []
    @Published public private(set) var selectedDayEvents: [CalendarMeetingEvent] = []
    @Published public private(set) var upcomingMeeting: CalendarMeetingEvent?
    @Published public private(set) var isAuthorized: Bool = false

    private var selectedDate: Date = Date()
    private var refreshTimer: Timer?
    private var storeObserver: NSObjectProtocol?
    private var promptedEventIDs: Set<String> = []

    public var onImminentMeeting: ((CalendarMeetingEvent) -> Void)?

    public init() {
        isAuthorized = Self.isCalendarAuthorized()
        storeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAuthorizationAndEvents()
            }
        }
        startTimer()
    }

    deinit {
        refreshTimer?.invalidate()
        if let observer = storeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let observer = storeObserver {
            NotificationCenter.default.removeObserver(observer)
            storeObserver = nil
        }
    }

    public func refreshAuthorizationAndEvents(selectedDay: Date? = nil) {
        if let selectedDay {
            selectedDate = selectedDay
        }

        let authorized = Self.isCalendarAuthorized()
        isAuthorized = authorized
        guard authorized else {
            todayEvents = []
            selectedDayEvents = []
            upcomingMeeting = nil
            return
        }

        let now = Date()
        let loadedToday = fetchTimedEvents(for: now)
        todayEvents = loadedToday
        if Calendar.current.isDate(selectedDate, inSameDayAs: now) {
            selectedDayEvents = loadedToday
        } else {
            selectedDayEvents = fetchTimedEvents(for: selectedDate)
        }

        upcomingMeeting = Self.nextUpcomingMeeting(in: loadedToday, at: now)

        // Fire 1-minute pre-meeting prompt once per occurrence for qualifying smart meetings.
        if let imminent = loadedToday.first(where: {
            $0.isSmartMeeting
                && $0.startDate > now
                && $0.startDate.timeIntervalSince(now) <= 75
                && !promptedEventIDs.contains($0.id)
        }) {
            promptedEventIDs.insert(imminent.id)
            onImminentMeeting?(imminent)
        }
    }

    public func activeOrImminentMeeting(at now: Date = Date(), leadMinutes: TimeInterval = 1.5) -> CalendarMeetingEvent? {
        Self.activeOrImminentMeeting(in: todayEvents, at: now, leadMinutes: leadMinutes)
    }

    // MARK: - EventKit Loading

    private func fetchTimedEvents(for day: Date) -> [CalendarMeetingEvent] {
        let cal = Calendar.current
        let startOfDay = cal.startOfDay(for: day)
        guard let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay) else {
            return []
        }

        let allowedCalendars = eventStore.calendars(for: .event).filter { calendar in
            let isBirthdayOrSub = (calendar.type == .birthday || calendar.type == .subscription)
            return !Self.isExcludedCalendar(title: calendar.title, isBirthdayOrSubscription: isBirthdayOrSub)
        }
        guard !allowedCalendars.isEmpty else { return [] }

        let predicate = eventStore.predicateForEvents(
            withStart: startOfDay,
            end: endOfDay,
            calendars: allowedCalendars
        )
        let ekEvents = eventStore.events(matching: predicate)

        var results: [CalendarMeetingEvent] = []
        results.reserveCapacity(ekEvents.count)

        for event in ekEvents {
            guard !event.isAllDay else { continue }
            let startOpt: Date? = event.startDate
            let endOpt: Date? = event.endDate
            guard let start = startOpt, let end = endOpt, end > start else { continue }

            let rawTitle: String? = event.title
            let title = (rawTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = title.isEmpty ? "Untitled Event" : title
            let rawIdentifier: String? = event.eventIdentifier
            let identifier = rawIdentifier ?? UUID().uuidString
            let occurrenceID = "\(identifier)_\(Int(start.timeIntervalSince1970))"
            let ekCalendar: EKCalendar? = event.calendar
            let calTitle = ekCalendar?.title ?? "Calendar"

            let attendeeNames: [String] = (event.attendees ?? []).compactMap { participant in
                if participant.isCurrentUser { return nil }
                let raw = (participant.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { return raw }
                return nil
            }

            let videoURL = Self.extractVideoMeetingURL(
                url: event.url,
                location: event.location,
                notes: event.notes
            )
            let totalParticipants = attendeeNames.count + ((event.attendees?.contains(where: \.isCurrentUser) == true) ? 1 : 0)
            let smart = Self.isSmartMeeting(
                isAllDay: event.isAllDay,
                attendeeCount: totalParticipants,
                videoURL: videoURL
            )

            results.append(
                CalendarMeetingEvent(
                    id: occurrenceID,
                    title: finalTitle,
                    startDate: start,
                    endDate: end,
                    isAllDay: event.isAllDay,
                    calendarTitle: calTitle,
                    attendeeNames: attendeeNames,
                    videoURL: videoURL,
                    isSmartMeeting: smart
                )
            )
        }

        return results.sorted { $0.startDate < $1.startDate }
    }

    private func startTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAuthorizationAndEvents()
            }
        }
    }

    nonisolated public static func isCalendarAuthorized() -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            return status == .fullAccess
        } else {
            return status == .authorized
        }
    }

    // MARK: - Pure Unit-Testable Static Helpers

    nonisolated public static func isExcludedCalendar(title: String, isBirthdayOrSubscription: Bool) -> Bool {
        if isBirthdayOrSubscription { return true }
        let lower = title.lowercased()
        return lower.contains("holiday")
            || lower.contains("birthday")
            || lower.contains("siri suggestions")
    }

    nonisolated public static func extractVideoMeetingURL(url: URL?, location: String?, notes: String?) -> URL? {
        if let url, isSupportedVideoURL(url) {
            return url
        }

        let candidates = [location, notes].compactMap { $0 }
        for text in candidates where !text.isEmpty {
            if let found = firstHTTPSURL(in: text), isSupportedVideoURL(found) {
                return found
            }
        }
        return nil
    }

    nonisolated private static func isSupportedVideoURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return false
        }
        guard let host = url.host?.lowercased() else {
            return false
        }
        return supportedVideoHosts.contains { allowed in
            host == allowed || host.hasSuffix(".\(allowed)")
        }
    }

    nonisolated private static func firstHTTPSURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            if let url = match.url, isSupportedVideoURL(url) {
                return url
            }
        }
        return nil
    }

    nonisolated public static func isSmartMeeting(isAllDay: Bool, attendeeCount: Int, videoURL: URL?) -> Bool {
        if isAllDay { return false }
        return videoURL != nil || attendeeCount >= 2
    }

    nonisolated public static func formattedSessionTitle(for event: CalendarMeetingEvent) -> String {
        let baseTitle = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = baseTitle.isEmpty ? "Meeting" : baseTitle
        let names = event.attendeeNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else { return title }

        if names.count <= 2 {
            return "\(title) (\(names.joined(separator: ", ")))"
        }
        let extra = names.count - 2
        return "\(title) (\(names[0]), \(names[1]) +\(extra))"
    }

    nonisolated public static func activeOrImminentMeeting(
        in events: [CalendarMeetingEvent],
        at now: Date = Date(),
        leadMinutes: TimeInterval = 1.5
    ) -> CalendarMeetingEvent? {
        let leadSeconds = leadMinutes * 60.0
        let eligible = events
            .filter { $0.isSmartMeeting && !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }

        if let active = eligible.first(where: { $0.startDate <= now }) {
            return active
        }
        return eligible.first(where: { $0.startDate.timeIntervalSince(now) <= leadSeconds })
    }

    nonisolated public static func nextUpcomingMeeting(
        in events: [CalendarMeetingEvent],
        at now: Date = Date()
    ) -> CalendarMeetingEvent? {
        events
            .filter { !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }
            .first
    }
}
