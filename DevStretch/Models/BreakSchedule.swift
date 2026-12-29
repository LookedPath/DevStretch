import Foundation

struct BreakWindow: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var isEnabled: Bool
    var startHour: Int
    var startMinute: Int
    var endHour: Int
    var endMinute: Int

    init(
        id: UUID = UUID(),
        name: String = "Lunch Break",
        isEnabled: Bool = false,
        startHour: Int = 12,
        startMinute: Int = 30,
        endHour: Int = 13,
        endMinute: Int = 30
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.startHour = max(0, min(23, startHour))
        self.startMinute = max(0, min(59, startMinute))
        self.endHour = max(0, min(23, endHour))
        self.endMinute = max(0, min(59, endMinute))
    }

    var startMinutesFromMidnight: Int {
        startHour * 60 + startMinute
    }

    var endMinutesFromMidnight: Int {
        endHour * 60 + endMinute
    }

    var formattedStartTime: String {
        String(format: "%02d:%02d", startHour, startMinute)
    }

    var formattedEndTime: String {
        String(format: "%02d:%02d", endHour, endMinute)
    }

    /// Returns true if `date` falls within `[start, end)` in the given calendar's local time.
    /// Supports both same-day windows (e.g. 12:30–13:30) and overnight windows (e.g. 18:00–08:30).
    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled else { return false }
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else {
            return false
        }

        let current = hour * 60 + minute
        let start = startMinutesFromMidnight
        let end = endMinutesFromMidnight

        guard start != end else { return false }

        if start < end {
            return current >= start && current < end
        } else {
            return current >= start || current < end
        }
    }

    func startDate(referenceDate: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: startHour, minute: startMinute, second: 0, of: referenceDate) ?? referenceDate
    }

    func endDate(referenceDate: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: endHour, minute: endMinute, second: 0, of: referenceDate) ?? referenceDate
    }

    mutating func updateStart(from date: Date, calendar: Calendar = .current) {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        startHour = comps.hour ?? startHour
        startMinute = comps.minute ?? startMinute
    }

    mutating func updateEnd(from date: Date, calendar: Calendar = .current) {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        endHour = comps.hour ?? endHour
        endMinute = comps.minute ?? endMinute
    }

    static let defaultLunchBreak = BreakWindow(
        name: "Lunch Break",
        isEnabled: false,
        startHour: 12,
        startMinute: 30,
        endHour: 13,
        endMinute: 30
    )
}

extension BreakWindow {
    var ranges: [Range<Int>] {
        let a = startMinutesFromMidnight, b = endMinutesFromMidnight
        guard isEnabled, a != b else { return [] }
        return a < b ? [a..<b] : [a..<1440, 0..<b].filter { !$0.isEmpty }
    }
}

extension Array where Element == BreakWindow {
    var hasOverlap: Bool {
        let ranges = flatMap(\.ranges).sorted { $0.lowerBound < $1.lowerBound }
        return zip(ranges, ranges.dropFirst()).contains { $0.overlaps($1) }
    }

    func nextBoundary(after now: Date, calendar: Calendar) -> Date? {
        let minutes = flatMap(\.ranges).flatMap { [$0.lowerBound, $0.upperBound % 1440] }
        return Set(minutes).compactMap {
            calendar.nextDate(after: now, matching: DateComponents(hour: $0 / 60, minute: $0 % 60, second: 0),
                              matchingPolicy: .nextTime)
        }.min()
    }
}

struct WorkingHoursWindow: Codable, Equatable, Sendable {
    var isEnabled: Bool
    var startHour: Int
    var startMinute: Int
    var endHour: Int
    var endMinute: Int

    init(
        isEnabled: Bool = false,
        startHour: Int = 9,
        startMinute: Int = 0,
        endHour: Int = 18,
        endMinute: Int = 0
    ) {
        self.isEnabled = isEnabled
        self.startHour = max(0, min(23, startHour))
        self.startMinute = max(0, min(59, startMinute))
        self.endHour = max(0, min(23, endHour))
        self.endMinute = max(0, min(59, endMinute))
    }

    static let defaultWorkingHours = WorkingHoursWindow()

    var startMinutesFromMidnight: Int {
        startHour * 60 + startMinute
    }

