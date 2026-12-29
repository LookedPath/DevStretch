import AppKit
import Combine
import Foundation

enum AppWorkflowState: String, Equatable, Sendable {
    case offWork = "OFF_WORK"
    case paused
    case countdown = "COUNTDOWN"
    case awaitingUser = "AWAITING_USER"
    case inSession = "IN_SESSION"
}

struct DailyStretchSummary: Identifiable, Equatable, Sendable {
    var id: Date { day }
    let day: Date
    let completed: Int
    let skipped: Int
    let isWorkDay: Bool
}

@MainActor
final class AppStateMachine: ObservableObject {
    // Checkpoint the schedule only when it changes. A manual exercise leaves the
    // preceding reminder intact until the routine finishes or is snoozed.
    private struct SavedReminder: Codable {
        enum Phase: Codable {
            case countdown(deadline: Date, length: TimeInterval, isSnooze: Bool?)
            case paused(remaining: TimeInterval, until: Date?)
            case due
        }
        let phase: Phase
        let savedAt: Date
    }

    private static let reminderKey = "savedReminder.v1"
    private var pendingRestore: SavedReminder?
    private var isSnoozing: Bool = false
    private var lastPublishedMenuText: String = ""
    private var nextRepeatReminderDate: Date?
    private var suppressedBannerForHold: Bool = false

    static let workGatewayDefaultsKey = "workGatewayIP"
    static let allowAnyNetworkDefaultsKey = "allowAnyNetwork"
    static let workingHoursDefaultsKey = "workingHours"
    static let intervalMinutesDefaultsKey = "intervalMinutes"
    static let breakWindowsDefaultsKey = "breakWindows"
    @Published var repeatReminderEnabled: Bool {
        didSet {
            defaults.set(repeatReminderEnabled, forKey: "repeatReminderEnabled")
            guard state == .awaitingUser else { return }
            if repeatReminderEnabled, activeHoldReason == nil {
                nextRepeatReminderDate = clock().addingTimeInterval(TimeInterval(repeatReminderMinutes * 60))
            } else if !repeatReminderEnabled {
                nextRepeatReminderDate = nil
            }
            updateTimerLifecycle()
        }
    }
    @Published var repeatReminderMinutes: Int {
        didSet {
            let clamped = max(1, min(60, repeatReminderMinutes))
            if repeatReminderMinutes != clamped {
                repeatReminderMinutes = clamped
                return
            }
            defaults.set(clamped, forKey: "repeatReminderMinutes")
            guard state == .awaitingUser, repeatReminderEnabled, activeHoldReason == nil, oldValue != clamped else { return }
            let nowDate = clock()
            let delta = TimeInterval((clamped - oldValue) * 60)
            if let existing = nextRepeatReminderDate {
                nextRepeatReminderDate = max(nowDate.addingTimeInterval(1), existing.addingTimeInterval(delta))
            } else {
                nextRepeatReminderDate = nowDate.addingTimeInterval(TimeInterval(clamped * 60))
            }
            updateTimerLifecycle()
        }
    }
    @Published var holdDuringMeetings: Bool {
        didSet {
            defaults.set(holdDuringMeetings, forKey: "holdDuringMeetings")
            if isAtWork { evaluateTick() }
        }
    }
    @Published var holdDuringScreenSharing: Bool {
        didSet {
            defaults.set(holdDuringScreenSharing, forKey: "holdDuringScreenSharing")
            if isAtWork { evaluateTick() }
        }
    }
    @Published var holdDuringFocus: Bool {
        didSet {
            defaults.set(holdDuringFocus, forKey: "holdDuringFocus")
            if isAtWork { evaluateTick() }
        }
    }
    @Published var snoozeMinutes: Int {
        didSet {
            let clamped = max(1, min(120, snoozeMinutes))
            if snoozeMinutes != clamped {
                snoozeMinutes = clamped
                return
            }
            defaults.set(clamped, forKey: "snoozeMinutes")
            if state == .countdown, isSnoozing, oldValue != clamped, let deadline = targetFireDate {
                now = clock()
                let delta = TimeInterval((clamped - oldValue) * 60)
                countdownLength = max(60, countdownLength + delta)
                let adjusted = deadline.addingTimeInterval(delta)
                targetFireDate = adjusted
                if now >= adjusted {
                    evaluateTick()
                } else {
                    saveReminder()
                    updateTimerLifecycle()
                    publishMenuCountdownIfNeeded()
                }
            }
        }
    }
    @Published var workDays: Set<Int> {
        didSet {
            defaults.set(Array(workDays), forKey: "workDays")
            evaluateNetworkStatus(currentGateway: lastKnownGateway)
        }
    }
    @Published var idleEnabled: Bool {
        didSet {
            defaults.set(idleEnabled, forKey: "idleEnabled")
            if !idleEnabled { idleSince = nil }
        }
    }
    @Published var recordHistory: Bool {
        didSet { defaults.set(recordHistory, forKey: "recordHistory") }
    }
    @Published private(set) var history: [Date] {
        didSet { defaults.set(history, forKey: "completionHistory") }
    }
    @Published private(set) var skippedHistory: [Date] {
        didSet { defaults.set(skippedHistory, forKey: "skippedHistory") }
    }
    @Published private(set) var pauseEnd: Date? {
        didSet { defaults.set(pauseEnd, forKey: "pauseEnd") }
    }
    private var pausedIndefinitely: Bool {
        didSet { defaults.set(pausedIndefinitely, forKey: "pausedIndefinitely") }
    }
    private var idleSince: Date?
    private let idleSeconds: () -> TimeInterval
    private let activeHolds: () -> Set<ReminderHoldReason>
    private var holdSnapshot: Set<ReminderHoldReason> = []
    var isIdle: Bool { idleSince != nil && state == .countdown }

