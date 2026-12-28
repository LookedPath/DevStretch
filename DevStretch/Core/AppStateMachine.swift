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

@MainActor
final class AppStateMachine: ObservableObject {
    // Checkpoint the schedule only when it changes. A manual exercise leaves the
    // preceding reminder intact until the routine finishes or is snoozed.
    private struct SavedReminder: Codable {
        enum Phase: Codable {
            case countdown(deadline: Date, length: TimeInterval)
            case paused(remaining: TimeInterval, until: Date?)
            case due
        }
        let phase: Phase
        let savedAt: Date
    }

    private static let reminderKey = "savedReminder.v1"
    private var pendingRestore: SavedReminder?

    static let workGatewayDefaultsKey = "workGatewayIP"
    static let intervalMinutesDefaultsKey = "intervalMinutes"
    static let breakWindowsDefaultsKey = "breakWindows"
    @Published var snoozeMinutes: Int {
        didSet { defaults.set(snoozeMinutes, forKey: "snoozeMinutes") }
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
    @Published private(set) var pauseEnd: Date? {
        didSet { defaults.set(pauseEnd, forKey: "pauseEnd") }
    }
    private var idleSince: Date?
    private let idleSeconds: () -> TimeInterval
    var isIdle: Bool { idleSince != nil && state == .countdown }

    func clearHistory() { history = [] }

    var dailyHistory: [(day: Date, count: Int)] {
        let grouped = Dictionary(grouping: history) { calendar.startOfDay(for: $0) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]?.count ?? 0) }
    }

    @Published private(set) var state: AppWorkflowState = .offWork
    @Published private(set) var targetFireDate: Date?
    @Published private(set) var now: Date = Date()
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

    func restrictToCurrentInterface(_ gateway: String, enabled: Bool) {
        requiredInterfaces[gateway] = enabled ? networkMonitor.interfaceName : nil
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
    }

    @Published var intervalMinutes: Int {
        didSet {
            let clamped = max(1, min(240, intervalMinutes))
            if intervalMinutes != clamped {
                intervalMinutes = clamped
                return
            }
            defaults.set(clamped, forKey: Self.intervalMinutesDefaultsKey)
            if state == .countdown, oldValue != clamped {
                startCountdown(durationSeconds: TimeInterval(clamped * 60))
            }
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
    var onSessionFinished: (() -> Void)?
    var onCloseSessionWindow: (() -> Void)?

    let routineStore: RoutineStore
    private let networkMonitor: NetworkMonitoring
    private let notificationManager: ReminderNotificationSending
    private let defaults: UserDefaults
    private let calendar: Calendar
    private let clock: () -> Date

    private var schedule: ReminderSchedule {
        ReminderSchedule(days: workDays, breaks: breakWindows, calendar: calendar)
    }
    private var lastCountdownCheck: Date?
    private var tickTimer: Timer?
    private var pausedRemainingSeconds: TimeInterval?
    private var isManualOffWorkSession: Bool = false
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
        clock: @escaping () -> Date = { Date() }
    ) {
        self.routineStore = routineStore
        self.networkMonitor = networkMonitor
        self.notificationManager = notificationManager
        self.defaults = defaults
        self.calendar = calendar
        self.clock = clock
        self.idleSeconds = idleSeconds
        let snooze = defaults.integer(forKey: "snoozeMinutes")
        snoozeMinutes = (1...120).contains(snooze) ? snooze : 10
        workDays = Set(defaults.array(forKey: "workDays") as? [Int] ?? Array(1...7))
        idleEnabled = defaults.bool(forKey: "idleEnabled")
        recordHistory = defaults.bool(forKey: "recordHistory")
        history = defaults.array(forKey: "completionHistory") as? [Date] ?? []
        pauseEnd = defaults.object(forKey: "pauseEnd") as? Date

        let storedGateway = defaults.string(forKey: Self.workGatewayDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let storedInterval = defaults.integer(forKey: Self.intervalMinutesDefaultsKey)

        if let data = defaults.data(forKey: Self.breakWindowsDefaultsKey),
           let decoded = try? JSONDecoder().decode([BreakWindow].self, from: data),
           !decoded.isEmpty {
            self.breakWindows = decoded
        } else {
            self.breakWindows = [.defaultLunchBreak]
        }

        requiredInterfaces = defaults.dictionary(forKey: "gatewayInterfaces") as? [String: String] ?? [:]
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
    }

    deinit {
        tickTimer?.invalidate()
    }

    // MARK: - Derived Presentation Properties

    var isOnScheduledBreak: Bool {
        isOnWorkNetwork && activeBreak != nil
    }

    @Published private(set) var countdownLength: TimeInterval = 3600

    func extendCountdown() {
        guard state == .countdown, let deadline = targetFireDate else { return }
        countdownLength += 600
        targetFireDate = deadline.addingTimeInterval(600)
        saveReminder()
    }

    var remainingSeconds: TimeInterval {
        if isPaused { return pausedRemainingSeconds ?? TimeInterval(intervalMinutes * 60) }
        guard state == .countdown, let targetFireDate else { return 0 }
        return max(0, targetFireDate.timeIntervalSince(now))
    }

    // MARK: - Break Schedule Helpers

    func addBreakWindow() {
        let nextIndex = breakWindows.count + 1
        let window = BreakWindow(
            name: breakWindows.isEmpty ? "Lunch Break" : "Break \(nextIndex)",
            isEnabled: true,
            startHour: breakWindows.isEmpty ? 12 : 18,
            startMinute: breakWindows.isEmpty ? 30 : 0,
            endHour: breakWindows.isEmpty ? 13 : 9,
            endMinute: breakWindows.isEmpty ? 30 : 0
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
            addGateway(gateway)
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
        isManualOffWorkSession = !isAtWork
        currentExerciseIndex = 0
        notificationManager.clearReminderNotifications()
        state = .inSession
        updateTimerLifecycle()
        onPresentSessionWindow?()
    }

    func snooze() {
        guard isAtWork, state == .awaitingUser || state == .inSession else { return }
        if state == .inSession { onCloseSessionWindow?() }
        startCountdown(durationSeconds: TimeInterval(snoozeMinutes * 60))
    }

    func pause(minutes: Int? = nil, untilTomorrow: Bool = false) {
        guard state == .countdown || state == .awaitingUser else { return }
        now = clock()
        pauseEnd = untilTomorrow ? calendar.dateInterval(of: .day, for: now)?.end
            : minutes.map { now.addingTimeInterval(Double($0) * 60) }
        togglePause()
    }

    func togglePause() {
        guard isAtWork else { return }
        if isPaused {
            pauseEnd = nil
            startCountdown(durationSeconds: pausedRemainingSeconds ?? TimeInterval(intervalMinutes * 60))
        } else if state == .countdown || state == .awaitingUser {
            now = clock()
            pausedRemainingSeconds = state == .countdown ? max(1, remainingSeconds) : TimeInterval(intervalMinutes * 60)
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
        isManualOffWorkSession = false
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
            startCountdown(durationSeconds: TimeInterval(intervalMinutes * 60))
        default:
            state = .awaitingUser
        }
        updateTimerLifecycle()
    }

    func handleWake() {
        networkMonitor.refreshNow()
        evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP, allowReconnection: false)
        evaluateTick()
    }

    /// Evaluates wall-clock progress against `targetFireDate` and scheduled break windows.
    /// Safe across Mac sleep/wake cycles.
    func evaluateTick() {
        now = clock()

        // Check if we just entered or exited a scheduled break window while on the work network.
        if isReconnecting {
            networkMonitor.refreshNow()
            evaluateNetworkStatus(currentGateway: networkMonitor.currentGatewayIP, updateTimestamp: false)
        } else {
            evaluateNetworkStatus(currentGateway: lastKnownGateway, updateTimestamp: false)
        }

        guard state == .countdown, isAtWork, !isReconnecting, let targetFireDate else { return }
        let lastCheck = lastCountdownCheck
        lastCountdownCheck = now
        if let lastCheck, schedule.crossedTimeOff(from: lastCheck, to: now) {
            startCountdown(durationSeconds: TimeInterval(intervalMinutes * 60))
            return
        }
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
        let interfaceMatches = requiredInterfaces[detected].map { $0 == networkMonitor.interfaceName } ?? true
        let confirmed = gateways.contains(detected) && interfaceMatches
        let uncertain = detected.isEmpty || GatewayRoute.isTunnel(networkMonitor.interfaceName)
        // Keep the original deadline and session through a brief route change.
        // Repeated path events must never extend the initial grace period.
        if !confirmed, isOnWorkNetwork, allowReconnection, uncertain {
            if reconnectUntil == nil { reconnectUntil = now.addingTimeInterval(Self.reconnectionGrace) }
            if let limit = reconnectUntil, now >= limit { reconnectUntil = nil }
        } else if isReconnecting {
            reconnectUntil = nil
        }
        let networkMatched = confirmed || isReconnecting
        if isOnWorkNetwork != networkMatched { isOnWorkNetwork = networkMatched }

        let matchingBreak = networkMatched
            ? schedule.activeBreak(at: now)
            : nil
        if activeBreak != matchingBreak { activeBreak = matchingBreak }

        let effectiveAtWork = networkMatched && matchingBreak == nil && schedule.isWorkingDay(now)
        if let end = pauseEnd, end <= now {
            pauseEnd = nil
            if isPaused && effectiveAtWork {
                startCountdown(durationSeconds: pausedRemainingSeconds ?? TimeInterval(intervalMinutes * 60))
            }
        }
        if isAtWork != effectiveAtWork { isAtWork = effectiveAtWork }

        // DHCP can still be resolving at login. Wait for a known route before
        // deciding if the saved reminder belongs to this work period.
        if pendingRestore != nil, !detected.isEmpty, !effectiveAtWork {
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
            isManualOffWorkSession = false
            if state == .offWork && pauseEnd != nil {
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
            if state == .inSession && isManualOffWorkSession {
                updateTimerLifecycle()
                return
            }
            if state == .inSession {
                onCloseSessionWindow?()
            }
            transitionToOffWork()
        }
    }

    private func completeFullSession() {
        isManualOffWorkSession = false
        if recordHistory { history = Array((history + [clock()]).suffix(1000)) }
        pauseEnd = nil
        onCloseSessionWindow?()
        currentExerciseIndex = 0
        if isAtWork {
            startCountdown(durationSeconds: TimeInterval(intervalMinutes * 60))
        } else {
            transitionToOffWork()
        }
        onSessionFinished?()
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
            phase = .countdown(deadline: targetFireDate, length: countdownLength)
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
        case let .countdown(deadline, length):
            restoreCountdown(deadline: deadline, length: length)
        case let .paused(remaining, until):
            if let until, until <= now {
                restoreCountdown(deadline: until.addingTimeInterval(remaining), length: remaining)
            } else {
                pauseEnd = until
                pausedRemainingSeconds = remaining
                state = .paused
                saveReminder()
                updateTimerLifecycle()
            }
        case .due:
            state = .awaitingUser
            saveReminder()
            updateTimerLifecycle()
        }
    }

    private func restoreCountdown(deadline: Date, length: TimeInterval) {
        targetFireDate = deadline
        countdownLength = length
        lastCountdownCheck = now
        state = .countdown
        saveReminder()
        updateTimerLifecycle()
    }

    private func startCountdown(durationSeconds: TimeInterval) {
        now = clock()
        idleSince = nil
        pauseEnd = nil
        pausedRemainingSeconds = nil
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
        notificationManager.clearReminderNotifications()
        state = .offWork
        updateTimerLifecycle()
    }

    private func updateTimerLifecycle() {
        guard liveTimersEnabled else { return }
        let needsTick = (state == .countdown && isAtWork) || isReconnecting
        if needsTick, tickTimer?.timeInterval == 1, tickTimer?.isValid == true { return }
        stopTickTimer()
        guard isOnWorkNetwork else { return }
        let fireDate: Date
        if needsTick {
            fireDate = now.addingTimeInterval(1)
        } else {
            guard let next = schedule.nextChange(after: now, pauseEnd: pauseEnd) else { return }
            fireDate = next
        }
        let timer = Timer(fire: fireDate, interval: needsTick ? 1 : 0, repeats: needsTick) { [weak self] _ in
            Task { @MainActor in self?.evaluateTick() }
        }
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

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.handleWake()
            }
            .store(in: &cancellables)
    }
}

// MARK: - Menu presentation

extension AppStateMachine {
    var statusTitle: String {
        if isReconnecting && state == .countdown { return "Checking work network" }
        if isIdle { return "Away from keyboard" }
        if state == .offWork && isOnWorkNetwork && !isOnScheduledBreak { return "Day off" }
        if isOnScheduledBreak && state != .inSession {
            return "On Break"
        }
        if isPaused && isAtWork {
            return "Paused"
        }
        switch state {
        case .offWork:
            return workGatewayIP.isEmpty ? "Welcome to DevStretch" : "Off Work"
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
        if isIdle { return "Countdown restarts when you return." }
        if isPaused, let end = pauseEnd { return "Resumes " + end.formatted(date: .abbreviated, time: .shortened) }
        if state == .offWork && isOnWorkNetwork && !isOnScheduledBreak { return "Reminders are off today." }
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
            if workGatewayIP.isEmpty {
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

    var formattedDetailedRemaining: String {
        let totalSeconds = Int(ceil(remainingSeconds))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if minutes > 0 {
            return String(format: "%dm %02ds", minutes, seconds)
        }
        return "\(seconds)s"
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