    var endMinutesFromMidnight: Int {
        endHour * 60 + endMinute
    }

    var formattedStartTime: String {
        String(format: "%02d:%02d", startHour, startMinute)
    }

    var formattedEndTime: String {
        String(format: "%02d:%02d", endHour, endMinute)
    }

    var isValidRange: Bool {
        startMinutesFromMidnight != endMinutesFromMidnight
    }

    /// Returns true if `date` falls within `[start, end)` in the given calendar's local time.
    /// When disabled or when start equals end, the restriction is inactive and this returns true.
    /// Supports both same-day windows (e.g. 09:00–18:00) and overnight shifts (e.g. 22:00–06:00).
    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled, isValidRange else { return true }
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else {
            return true
        }

        let current = hour * 60 + minute
        let start = startMinutesFromMidnight
        let end = endMinutesFromMidnight

        if start < end {
            return current >= start && current < end
        } else {
            return current >= start || current < end
        }
    }

    func startDate(referenceDate: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: startHour, minute: startMinute, second: 0, of: referenceDate) ?? referenceDate
    }

    func endDate(referenceDate: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: endHour, minute: endMinute, second: 0, of: referenceDate) ?? referenceDate
    }

    mutating func updateStart(from date: Date, calendar: Calendar = .current) {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        startHour = comps.hour ?? startHour
        startMinute = comps.minute ?? startMinute
    }

    mutating func updateEnd(from date: Date, calendar: Calendar = .current) {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        endHour = comps.hour ?? endHour
        endMinute = comps.minute ?? endMinute
    }

    func nextBoundary(after now: Date, calendar: Calendar) -> Date? {
        guard isEnabled, isValidRange else { return nil }
        return [startMinutesFromMidnight, endMinutesFromMidnight].compactMap {
            calendar.nextDate(after: now, matching: DateComponents(hour: $0 / 60, minute: $0 % 60, second: 0),
                              matchingPolicy: .nextTime)
        }.min()
    }
}

/// Pure scheduling rules shared by countdown ticks, wake and settings changes.
struct ReminderSchedule {
    let days: Set<Int>
    let workingHours: WorkingHoursWindow
    let breaks: [BreakWindow]
    let calendar: Calendar

    init(
        days: Set<Int>,
        workingHours: WorkingHoursWindow = .defaultWorkingHours,
        breaks: [BreakWindow],
        calendar: Calendar
    ) {
        self.days = days
        self.workingHours = workingHours
        self.breaks = breaks
        self.calendar = calendar
    }

    func activeBreak(at date: Date) -> BreakWindow? {
        breaks.first { $0.contains(date, calendar: calendar) }
    }

    func isWorkingDay(_ date: Date) -> Bool {
        days.contains(calendar.component(.weekday, from: date))
    }

    func isWithinWorkingHours(_ date: Date) -> Bool {
        workingHours.contains(date, calendar: calendar)
    }

    func nextChange(after date: Date, pauseEnd: Date?) -> Date? {
        let midnight = days.count == 7 ? nil : calendar.dateInterval(of: .day, for: date)?.end
        let boundary = breaks.nextBoundary(after: date, calendar: calendar)
        let whBoundary = workingHours.nextBoundary(after: date, calendar: calendar)
        return [boundary, whBoundary, midnight, pauseEnd].compactMap { $0 }.min()
    }

    static let unattendedResetInterval: TimeInterval = 6 * 3600

    /// A sleep or shutdown can cross an entire break, non-working day, or overnight gap without a timer callback.
    func crossedTimeOff(from start: Date, to end: Date) -> Bool {
        let elapsed = end.timeIntervalSince(start)
        guard elapsed >= 60 else { return false }
        if elapsed >= Self.unattendedResetInterval { return true }
        if let boundary = breaks.nextBoundary(after: start, calendar: calendar), boundary <= end {
            return true
        }
        if let whBoundary = workingHours.nextBoundary(after: start, calendar: calendar), whBoundary <= end {
            return true
        }
        guard days.count < 7 else { return false }
        var day = start
        for _ in 0..<7 {
            guard let next = calendar.dateInterval(of: .day, for: day)?.end, next <= end else { break }
            if !isWorkingDay(next) { return true }
            day = next
        }
        return false
    }
}