    private func refreshHoldSnapshot() {
        holdSnapshot = isAtWork ? activeHolds() : []
    }

    var activeHoldReason: ReminderHoldReason? {
        if holdDuringScreenSharing, holdSnapshot.contains(.screenSharing) { return .screenSharing }
        if holdDuringMeetings, holdSnapshot.contains(.meeting) { return .meeting }
        if holdDuringFocus, holdSnapshot.contains(.focusMode) { return .focusMode }
        return nil
    }

    var isReminderHeld: Bool {
        guard isAtWork, state == .countdown || state == .awaitingUser, activeHoldReason != nil else { return false }
        if state == .awaitingUser { return true }
        return state == .countdown && !isReconnecting && !isIdle && remainingSeconds <= 0
    }

    func clearHistory() {
        history = []
        skippedHistory = []
    }

    var todayCompletedCount: Int {
        let today = calendar.startOfDay(for: clock())
        return history.reduce(0) { $0 + (calendar.isDate($1, inSameDayAs: today) ? 1 : 0) }
    }

    var completionRatePercentage: Int? {
        let total = history.count + skippedHistory.count
        guard total > 0 else { return nil }
        return Int((Double(history.count) / Double(total) * 100.0).rounded())
    }

    var currentStreak: Int {
        let completedDays = Set(history.map { calendar.startOfDay(for: $0) })
        guard !completedDays.isEmpty else { return 0 }
        let today = calendar.startOfDay(for: clock())
        var streak = 0
        var day = today
        for offset in 0..<3650 {
            if completedDays.contains(day) {
                streak += 1
            } else if offset > 0 && schedule.isWorkingDay(day) {
                break
            }
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = calendar.startOfDay(for: previous)
        }
        return streak
    }

    var longestStreak: Int {
        let completedDays = Set(history.map { calendar.startOfDay(for: $0) })
        guard let earliest = completedDays.min() else { return 0 }
        let today = calendar.startOfDay(for: clock())
        var best = 0
        var run = 0
        var day = earliest
        var steps = 0
        while day <= today && steps < 3650 {
            steps += 1
            if completedDays.contains(day) {
                run += 1
                if run > best { best = run }
            } else if schedule.isWorkingDay(day) {
                run = 0
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
        }
        return best
    }

    func recentActivity(days: Int = 14) -> [DailyStretchSummary] {
        let count = max(1, days)
        let today = calendar.startOfDay(for: clock())
        let completedByDay = Dictionary(grouping: history) { calendar.startOfDay(for: $0) }
        let skippedByDay = Dictionary(grouping: skippedHistory) { calendar.startOfDay(for: $0) }
        return (0..<count).reversed().compactMap { offset in
            guard let rawDay = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let day = calendar.startOfDay(for: rawDay)
            return DailyStretchSummary(
                day: day,
                completed: completedByDay[day]?.count ?? 0,
                skipped: skippedByDay[day]?.count ?? 0,
                isWorkDay: schedule.isWorkingDay(day)
            )
        }
    }

    var dailyHistory: [(day: Date, count: Int)] {
        let grouped = Dictionary(grouping: history) { calendar.startOfDay(for: $0) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]?.count ?? 0) }
    }

    var allDailyActivity: [DailyStretchSummary] {
        let completedByDay = Dictionary(grouping: history) { calendar.startOfDay(for: $0) }
        let skippedByDay = Dictionary(grouping: skippedHistory) { calendar.startOfDay(for: $0) }
        let allDays = Set(completedByDay.keys).union(skippedByDay.keys)
        return allDays.sorted(by: >).map { day in
            DailyStretchSummary(
                day: day,
                completed: completedByDay[day]?.count ?? 0,
                skipped: skippedByDay[day]?.count ?? 0,
                isWorkDay: schedule.isWorkingDay(day)
            )
        }
    }

    @Published private(set) var state: AppWorkflowState = .offWork
    @Published private(set) var targetFireDate: Date?
    private(set) var now: Date = Date()
    var isPaused: Bool { state == .paused }
    private var previousState: AppWorkflowState = .offWork
    private var previousPauseEnd: Date?
    private var previousDeadline: Date?
    @Published private(set) var sessionRoutine = RoutineDocument.fallback
    var routine: RoutineDocument { state == .inSession ? sessionRoutine : routineStore.activeRoutine }
    @Published private(set) var currentExerciseIndex: Int = 0
    @Published private(set) var isOnWorkNetwork: Bool = false
    private static let reconnectionGrace: TimeInterval = 30
    @Published private(set) var reconnectUntil: Date?
    var isReconnecting: Bool { reconnectUntil != nil }
    @Published private(set) var activeBreak: BreakWindow?
    @Published private(set) var isAtWork: Bool = false

    @Published private(set) var requiredInterfaces: [String: String] {
        didSet {
            defaults.set(requiredInterfaces, forKey: "gatewayInterfaces")
            evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP, allowReconnection: false)
        }
    }

    @Published private(set) var requiredMACs: [String: String] {
        didSet {
            defaults.set(requiredMACs, forKey: "gatewayMACs")
            evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP, allowReconnection: false)
        }
    }

    func restrictToCurrentInterface(_ gateway: String, enabled: Bool) {
        requiredInterfaces[gateway] = enabled ? networkMonitor.interfaceName : nil
    }

    func restrictToCurrentMAC(_ gateway: String, enabled: Bool) {
        requiredMACs[gateway] = enabled ? networkMonitor.gatewayMAC.flatMap(NetworkMonitor.normalizeMAC) : nil
    }

    @Published private(set) var gateways: [String] {
        didSet {
            defaults.set(gateways, forKey: "workGateways")
            defaults.set(workGatewayIP, forKey: Self.workGatewayDefaultsKey)
            evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP, allowReconnection: false)
        }
    }
    var workGatewayIP: String { gateways.first ?? "" }

    func addGateway(_ value: String) {
        let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !gateways.contains(address) else { return }
        gateways.append(address)
    }

    func removeGateway(_ value: String) {
        gateways.removeAll { $0 == value }
        requiredInterfaces[value] = nil
        requiredMACs[value] = nil
    }

    @Published var intervalMinutes: Int {
        didSet {
            let clamped = max(1, min(240, intervalMinutes))
            if intervalMinutes != clamped {
                intervalMinutes = clamped
                return
            }
            defaults.set(clamped, forKey: Self.intervalMinutesDefaultsKey)
            if state == .countdown, !isSnoozing, oldValue != clamped, let deadline = targetFireDate {
                now = clock()
                let delta = TimeInterval((clamped - oldValue) * 60)
                countdownLength = max(60, countdownLength + delta)
                let adjusted = deadline.addingTimeInterval(delta)
                targetFireDate = adjusted
                if now >= adjusted {
                    evaluateTick()
                } else {
                    saveReminder()
                    updateTimerLifecycle()
                    publishMenuCountdownIfNeeded()
                }
            }
        }
    }

    @Published var allowAnyNetwork: Bool {
        didSet {
            defaults.set(allowAnyNetwork, forKey: Self.allowAnyNetworkDefaultsKey)
            evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP, allowReconnection: false)
        }
    }

    @Published var workingHours: WorkingHoursWindow {
        didSet {
            if let encoded = try? JSONEncoder().encode(workingHours) {
                defaults.set(encoded, forKey: Self.workingHoursDefaultsKey)
            }
            evaluateNetworkStatus(currentGateway: lastKnownGateway)
        }
    }

    @Published var breakWindows: [BreakWindow] {
        didSet {
            if let encoded = try? JSONEncoder().encode(breakWindows) {
                defaults.set(encoded, forKey: Self.breakWindowsDefaultsKey)
            }
            evaluateNetworkStatus(currentGateway: lastKnownGateway)
        }
    }

    var onPresentSessionWindow: (() -> Void)?
    var onCloseSessionWindow: (() -> Void)?

    let routineStore: RoutineStore
    private let networkMonitor: NetworkMonitoring
    private let notificationManager: ReminderNotificationSending
    private let defaults: UserDefaults
    private let calendar: Calendar
    private let clock: () -> Date

    private var schedule: ReminderSchedule {
        ReminderSchedule(days: workDays, workingHours: workingHours, breaks: breakWindows, calendar: calendar)
    }
    private var lastCountdownCheck: Date?
    private var tickTimer: Timer?
    private var pausedRemainingSeconds: TimeInterval?
    private var lastKnownGateway: String?
    private var liveTimersEnabled: Bool = true
    private var cancellables = Set<AnyCancellable>()

    init(
        routineStore: RoutineStore,
        networkMonitor: NetworkMonitoring,
        notificationManager: ReminderNotificationSending,
        defaults: UserDefaults = .standard,
        calendar: Calendar = .autoupdatingCurrent,
        enableLiveTimers: Bool = true,
        idleSeconds: @escaping () -> TimeInterval = {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: ~UInt32(0))!)
        },
        activeHolds: (() -> Set<ReminderHoldReason>)? = nil,
        clock: @escaping () -> Date = { Date() }
    ) {
        self.routineStore = routineStore
        self.networkMonitor = networkMonitor
        self.notificationManager = notificationManager
        self.defaults = defaults
        self.calendar = calendar
        self.clock = clock
        self.idleSeconds = idleSeconds
        self.activeHolds = activeHolds ?? (enableLiveTimers ? { SystemActivityDetector.shared.activeReasons() } : { [] })
        let snooze = defaults.integer(forKey: "snoozeMinutes")
        snoozeMinutes = (1...120).contains(snooze) ? snooze : 10
        let repeatMins = defaults.integer(forKey: "repeatReminderMinutes")
        repeatReminderMinutes = (1...60).contains(repeatMins) ? repeatMins : 10
        repeatReminderEnabled = defaults.bool(forKey: "repeatReminderEnabled")
        holdDuringMeetings = defaults.object(forKey: "holdDuringMeetings") as? Bool ?? true
        holdDuringScreenSharing = defaults.object(forKey: "holdDuringScreenSharing") as? Bool ?? true
        holdDuringFocus = defaults.object(forKey: "holdDuringFocus") as? Bool ?? true
        workDays = Set(defaults.array(forKey: "workDays") as? [Int] ?? Array(1...7))
        idleEnabled = defaults.bool(forKey: "idleEnabled")
        recordHistory = defaults.bool(forKey: "recordHistory")
        history = defaults.array(forKey: "completionHistory") as? [Date] ?? []
        skippedHistory = defaults.array(forKey: "skippedHistory") as? [Date] ?? []
        pauseEnd = defaults.object(forKey: "pauseEnd") as? Date
        pausedIndefinitely = defaults.bool(forKey: "pausedIndefinitely")

        let storedGateway = defaults.string(forKey: Self.workGatewayDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let storedInterval = defaults.integer(forKey: Self.intervalMinutesDefaultsKey)

        self.allowAnyNetwork = defaults.bool(forKey: Self.allowAnyNetworkDefaultsKey)
        if let data = defaults.data(forKey: Self.workingHoursDefaultsKey),
           let decoded = try? JSONDecoder().decode(WorkingHoursWindow.self, from: data) {
            self.workingHours = decoded
        } else {
            self.workingHours = .defaultWorkingHours
        }

        if let data = defaults.data(forKey: Self.breakWindowsDefaultsKey),
           let decoded = try? JSONDecoder().decode([BreakWindow].self, from: data),
           !decoded.isEmpty {
            self.breakWindows = decoded
        } else {
            self.breakWindows = [.defaultLunchBreak]
        }

        requiredInterfaces = defaults.dictionary(forKey: "gatewayInterfaces") as? [String: String] ?? [:]
        requiredMACs = defaults.dictionary(forKey: "gatewayMACs") as? [String: String] ?? [:]
        gateways = defaults.stringArray(forKey: "workGateways") ?? (storedGateway.isEmpty ? [] : [storedGateway])
        self.intervalMinutes = storedInterval > 0 ? min(240, storedInterval) : 60
        self.now = clock()
        self.lastKnownGateway = networkMonitor.currentGatewayIP

        if let data = defaults.data(forKey: Self.reminderKey) {
            pendingRestore = try? JSONDecoder().decode(SavedReminder.self, from: data)
        }
        bindObservers(enableLiveTimers: enableLiveTimers)
        evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP)
        if state == .offWork || state == .paused { notificationManager.clearReminderNotifications() }
        refreshHoldSnapshot()
    }

    deinit {
        tickTimer?.invalidate()
    }

    // MARK: - Derived Presentation Properties

    var isOnScheduledBreak: Bool {
        isOnWorkNetwork && activeBreak != nil
    }

    var needsNetworkSetup: Bool {
        !allowAnyNetwork && workGatewayIP.isEmpty
    }

    var isOutsideWorkingHours: Bool {
        isOnWorkNetwork && schedule.isWorkingDay(now) && !schedule.isWithinWorkingHours(now)
    }

    @Published private(set) var countdownLength: TimeInterval = 3600

    func extendCountdown(minutes: Int = 10) {
        guard state == .countdown, let deadline = targetFireDate else { return }
        let added = TimeInterval(max(1, min(120, minutes)) * 60)
        countdownLength += added
        targetFireDate = deadline.addingTimeInterval(added)
        saveReminder()
        updateTimerLifecycle()
        publishMenuCountdownIfNeeded()
    }

    var remainingSeconds: TimeInterval {
        remainingSeconds(at: now)
    }

    func remainingSeconds(at referenceDate: Date) -> TimeInterval {
        if isPaused { return pausedRemainingSeconds ?? TimeInterval(intervalMinutes * 60) }
        guard state == .countdown, let targetFireDate else { return 0 }
        return max(0, targetFireDate.timeIntervalSince(referenceDate))
    }

    // MARK: - Break Schedule Helpers

    func addBreakWindow() {
        let nextIndex = breakWindows.count + 1
        let window = BreakWindow(
            name: breakWindows.isEmpty ? "Lunch Break" : "Break \(nextIndex)",
            isEnabled: false,
            startHour: breakWindows.isEmpty ? 12 : 15,
            startMinute: breakWindows.isEmpty ? 30 : 0,
            endHour: breakWindows.isEmpty ? 13 : 15,
            endMinute: breakWindows.isEmpty ? 30 : 30
        )
        breakWindows.append(window)
    }

    func removeBreakWindow(id: UUID) {
        breakWindows.removeAll { $0.id == id }
        if breakWindows.isEmpty {
            breakWindows = [.defaultLunchBreak]
        }
    }

    // MARK: - User & System Actions

    func useCurrentGatewayAsWorkIP() {
        networkMonitor.refreshNow()
        if let gateway = networkMonitor.currentGatewayIP, !gateway.isEmpty {
            let trimmed = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
            if let mac = networkMonitor.gatewayMAC.flatMap(NetworkMonitor.normalizeMAC) {
                requiredMACs[trimmed] = mac
            }
            addGateway(trimmed)
        }
    }

    var canSnooze: Bool {
        guard isAtWork else { return false }
        switch state {
        case .awaitingUser:
            return true
        case .countdown:
            return isReminderHeld
        case .inSession:
            if previousState == .awaitingUser { return true }
            if previousState == .countdown, let previousDeadline, previousDeadline <= clock() {
                return true
            }
            return false
        default:
            return false
        }
    }

    func startSessionNow() {
        guard state != .inSession else {
            onPresentSessionWindow?()
            return
        }
        previousState = state
        previousPauseEnd = pauseEnd
        previousDeadline = targetFireDate
        sessionRoutine = routineStore.activeRoutine
        targetFireDate = nil
        nextRepeatReminderDate = nil
        suppressedBannerForHold = false
        currentExerciseIndex = 0
        notificationManager.clearReminderNotifications()
        state = .inSession
        updateTimerLifecycle()
        onPresentSessionWindow?()
    }

    func snooze(minutes: Int? = nil) {
        guard canSnooze else { return }
        let duration = max(1, min(120, minutes ?? snoozeMinutes))
        if state == .inSession { onCloseSessionWindow?() }
        startCountdown(durationSeconds: TimeInterval(duration * 60), isSnooze: true)
    }

    func skip() {
        guard canSnooze else { return }
        if recordHistory { skippedHistory = Array((skippedHistory + [clock()]).suffix(1000)) }
        if state == .inSession { onCloseSessionWindow?() }
        startCountdown(durationSeconds: TimeInterval(intervalMinutes * 60), isSnooze: false)
    }

    func cancelSessionEarly() {
        guard state == .inSession else { return }
        onCloseSessionWindow?()
        handleSessionWindowClosedEarly()
    }

    func pause(minutes: Int? = nil, untilTomorrow: Bool = false) {
        guard state == .countdown || state == .awaitingUser || state == .paused else { return }
        now = clock()
        let newPauseEnd = untilTomorrow ? calendar.dateInterval(of: .day, for: now)?.end
            : minutes.map { now.addingTimeInterval(Double(max(1, min(1440, $0))) * 60) }
        if state == .paused {
            pauseEnd = newPauseEnd
            pausedIndefinitely = (newPauseEnd == nil)
            saveReminder()
            updateTimerLifecycle()
            return
        }
        pauseEnd = newPauseEnd
        togglePause()
    }

    func resume() {
        guard isPaused else { return }
        togglePause()
    }

    func perform(
        _ command: AutomationCommand,
        onSetFocusHold: ((Bool) -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil
    ) {
        switch command {
        case .start:
            startSessionNow()
        case let .snooze(minutes):
            snooze(minutes: minutes)
        case .skip:
            skip()
        case let .extend(minutes):
            extendCountdown(minutes: minutes)
        case let .pause(minutes, untilTomorrow):
            pause(minutes: minutes, untilTomorrow: untilTomorrow)
        case .resume:
            resume()
        case .togglePause:
            togglePause()
        case let .setFocusHold(held):
            onSetFocusHold?(held)
            if isAtWork { evaluateTick() }
        case .openSettings:
            onOpenSettings?()
        }
    }

    func togglePause() {
        guard isAtWork else { return }
        if isPaused {
            pauseEnd = nil
            pausedIndefinitely = false
            startCountdown(durationSeconds: pausedRemainingSeconds ?? TimeInterval(intervalMinutes * 60))
        } else if state == .countdown || state == .awaitingUser {
            now = clock()
            pausedRemainingSeconds = state == .countdown ? max(1, remainingSeconds) : TimeInterval(intervalMinutes * 60)
            pausedIndefinitely = (pauseEnd == nil)
            isSnoozing = false
            nextRepeatReminderDate = nil
            suppressedBannerForHold = false
            targetFireDate = nil
            notificationManager.clearReminderNotifications()
            state = .paused
            saveReminder()
            updateTimerLifecycle()
        }
    }

    func markCurrentExerciseComplete() {
        guard state == .inSession else { return }
        let total = routine.exercises.count

        if currentExerciseIndex + 1 < total {
            currentExerciseIndex += 1
        } else {
            completeFullSession()
        }
    }

    func goToPreviousExercise() {
        guard state == .inSession, currentExerciseIndex > 0 else { return }
        currentExerciseIndex -= 1
    }

    /// Called if the user manually closes the popup window before completing the final exercise.
    /// Restore the previous reminder deadline, pause or due state.
    func handleSessionWindowClosedEarly() {
        guard state == .inSession else { return }
        guard isAtWork else { transitionToOffWork(); return }
        switch previousState {
        case .paused:
            if let end = previousPauseEnd, end <= clock() {
                startCountdown(durationSeconds: pausedRemainingSeconds ?? TimeInterval(intervalMinutes * 60))
            } else {
                state = .paused
            }
        case .countdown:
            state = .countdown
            targetFireDate = previousDeadline
            evaluateTick()
        case .offWork:
            if pauseEnd != nil || pausedIndefinitely {
                state = .paused
                saveReminder()
            } else {
                startCountdown(durationSeconds: TimeInterval(intervalMinutes * 60))
            }
        default:
            state = .awaitingUser
        }
        updateTimerLifecycle()
    }

    func handleWake() {
        networkMonitor.refreshNow()
        // Reuse the 30s reconnection grace so brief Wi-Fi reassociation after sleep keeps the countdown.
        evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP, allowReconnection: true)
        evaluateTick()
    }

    /// Evaluates wall-clock progress against `targetFireDate` and scheduled break windows.
    /// Safe across Mac sleep/wake cycles.
    func evaluateTick() {
        now = clock()
        defer {
            publishMenuCountdownIfNeeded()
            if liveTimersEnabled { updateTimerLifecycle() }
        }

        // Check if we just entered or exited a scheduled break window while on the work network.
        if isReconnecting {
            networkMonitor.refreshNow()
            evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP, updateTimestamp: false)
        } else {
            evaluateNetworkStatus(currentGateway: lastKnownGateway, updateTimestamp: false)
        }
        refreshHoldSnapshot()

        guard (state == .countdown || state == .awaitingUser), isAtWork, !isReconnecting else { return }
        let lastCheck = lastCountdownCheck
        lastCountdownCheck = now
        if let lastCheck, schedule.crossedTimeOff(from: lastCheck, to: now) {
            startCountdown(durationSeconds: TimeInterval(intervalMinutes * 60))
            return
        }

        if state == .awaitingUser {
            if activeHoldReason != nil {
                if !suppressedBannerForHold {
                    suppressedBannerForHold = true
                    nextRepeatReminderDate = nil
                    notificationManager.clearReminderNotifications()
                }
                return
            }
            if suppressedBannerForHold {
                suppressedBannerForHold = false
                nextRepeatReminderDate = repeatReminderEnabled
                    ? now.addingTimeInterval(TimeInterval(repeatReminderMinutes * 60))
                    : nil
                notificationManager.sendReminderNotification(duration: routine.durationLabel)
                return
            }
            if repeatReminderEnabled, let repeatAt = nextRepeatReminderDate, now >= repeatAt {
                if idleEnabled && idleSeconds() >= 300 {
                    nextRepeatReminderDate = now.addingTimeInterval(60)
                    return
                }
                nextRepeatReminderDate = now.addingTimeInterval(TimeInterval(repeatReminderMinutes * 60))
                notificationManager.sendReminderNotification(duration: routine.durationLabel)
            }
            return
        }

        guard let targetFireDate else { return }
        if idleEnabled {
            let idle = idleSeconds()
            if idle >= 300 {
                if idleSince == nil { idleSince = now }
                return
            }
            if idleSince != nil {
                idleSince = nil
                startCountdown(durationSeconds: TimeInterval(intervalMinutes * 60))
                return
            }
        }

        if now >= targetFireDate {
            // A timer may be delivered before the workspace wake notification.
            if liveTimersEnabled {
                networkMonitor.refreshNow()
                evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP)
                guard state == .countdown, isAtWork, !isReconnecting else { return }
            }
            guard activeHoldReason == nil else { return }
            transitionToAwaitingUser()
        }
    }

    // MARK: - Internal State Transitions

    func evaluateNetworkStatus(currentGateway: String?, updateTimestamp: Bool = true,
                               allowReconnection: Bool = true) {
        if updateTimestamp {
            now = clock()
        }
        lastKnownGateway = currentGateway

        let detected = currentGateway?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let uncertain: Bool
        let networkMatched: Bool
        if allowAnyNetwork {
            if isReconnecting { reconnectUntil = nil }
            uncertain = false
            networkMatched = true
        } else {
            let interfaceMatches = requiredInterfaces[detected].map { $0 == networkMonitor.interfaceName } ?? true
            let expectedMAC = requiredMACs[detected].flatMap(NetworkMonitor.normalizeMAC)
            let actualMAC = networkMonitor.gatewayMAC.flatMap(NetworkMonitor.normalizeMAC)
            let macMatches = expectedMAC.map { actualMAC == $0 } ?? true
            let macPending = expectedMAC != nil && actualMAC == nil
            let confirmed = gateways.contains(detected) && interfaceMatches && macMatches
            uncertain = detected.isEmpty
                || GatewayRoute.isTunnel(networkMonitor.interfaceName)
                || (gateways.contains(detected) && interfaceMatches && macPending)
            // Keep the original deadline and session through a brief route change or pending ARP lookup.
            // Repeated path events must never extend the initial grace period.
            if !confirmed, isOnWorkNetwork, allowReconnection, uncertain {
                if reconnectUntil == nil { reconnectUntil = now.addingTimeInterval(Self.reconnectionGrace) }
                if let limit = reconnectUntil, now >= limit { reconnectUntil = nil }
            } else if isReconnecting {
                reconnectUntil = nil
            }
            networkMatched = confirmed || isReconnecting
        }
        if isOnWorkNetwork != networkMatched { isOnWorkNetwork = networkMatched }

        let workingDay = schedule.isWorkingDay(now)
        let withinWorkingHours = schedule.isWithinWorkingHours(now)
        let matchingBreak = (networkMatched && workingDay && withinWorkingHours)
            ? schedule.activeBreak(at: now)
            : nil
        if activeBreak != matchingBreak { activeBreak = matchingBreak }

        let effectiveAtWork = networkMatched && workingDay && withinWorkingHours && matchingBreak == nil
        if let end = pauseEnd, end <= now {
            pauseEnd = nil
            if isPaused && effectiveAtWork {
                startCountdown(durationSeconds: pausedRemainingSeconds ?? TimeInterval(intervalMinutes * 60))
            }
        }
        if isAtWork != effectiveAtWork { isAtWork = effectiveAtWork }

        // DHCP and ARP can still be resolving at login. Wait for a known route before
        // deciding if the saved reminder belongs to this work period.
        if pendingRestore != nil, (allowAnyNetwork || (!detected.isEmpty && !uncertain)), !effectiveAtWork {
            forgetReminder()
        }
        if effectiveAtWork {
            if state == .offWork, let saved = pendingRestore {
                pendingRestore = nil
                if !schedule.crossedTimeOff(from: saved.savedAt, to: now) {
                    restore(saved)
                    return
                }
            }
            if state == .offWork && (pauseEnd != nil || pausedIndefinitely) {
                state = .paused
                saveReminder()
                updateTimerLifecycle()
            } else if state == .offWork {
                pausedRemainingSeconds = nil
                startCountdown(durationSeconds: TimeInterval(intervalMinutes * 60))
            } else {
                updateTimerLifecycle()
            }
        } else {
            if state == .inSession {
                forgetReminder()
                previousState = .offWork
                previousPauseEnd = nil
                previousDeadline = nil
                updateTimerLifecycle()
                return
            }
            transitionToOffWork()
        }
    }

    private func completeFullSession() {
        if recordHistory { history = Array((history + [clock()]).suffix(1000)) }
        pauseEnd = nil
        pausedIndefinitely = false
        onCloseSessionWindow?()
        currentExerciseIndex = 0
        if isAtWork {
            startCountdown(durationSeconds: TimeInterval(intervalMinutes * 60))
        } else {
            transitionToOffWork()
        }
    }

    private func forgetReminder() {
        pendingRestore = nil
        defaults.removeObject(forKey: Self.reminderKey)
    }

    private func saveReminder() {
        let phase: SavedReminder.Phase
        switch state {
        case .countdown:
            guard let targetFireDate else { return }
            phase = .countdown(deadline: targetFireDate, length: countdownLength, isSnooze: isSnoozing)
        case .paused:
            phase = .paused(remaining: remainingSeconds, until: pauseEnd)
        case .awaitingUser:
            phase = .due
        default:
            return
        }
        pendingRestore = nil
        let saved = SavedReminder(phase: phase, savedAt: clock())
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: Self.reminderKey)
        }
    }

    private func restore(_ saved: SavedReminder) {
        switch saved.phase {
        case let .countdown(deadline, length, isSnooze):
            restoreCountdown(deadline: deadline, length: length, isSnooze: isSnooze ?? false)
        case let .paused(remaining, until):
            if let until, until <= now {
                restoreCountdown(deadline: until.addingTimeInterval(remaining), length: remaining, isSnooze: false)
            } else {
                pauseEnd = until
                pausedIndefinitely = (until == nil)
                pausedRemainingSeconds = remaining
                state = .paused
                saveReminder()
                updateTimerLifecycle()
            }
        case .due:
            lastCountdownCheck = now
            suppressedBannerForHold = false
            nextRepeatReminderDate = repeatReminderEnabled
                ? now.addingTimeInterval(TimeInterval(repeatReminderMinutes * 60))
                : nil
            state = .awaitingUser
            saveReminder()
            updateTimerLifecycle()
        }
    }

    private func restoreCountdown(deadline: Date, length: TimeInterval, isSnooze: Bool) {
        targetFireDate = deadline
        countdownLength = length
        isSnoozing = isSnooze
        nextRepeatReminderDate = nil
        suppressedBannerForHold = false
        lastCountdownCheck = now
        state = .countdown
        saveReminder()
        updateTimerLifecycle()
    }

    private func startCountdown(durationSeconds: TimeInterval, isSnooze: Bool = false) {
        now = clock()
        idleSince = nil
        pauseEnd = nil
        pausedIndefinitely = false
        pausedRemainingSeconds = nil
        isSnoozing = isSnooze
        nextRepeatReminderDate = nil
        suppressedBannerForHold = false
        state = .countdown
        notificationManager.clearReminderNotifications()
        lastCountdownCheck = now
        countdownLength = max(1, durationSeconds)
        targetFireDate = now.addingTimeInterval(countdownLength)
        saveReminder()
        updateTimerLifecycle()
    }

    private func transitionToAwaitingUser() {
        guard state != .awaitingUser else { return }
        targetFireDate = nil
        isSnoozing = false
        suppressedBannerForHold = false
        lastCountdownCheck = now
        nextRepeatReminderDate = repeatReminderEnabled
            ? now.addingTimeInterval(TimeInterval(repeatReminderMinutes * 60))
            : nil
        state = .awaitingUser
        saveReminder()

        notificationManager.sendReminderNotification(duration: routine.durationLabel)
        updateTimerLifecycle()
    }

    private func transitionToOffWork() {
        guard state != .offWork else { updateTimerLifecycle(); return }
        forgetReminder()
        targetFireDate = nil
        pausedRemainingSeconds = nil
        isSnoozing = false
        nextRepeatReminderDate = nil
        suppressedBannerForHold = false
        notificationManager.clearReminderNotifications()
        state = .offWork
        updateTimerLifecycle()
    }

    private func publishMenuCountdownIfNeeded() {
        let text = menuBarCountdownText
        if text != lastPublishedMenuText {
            lastPublishedMenuText = text
            objectWillChange.send()
        }
    }

    private func updateTimerLifecycle() {
        stopTickTimer()
        publishMenuCountdownIfNeeded()
        guard liveTimersEnabled, isOnWorkNetwork else { return }
        let fireDate: Date
        let tolerance: TimeInterval
        if isReconnecting {
            fireDate = now.addingTimeInterval(1.0)
            tolerance = 0.15
        } else if state == .countdown && isAtWork {
            let rem = remainingSeconds
            var delay: TimeInterval
            if rem <= 0 && activeHoldReason != nil {
                delay = 5.0
                tolerance = 1.0
            } else if rem <= 60 {
                delay = min(1.0, max(0.05, rem))
                tolerance = 0.1
            } else {
                let mins = Int(ceil(rem / 60.0))
                let nextThreshold = Double((mins - 1) * 60)
                delay = rem - nextThreshold + 0.05
                if idleEnabled {
                    if idleSince != nil {
                        delay = min(delay, 2.0)
                    } else {
                        let idle = idleSeconds()
                        delay = min(delay, idle >= 300 ? 0.1 : max(1.0, 300.0 - idle + 0.1))
                    }
                }
                tolerance = delay >= 10 ? 0.5 : 0.15
            }
            var candidate = now.addingTimeInterval(delay)
            if let nextChange = schedule.nextChange(after: now, pauseEnd: pauseEnd), nextChange < candidate {
                candidate = nextChange
            }
            fireDate = candidate
        } else if state == .awaitingUser && isAtWork {
            var candidates: [Date] = []
            if let nextChange = schedule.nextChange(after: now, pauseEnd: pauseEnd) {
                candidates.append(nextChange)
            }
            if activeHoldReason != nil {
                candidates.append(now.addingTimeInterval(5.0))
                tolerance = 1.0
            } else {
                if repeatReminderEnabled, let repeatAt = nextRepeatReminderDate {
                    candidates.append(max(now.addingTimeInterval(0.5), repeatAt))
                }
                tolerance = 0.5
            }
            guard let earliest = candidates.min() else { return }
            fireDate = earliest
        } else {
            guard let next = schedule.nextChange(after: now, pauseEnd: pauseEnd) else { return }
            fireDate = next
            tolerance = 0.5
        }
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.evaluateTick() }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func bindObservers(enableLiveTimers: Bool) {
        self.liveTimersEnabled = enableLiveTimers

        networkMonitor.gatewayPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.evaluateNetworkStatus(currentGateway: self.networkMonitor.currentGatewayIP)
            }
            .store(in: &cancellables)

        routineStore.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        guard enableLiveTimers else { return }

        SystemActivityDetector.shared.changePublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.evaluateTick()
            }
            .store(in: &cancellables)

        for notification in [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ] {
            NSWorkspace.shared.notificationCenter
                .publisher(for: notification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    self.handleWake()
                }
                .store(in: &cancellables)
        }
    }
}

// MARK: - Menu presentation

extension AppStateMachine {
    var statusTitle: String {
        if isReconnecting && state == .countdown { return "Checking work network" }
        if isReminderHeld { return "Reminder held" }
        if isIdle { return "Away from keyboard" }
        if state == .offWork && isOnWorkNetwork && !schedule.isWorkingDay(now) { return "Day off" }
        if state == .offWork && isOutsideWorkingHours { return "Outside working hours" }
        if isOnScheduledBreak && state != .inSession {
            return "On Break"
        }
        if isPaused && isAtWork {
            return "Paused"
        }
        switch state {
        case .offWork:
            return needsNetworkSetup ? "Welcome to DevStretch" : "Off Work"
        case .paused, .countdown:
            return "Next stretch"
        case .awaitingUser:
            return "Time to stretch"
        case .inSession:
            let total = max(1, routine.exercises.count)
            return "Stretching · \(currentExerciseIndex + 1) of \(total)"
        }
    }

    var statusSubtitle: String {
        if isReconnecting && state == .countdown { return "Reminders will wait for your work network." }
        if isReminderHeld, let reason = activeHoldReason { return "\(reason.rawValue) · will remind when free" }
        if isIdle { return "Countdown restarts when you return." }
        if isPaused, let end = pauseEnd { return "Resumes " + end.formatted(date: .abbreviated, time: .shortened) }
        if state == .offWork && isOnWorkNetwork && !schedule.isWorkingDay(now) { return "Reminders are off today." }
        if state == .offWork && isOutsideWorkingHours {
            return "Working hours · \(workingHours.formattedStartTime)–\(workingHours.formattedEndTime)"
        }
        if let activeBreak, isOnScheduledBreak && state != .inSession {
            let label = activeBreak.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = label.isEmpty ? "Break" : label
            if breakWindows.hasOverlap { return "Reminders paused during scheduled breaks" }
            return "\(prefix) · ends at \(activeBreak.formattedEndTime)"
        }
        if isPaused && isAtWork {
            return "Timer paused (\(formattedDetailedRemaining) left)"
        }
        switch state {
        case .offWork:
            if needsNetworkSetup {
                return "Set your work network to enable reminders."
            }
            let detected = networkMonitor.currentGatewayIP ?? "none"
            return "Current gateway: \(detected)"
        case .paused, .countdown:
            return "\(formattedDetailedRemaining)"
        case .awaitingUser:
            return "\(routine.countLabel) · \(routine.durationLabel)"
        case .inSession:
            return currentExercise?.title ?? "Routine in progress"
        }
    }

    var menuBarIconName: String {
        if isReminderHeld {
            return "bell.slash.fill"
        }
        if isOnScheduledBreak && state != .inSession {
            return "cup.and.saucer.fill"
        }
        if isPaused && isAtWork {
            return "pause.circle"
        }
        switch state {
        case .offWork:
            return "moon.zzz"
        case .paused, .countdown:
            return "figure.mind.and.body"
        case .awaitingUser:
            return "bell.badge.fill"
        case .inSession:
            return "figure.flexibility"
        }
    }

    var menuBarCountdownText: String {
        if isReconnecting && state == .countdown && remainingSeconds == 0 { return "…" }
        if isReminderHeld { return "Held" }
        if isIdle { return "Idle" }
        if isOnScheduledBreak && state != .inSession {
            return "Break"
        }
        if isPaused && isAtWork {
            return "Paused"
        }
        switch state {
        case .offWork:
            return "Off"
        case .paused, .countdown:
            let seconds = remainingSeconds
            if seconds >= 60 {
                let mins = Int(ceil(seconds / 60.0))
                return "\(mins)m"
            } else {
                let secs = max(1, Int(ceil(seconds)))
                return "\(secs)s"
            }
        case .awaitingUser:
            return "Due"
        case .inSession:
            let total = max(1, routine.exercises.count)
            return "\(currentExerciseIndex + 1)/\(total)"
        }
    }

    static func formatDetailedRemaining(_ seconds: TimeInterval) -> String {
        let totalSeconds = Int(ceil(seconds))
        let minutes = totalSeconds / 60
        let secs = totalSeconds % 60
        if minutes > 0 {
            return String(format: "%dm %02ds", minutes, secs)
        }
        return "\(secs)s"
    }

    var formattedDetailedRemaining: String {
        Self.formatDetailedRemaining(remainingSeconds)
    }

    var currentExercise: Exercise? {
        let list = routine.exercises
        guard list.indices.contains(currentExerciseIndex) else { return list.first }
        return list[currentExerciseIndex]
    }

    var isFinalExercise: Bool {
        let count = routine.exercises.count
        return count == 0 || currentExerciseIndex >= count - 1
    }

}
