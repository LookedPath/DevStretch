import Carbon.HIToolbox
import Combine
import Foundation
import XCTest
#if canImport(DevStretch)
@testable import DevStretch
#endif

@MainActor
private final class MockNetworkMonitor: NetworkMonitoring {
    @Published var currentGatewayIP: String?
    var interfaceName: String? = "en0"
    var gatewayMAC: String? = nil
    var isConnected: Bool = true

    var gatewayPublisher: AnyPublisher<String?, Never> {
        $currentGatewayIP.eraseToAnyPublisher()
    }

    init(initialGateway: String? = nil) {
        self.currentGatewayIP = initialGateway
    }

    func refreshNow() {}
}

@MainActor
private final class MockNotificationSender: ReminderNotificationSending {
    var reminderSendCount = 0
    var testSendCount = 0
    var clearCount = 0

    func configureCategoriesAndRequestPermission() {}
    func sendReminderNotification(duration: String) { reminderSendCount += 1 }
    func clearReminderNotifications() { clearCount += 1 }
}

@MainActor
final class AppStateMachineTests: XCTestCase {
    private var testDefaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "com.devstretch.tests.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        testDefaults = nil
        super.tearDown()
    }

    func testDefaultRoutineHasFiveExercisesAndTwoMinuteTotal() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let routineURL = projectRoot
            .appendingPathComponent("DevStretch")
            .appendingPathComponent("Resources")
            .appendingPathComponent("routine.json")

        let data = try Data(contentsOf: routineURL)
        let decoded = try JSONDecoder().decode(RoutineDocument.self, from: data)

        XCTAssertEqual(decoded.exercises.count, 5)
        let totalDuration = decoded.exercises.reduce(0) { $0 + $1.durationSeconds }
        XCTAssertEqual(totalDuration, 120)
        XCTAssertTrue(decoded.exercises[2].bilateral)
        XCTAssertTrue(decoded.exercises[3].bilateral)
    }

    func testStrictFourStateLoopAndSleepWakeSingleNotification() {
        var fakeNow = Date(timeIntervalSince1970: 1_700_000_000)
        let network = MockNetworkMonitor(initialGateway: "192.168.1.1")
        let notifications = MockNotificationSender()
        let routineStore = RoutineStore(defaults: testDefaults)

        testDefaults.set("10.10.0.1", forKey: AppStateMachine.workGatewayDefaultsKey)
        testDefaults.set(60, forKey: AppStateMachine.intervalMinutesDefaultsKey)

        let machine = AppStateMachine(
            routineStore: routineStore,
            networkMonitor: network,
            notificationManager: notifications,
            defaults: testDefaults,
            enableLiveTimers: false,
            clock: { fakeNow }
        )

        var sessionWindowOpened = 0
        var sessionWindowClosed = 0
        machine.onPresentSessionWindow = { sessionWindowOpened += 1 }
        machine.onCloseSessionWindow = { sessionWindowClosed += 1 }

        // 1. OFF_WORK when on home gateway
        XCTAssertEqual(machine.state, .offWork)
        XCTAssertFalse(machine.isAtWork)
        XCTAssertNil(machine.targetFireDate)

        // 2. Connect to work gateway -> COUNTDOWN (60m)
        machine.evaluateNetworkStatus(currentGateway: "10.10.0.1")
        XCTAssertEqual(machine.state, .countdown)
        XCTAssertTrue(machine.isAtWork)
        XCTAssertEqual(machine.menuBarCountdownText, "60m")

        // Advance 30 minutes -> 30m left, no notification fired
        fakeNow.addTimeInterval(30 * 60)
        machine.evaluateTick()
        XCTAssertEqual(machine.state, .countdown)
        XCTAssertEqual(machine.menuBarCountdownText, "30m")
        XCTAssertEqual(notifications.reminderSendCount, 0)

        // Simulate Mac sleeping for 2 hours and waking up -> fires ONCE and halts in AWAITING_USER
        fakeNow.addTimeInterval(120 * 60)
        machine.evaluateTick()
        XCTAssertEqual(machine.state, .awaitingUser)
        XCTAssertNil(machine.targetFireDate)
        XCTAssertEqual(notifications.reminderSendCount, 1)

        // Additional ticks in AWAITING_USER NEVER fire overlapping notifications
        fakeNow.addTimeInterval(65 * 60)
        machine.evaluateTick()
        XCTAssertEqual(machine.state, .awaitingUser)
        XCTAssertEqual(notifications.reminderSendCount, 1)

        // 3. Snooze 10 min -> returns to COUNTDOWN for 10m
        machine.snooze()
        XCTAssertEqual(machine.state, .countdown)
        XCTAssertEqual(machine.menuBarCountdownText, "10m")

        // Expire 10m snooze -> fires 1 new notification in AWAITING_USER
        fakeNow.addTimeInterval(10 * 60)
        machine.evaluateTick()
        XCTAssertEqual(machine.state, .awaitingUser)
        XCTAssertEqual(notifications.reminderSendCount, 2)

        // 4. Click notification -> IN_SESSION & opens popup
        machine.startSessionNow()
        XCTAssertEqual(machine.state, .inSession)
        XCTAssertEqual(sessionWindowOpened, 1)
        XCTAssertEqual(machine.currentExerciseIndex, 0)

        // Closing popup early before completing final exercise MUST NOT start a new 60m countdown
        machine.markCurrentExerciseComplete() // Step 1 -> Step 2
        XCTAssertEqual(machine.currentExerciseIndex, 1)
        machine.handleSessionWindowClosedEarly()
        XCTAssertEqual(machine.state, .awaitingUser)
        XCTAssertNil(machine.targetFireDate)
        // Must not re-spam notification when closed early
        XCTAssertEqual(notifications.reminderSendCount, 2)

        // Re-open session and complete all 5 exercises -> transitions to fresh 60m COUNTDOWN
        machine.startSessionNow()
        XCTAssertEqual(machine.state, .inSession)
        for expectedIdx in 0..<5 {
            XCTAssertEqual(machine.currentExerciseIndex, expectedIdx)
            machine.markCurrentExerciseComplete()
        }

        XCTAssertEqual(sessionWindowClosed, 1)
        XCTAssertEqual(machine.state, .countdown)
        XCTAssertEqual(machine.menuBarCountdownText, "60m")

        // Leaving work network clears everything -> OFF_WORK
        let clearsBeforeDisconnect = notifications.clearCount
        machine.evaluateNetworkStatus(currentGateway: "192.168.1.1")
        XCTAssertEqual(machine.state, .offWork)
        XCTAssertNil(machine.targetFireDate)
        XCTAssertGreaterThan(notifications.clearCount, clearsBeforeDisconnect)
    }

    func testLunchBreakSchedulePausesAndAutomaticallyResumesCountdown() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        func makeTime(hour: Int, minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: hour, minute: minute, second: 0))!
        }

        var fakeNow = makeTime(hour: 12, minute: 0)
        let network = MockNetworkMonitor(initialGateway: "10.10.0.1")
        let notifications = MockNotificationSender()
        let routineStore = RoutineStore(defaults: testDefaults)

        testDefaults.set("10.10.0.1", forKey: AppStateMachine.workGatewayDefaultsKey)
        testDefaults.set(60, forKey: AppStateMachine.intervalMinutesDefaultsKey)

        let machine = AppStateMachine(
            routineStore: routineStore,
            networkMonitor: network,
            notificationManager: notifications,
            defaults: testDefaults,
            calendar: calendar,
            enableLiveTimers: false,
            clock: { fakeNow }
        )

        // Enable Lunch Break 12:30 -> 13:30
        machine.breakWindows = [
            BreakWindow(
                name: "Lunch Break",
                isEnabled: true,
                startHour: 12,
                startMinute: 30,
                endHour: 13,
                endMinute: 30
            )
        ]

        // At 12:00 on work network -> active countdown
        XCTAssertEqual(machine.state, .countdown)
        XCTAssertTrue(machine.isAtWork)
        XCTAssertFalse(machine.isOnScheduledBreak)
        XCTAssertEqual(machine.menuBarCountdownText, "60m")

        // At 12:30 -> enters Lunch Break automatically via tick, clears timers & notifications
        let clearsBeforeBreak = notifications.clearCount
        fakeNow = makeTime(hour: 12, minute: 30)
        machine.evaluateTick()
        XCTAssertEqual(machine.state, .offWork)
        XCTAssertFalse(machine.isAtWork)
        XCTAssertTrue(machine.isOnScheduledBreak)
        XCTAssertEqual(machine.menuBarIconName, "cup.and.saucer.fill")
        XCTAssertEqual(machine.menuBarCountdownText, "Break")
        XCTAssertEqual(machine.statusTitle, "On Break")
        XCTAssertNil(machine.targetFireDate)
        XCTAssertGreaterThan(notifications.clearCount, clearsBeforeBreak)

        // At 13:15 -> still on break, zero notifications sent
        fakeNow = makeTime(hour: 13, minute: 15)
        machine.evaluateTick()
        XCTAssertEqual(machine.state, .offWork)
        XCTAssertTrue(machine.isOnScheduledBreak)
        XCTAssertEqual(notifications.reminderSendCount, 0)

        // At 13:30 -> exits Lunch Break automatically via tick and starts fresh 60m countdown
        fakeNow = makeTime(hour: 13, minute: 30)
        machine.evaluateTick()
        XCTAssertEqual(machine.state, .countdown)
        XCTAssertTrue(machine.isAtWork)
        XCTAssertFalse(machine.isOnScheduledBreak)
        XCTAssertEqual(machine.menuBarCountdownText, "60m")

        // Overnight window check (18:00 -> 08:30)
        let overnight = BreakWindow(
            name: "After Hours",
            isEnabled: true,
            startHour: 18,
            startMinute: 0,
            endHour: 8,
            endMinute: 30
        )
        XCTAssertTrue(overnight.contains(makeTime(hour: 21, minute: 0), calendar: calendar))
        XCTAssertTrue(overnight.contains(makeTime(hour: 7, minute: 45), calendar: calendar))
        XCTAssertFalse(overnight.contains(makeTime(hour: 8, minute: 30), calendar: calendar))
        XCTAssertFalse(overnight.contains(makeTime(hour: 14, minute: 0), calendar: calendar))
    }

    func testRoutinePersonalizationUpdatesTimesRepsAndPersists() {
        let store = RoutineStore(defaults: testDefaults)
        XCTAssertFalse(store.isCustomized)
        XCTAssertEqual(store.routine.exercises.reduce(0) { $0 + $1.durationSeconds }, 120)

        // 1. Update Chin Tucks (holdAndReps): 6s hold × 5 reps => 30s
        var chinTucks = store.routine.exercises[1]
        chinTucks.holdSeconds = 6
        chinTucks.reps = 5
        store.updateExercise(chinTucks)

        XCTAssertEqual(store.routine.exercises[1].durationSeconds, 30)
        XCTAssertEqual(store.routine.exercises[1].repsSummary, "Hold 6s × 5 reps")
        XCTAssertTrue(store.isCustomized)

        // 2. Update Upper Trapezius (bilateralHold): 20s per side × 1 set => 40s
        var upperTrap = store.routine.exercises[2]
        upperTrap.holdSeconds = 20
        store.updateExercise(upperTrap)

        XCTAssertEqual(store.routine.exercises[2].durationSeconds, 40)
        XCTAssertEqual(store.routine.exercises[2].perSideDuration, 20)
        XCTAssertEqual(store.routine.exercises[2].repsSummary, "20s left · 20s right")

        // 3. Reload into a fresh RoutineStore instance to verify persistence
        let reloadedStore = RoutineStore(defaults: testDefaults)
        XCTAssertTrue(reloadedStore.isCustomized)
        XCTAssertEqual(reloadedStore.routine.exercises[1].durationSeconds, 30)
        XCTAssertEqual(reloadedStore.routine.exercises[2].durationSeconds, 40)

        // 4. Reset to defaults restores original 120s routine
        reloadedStore.resetToDefaults()
        XCTAssertFalse(reloadedStore.isCustomized)
        XCTAssertEqual(reloadedStore.routine.exercises.reduce(0) { $0 + $1.durationSeconds }, 120)
    }

    private var time = Date(timeIntervalSince1970: 1_700_000_000)
    private var idle: TimeInterval = 0
    private var holds: Set<ReminderHoldReason> = []
    private var holdQueries = 0
    private let network = MockNetworkMonitor(initialGateway: "work")
    private let sender = MockNotificationSender()

    private func makeMachine(calendar: Calendar = .autoupdatingCurrent) -> AppStateMachine {
        testDefaults.set("work", forKey: AppStateMachine.workGatewayDefaultsKey)
        return AppStateMachine(routineStore: RoutineStore(defaults: testDefaults), networkMonitor: network,
                               notificationManager: sender, defaults: testDefaults, calendar: calendar,
                               enableLiveTimers: false,
                               idleSeconds: { [unowned self] in self.idle },
                               activeHolds: { [unowned self] in
                                   self.holdQueries += 1
                                   return self.holds
                               },
                               clock: { [unowned self] in self.time })
    }

    func testMenuBarLabelPublishesAfterNetworkReevaluation() {
        let m = makeMachine()
        XCTAssertEqual(m.menuBarCountdownText, "60m")
        var changes = 0
        let c = m.objectWillChange.sink { _ in changes += 1 }
        time.addTimeInterval(12 * 60)
        m.evaluateNetworkStatus(currentGateway: "work")
        m.evaluateTick()
        XCTAssertEqual(m.menuBarCountdownText, "48m")
        XCTAssertGreaterThan(changes, 0)
        c.cancel()
    }

    func testHoldSnapshotCachesQueriesAcrossPresentationReads() {
        let m = makeMachine()
        let baselineQueries = holdQueries
        for _ in 0..<5 {
            _ = m.menuBarCountdownText
            _ = m.menuBarIconName
            _ = m.statusTitle
            _ = m.statusSubtitle
            _ = m.isReminderHeld
        }
        XCTAssertEqual(holdQueries, baselineQueries)
        m.evaluateTick()
        XCTAssertEqual(holdQueries, baselineQueries + 1)
    }

    func testShowPreservesStepAndManualCloseRestoresDeadline() {
        let m = makeMachine()
        let deadline = m.targetFireDate
        m.startSessionNow()
        m.markCurrentExerciseComplete()
        m.startSessionNow()
        XCTAssertEqual(m.currentExerciseIndex, 1)
        m.handleSessionWindowClosedEarly()
        XCTAssertEqual(m.targetFireDate, deadline)
    }

    func testManualSessionWhilePaused() {
        let m = makeMachine()
        m.togglePause()
        m.startSessionNow()
        XCTAssertFalse(m.isPaused)
        m.togglePause()
        XCTAssertEqual(m.state, .inSession)
        m.handleSessionWindowClosedEarly()
        XCTAssertTrue(m.isPaused)
        m.togglePause()
        XCTAssertEqual(m.state, .countdown)
    }

    func testWakeReconcilesNetworkBeforeDeadline() {
        let m = makeMachine()
        time.addTimeInterval(4000)
        network.currentGatewayIP = nil
        m.handleWake()
        XCTAssertEqual(m.state, .countdown); XCTAssertTrue(m.isReconnecting)
        XCTAssertEqual(sender.reminderSendCount, 0)
        time.addTimeInterval(31)
        m.evaluateTick()
        XCTAssertEqual(m.state, .offWork); XCTAssertEqual(sender.reminderSendCount, 0)
    }

    func testWakeReconnectsWithinGraceAndPreservesDeadline() {
        let m = makeMachine()
        let deadline = m.targetFireDate
        time.addTimeInterval(600)
        network.currentGatewayIP = nil
        m.handleWake()
        XCTAssertEqual(m.state, .countdown)
        XCTAssertTrue(m.isReconnecting)

        time.addTimeInterval(5)
        network.currentGatewayIP = "work"
        m.evaluateTick()
        XCTAssertFalse(m.isReconnecting)
        XCTAssertEqual(m.targetFireDate, deadline)
        XCTAssertEqual(m.state, .countdown)
    }

    func testWakeOntoDifferentNetworkTransitionsOffWorkImmediately() {
        let m = makeMachine()
        time.addTimeInterval(600)
        network.currentGatewayIP = "home"
        m.handleWake()
        XCTAssertEqual(m.state, .offWork)
        XCTAssertEqual(sender.reminderSendCount, 0)
    }

    func testOvernightWakeWithSlowNetworkStartsFreshIntervalOnReconnect() {
        let m = makeMachine()
        time.addTimeInterval(16 * 3600)
        network.currentGatewayIP = nil
        m.handleWake()
        XCTAssertEqual(m.state, .countdown)
        XCTAssertTrue(m.isReconnecting)
        XCTAssertEqual(sender.reminderSendCount, 0)

        network.currentGatewayIP = "work"
        m.evaluateTick()
        XCTAssertEqual(m.remainingSeconds, 3600)
        XCTAssertEqual(sender.reminderSendCount, 0)
    }

    func testSnoozeDoesNotShortenCountdown() {
        let m = makeMachine()
        let deadline = m.targetFireDate
        time.addTimeInterval(200)
        m.snooze()
        m.intervalMinutes = 60
        XCTAssertEqual(m.targetFireDate, deadline)
    }

    func testTestActionsAndDeniedPermission() {
        XCTAssertFalse(NotificationManager.acceptsAction(for: NotificationManager.testReminderIdentifier))
        XCTAssertFalse(NotificationManager.canSchedule(.denied))
        XCTAssertTrue(NotificationManager.canSchedule(.authorized))
    }

    func testOverlappingBreaksAndSingleCleanup() {
        let m = makeMachine()
        let window = BreakWindow(isEnabled: true, startHour: 0, startMinute: 0, endHour: 23, endMinute: 59)
        m.breakWindows = [window, BreakWindow(isEnabled: true, startHour: 18, startMinute: 0, endHour: 9, endMinute: 0)]
        XCTAssertTrue(m.breakWindows.hasOverlap)
        let count = sender.clearCount
        m.evaluateTick()
        XCTAssertEqual(sender.clearCount, count)
    }

    func testExtremeTimingInput() throws {
        let json = #"{"id":"x","title":"Test","cue":"","animation":"chinTucks","timingMode":"bilateralHold","reps":9223372036854775807,"holdSeconds":9223372036854775807}"#
        let exercise = try JSONDecoder().decode(Exercise.self, from: Data(json.utf8))
        XCTAssertEqual(exercise.durationSeconds, 7200)
    }

    func testPlaybackTimingPauseAndSides() {
        var exercise = RoutineDocument.fallback.exercises[2]
        exercise.reps = 2
        exercise.normalizeTiming()
        var player = ExercisePlayback(exercise, running: true, now: 0)
        player.tick(16)
        XCTAssertEqual(player.rep, 2)
        player.toggle(at: 16)
        player.tick(90)
        XCTAssertEqual(player.remaining, 44)
        player.toggle(at: 90)
        player.tick(104)
        XCTAssertTrue(player.changingSide)
        player.tick(106)
        XCTAssertEqual(player.side, .right)
        XCTAssertEqual(player.rep, 1)
        player.tick(136)
        XCTAssertTrue(player.finished)
        XCTAssertFalse(player.running)
    }

    func testTimedPauseAndCustomSnooze() {
        let m = makeMachine()
        time.addTimeInterval(100)
        m.pause(minutes: 30)
        time.addTimeInterval(1799)
        m.evaluateTick()
        XCTAssertTrue(m.isPaused)
        time.addTimeInterval(1)
        m.evaluateTick()
        XCTAssertEqual(m.remainingSeconds, 3500)
        time.addTimeInterval(3500)
        m.evaluateTick()
        m.snoozeMinutes = 25
        m.snooze()
        XCTAssertEqual(m.remainingSeconds, 1500)
    }

    func testWorkDaysAndGatewayMigration() {
        let m = makeMachine()
        XCTAssertEqual(m.gateways, ["work"])
        m.addGateway("dock")
        m.addGateway("dock")
        XCTAssertEqual(m.gateways.count, 2)
        m.evaluateNetworkStatus(currentGateway: "dock")
        XCTAssertTrue(m.isAtWork)
        m.workDays = []
        XCTAssertFalse(m.isAtWork)
        m.workDays = Set(1...7)
        XCTAssertTrue(m.isAtWork)
        XCTAssertEqual(makeMachine().gateways, ["work", "dock"])
    }

    func testIdleDeferralAndReturn() {
        let m = makeMachine()
        m.idleEnabled = true
        idle = 600
        time.addTimeInterval(3700)
        m.evaluateTick()
        XCTAssertTrue(m.isIdle)
        XCTAssertEqual(sender.reminderSendCount, 0)
        idle = 0
        m.evaluateTick()
        XCTAssertEqual(m.remainingSeconds, 3600)
    }

    func testRoutineEditsPreserveActiveSessionAndHistory() {
        let m = makeMachine()
        let store = m.routineStore
        m.startSessionNow()
        let first = store.routine.exercises[0].id
        store.move(first, by: 1)
        store.setEnabled(false, id: first)
        XCTAssertEqual(m.currentExercise?.id, first)
        XCTAssertEqual(store.activeRoutine.durationLabel, "1m 40s")
        for _ in 0..<5 { m.markCurrentExerciseComplete() }
        XCTAssertTrue(m.history.isEmpty)
        m.recordHistory = true
        m.startSessionNow()
        for _ in 0..<4 { m.markCurrentExerciseComplete() }
        XCTAssertEqual(m.dailyHistory.first?.count, 1)
        XCTAssertEqual(makeMachine().history.count, 1)
        m.clearHistory()
        XCTAssertTrue(m.history.isEmpty)
        let saved = RoutineStore(defaults: testDefaults)
        XCTAssertEqual(saved.routine.exercises[1].id, first)
        for exercise in saved.routine.exercises { saved.setEnabled(false, id: exercise.id) }
        XCTAssertEqual(saved.activeRoutine.exercises.count, 1)
    }

    func testOptionalInterfaceRestriction() {
        let m = makeMachine()
        m.restrictToCurrentInterface("work", enabled: true)
        network.interfaceName = "en1"
        m.handleWake()
        XCTAssertFalse(m.isAtWork)
        m.restrictToCurrentInterface("work", enabled: false)
        XCTAssertTrue(m.isAtWork)
    }

    func testPauseUntilTomorrowDuringManualSession() {
        let m = makeMachine()
        m.pause(untilTomorrow: true)
        m.startSessionNow()
        time.addTimeInterval(90000)
        m.evaluateTick()
        m.handleSessionWindowClosedEarly()
        XCTAssertEqual(m.state, .countdown)
        XCTAssertNil(m.pauseEnd)
    }

    func testSleepAcrossEntireBreakStartsNewInterval() {
        let m = makeMachine()
        let cal = Calendar.current
        var lunch = BreakWindow(isEnabled: true)
        lunch.updateStart(from: time.addingTimeInterval(600), calendar: cal)
        lunch.updateEnd(from: time.addingTimeInterval(1800), calendar: cal)
        m.breakWindows = [lunch]
        time.addTimeInterval(4000)
        m.handleWake()
        XCTAssertEqual(m.remainingSeconds, 3600)
        XCTAssertEqual(sender.reminderSendCount, 0)
    }

    func testRestartRestoresOriginalDeadlineAfterDelayedNetwork() {
        let first = makeMachine()
        let deadline = first.targetFireDate
        time.addTimeInterval(1200)
        network.currentGatewayIP = nil
        let rebooted = makeMachine()
        XCTAssertEqual(rebooted.state, .offWork)
        time.addTimeInterval(20)
        network.currentGatewayIP = "work"
        rebooted.handleWake()
        XCTAssertEqual(rebooted.targetFireDate, deadline)
        XCTAssertEqual(rebooted.remainingSeconds, 2380)
        XCTAssertEqual(rebooted.countdownLength, 3600)
    }

    func testRestartPreservesSnoozeAndExtension() {
        let m = makeMachine()
        time.addTimeInterval(3600)
        m.evaluateTick()
        XCTAssertEqual(m.state, .awaitingUser)
        m.startSessionNow()
        m.snooze()
        time.addTimeInterval(200)
        let resumed = makeMachine()
        XCTAssertEqual(resumed.remainingSeconds, 400)
        resumed.extendCountdown()
        time.addTimeInterval(100)
        XCTAssertEqual(makeMachine().remainingSeconds, 900)
    }

    func testRestartOverdueSendsOnceAndRestoresDue() {
        _ = makeMachine()
        time.addTimeInterval(7200)
        let rebooted = makeMachine()
        rebooted.handleWake()
        XCTAssertEqual(rebooted.state, .awaitingUser)
        let again = makeMachine()
        again.handleWake()
        XCTAssertEqual(again.state, .awaitingUser)
        XCTAssertEqual(sender.reminderSendCount, 1)
    }

    func testRestartRestoresPausedTimeAndAccountsForExpiredPause() {
        let m = makeMachine()
        time.addTimeInterval(400)
        m.pause(minutes: 30)
        time.addTimeInterval(500)
        let paused = makeMachine()
        XCTAssertTrue(paused.isPaused)
        XCTAssertEqual(paused.remainingSeconds, 3200)
        time.addTimeInterval(1500)
        let resumed = makeMachine()
        XCTAssertEqual(resumed.remainingSeconds, 3000)
        resumed.pause()
        time.addTimeInterval(1000)
        let again = makeMachine()
        XCTAssertTrue(again.isPaused)
        again.togglePause()
        XCTAssertEqual(again.remainingSeconds, 3000)
    }

    func testRestartAfterNetworkChangeDiscardsDeadline() {
        _ = makeMachine()
        time.addTimeInterval(1200)
        network.currentGatewayIP = "home"
        XCTAssertEqual(makeMachine().state, .offWork)
        network.currentGatewayIP = "work"
        XCTAssertEqual(makeMachine().remainingSeconds, 3600)
    }

    func testRestartAcrossBreakUsesFreshInterval() {
        let m = makeMachine()
        var lunch = BreakWindow(isEnabled: true)
        lunch.updateStart(from: time.addingTimeInterval(600))
        lunch.updateEnd(from: time.addingTimeInterval(1200))
        m.breakWindows = [lunch]
        time.addTimeInterval(4000)
        let rebooted = makeMachine()
        rebooted.handleWake()
        XCTAssertEqual(rebooted.remainingSeconds, 3600)
        XCTAssertEqual(sender.reminderSendCount, 0)
    }

    func testRestartDuringManualStretchPreservesSchedule() {
        let m = makeMachine()
        let original = m.targetFireDate
        m.startSessionNow()
        time.addTimeInterval(30)
        XCTAssertEqual(makeMachine().targetFireDate, original)
    }

    func testVPNSetupKeepsDeadlineAndDefersDueReminderUntilConfirmed() {
        let m = makeMachine()
        let deadline = m.targetFireDate
        time.addTimeInterval(3595)
        network.currentGatewayIP = nil
        m.evaluateNetworkStatus(currentGateway: nil)
        XCTAssertTrue(m.isReconnecting)
        XCTAssertTrue(m.isAtWork)
        time.addTimeInterval(10)
        network.currentGatewayIP = "tunnel"
        network.interfaceName = "utun4"
        m.evaluateTick()
        XCTAssertEqual(m.targetFireDate, deadline)
        XCTAssertEqual(sender.reminderSendCount, 0)
        network.currentGatewayIP = "work"
        network.interfaceName = "en0"
        m.evaluateTick()
        m.evaluateTick()
        XCTAssertFalse(m.isReconnecting)
        XCTAssertEqual(m.state, .awaitingUser)
        XCTAssertEqual(sender.reminderSendCount, 1)
    }

    func testTunnelEventsCannotExtendGraceIndefinitely() {
        let m = makeMachine()
        network.interfaceName = "utun2"
        network.currentGatewayIP = "vpn"
        m.evaluateNetworkStatus(currentGateway: "vpn")
        time.addTimeInterval(29)
        m.evaluateTick()
        XCTAssertTrue(m.isReconnecting)
        time.addTimeInterval(1)
        m.evaluateTick()
        XCTAssertFalse(m.isReconnecting)
        XCTAssertEqual(m.state, .offWork)
        XCTAssertNil(m.targetFireDate)
        XCTAssertEqual(sender.reminderSendCount, 0)
    }

    func testReconnectionPreservesActiveExerciseButPhysicalDepartureClosesIt() {
        let m = makeMachine()
        var closed = 0
        m.onCloseSessionWindow = { closed += 1 }
        m.startSessionNow()
        m.markCurrentExerciseComplete()
        network.currentGatewayIP = nil
        m.evaluateNetworkStatus(currentGateway: nil)
        time.addTimeInterval(12)
        network.currentGatewayIP = "work"
        m.evaluateTick()
        XCTAssertEqual(m.state, .inSession)
        XCTAssertEqual(m.currentExerciseIndex, 1)
        XCTAssertEqual(closed, 0)
        m.evaluateNetworkStatus(currentGateway: nil)
        m.evaluateNetworkStatus(currentGateway: "home")
        XCTAssertEqual(m.state, .inSession)
        XCTAssertEqual(closed, 0)
        m.handleSessionWindowClosedEarly()
        XCTAssertEqual(m.state, .offWork)
    }

    func testNoGraceOnStartupOrAfterRemovingWorkGateway() {
        network.currentGatewayIP = nil
        let m = makeMachine()
        XCTAssertFalse(m.isReconnecting)
        XCTAssertFalse(m.isAtWork)
        m.evaluateNetworkStatus(currentGateway: "work")
        m.evaluateNetworkStatus(currentGateway: nil)
        XCTAssertTrue(m.isReconnecting)
        m.removeGateway("work")
        XCTAssertEqual(m.state, .offWork)
        XCTAssertFalse(m.isReconnecting)
    }

    func testVPNRequiresLivePhysicalGatewayAndInterface() {
        let office = GatewayRoute(gateway: "10.1.1.1", interface: "en0")
        let vpn = GatewayRoute(gateway: "10.2.2.2", interface: "utun0")
        let home = GatewayRoute(gateway: "192.168.1.1", interface: "en0")
        let active = [["InterfaceName": "en0", "Router": "10.1.1.1"]]
        XCTAssertEqual(GatewayRoute.resolve(primary: vpn, previous: office, services: active), office)
        XCTAssertEqual(GatewayRoute.resolve(primary: home, previous: office, services: active), home)
        XCTAssertEqual(GatewayRoute.resolve(primary: vpn, previous: nil, services: active), vpn)
        XCTAssertEqual(GatewayRoute.resolve(primary: vpn, previous: office, services: []), vpn)
        for service in [["InterfaceName": "en1", "Router": "10.1.1.1"],
                        ["InterfaceName": "en0", "Router": "192.168.1.1"]] {
            XCTAssertEqual(GatewayRoute.resolve(primary: vpn, previous: office, services: [service]), vpn)
        }
    }

    func testOvernightSleepAndRestartStartFreshCountdown() {
        let sleeping = makeMachine()
        time.addTimeInterval(16 * 3600)
        sleeping.handleWake()
        XCTAssertEqual(sleeping.state, .countdown)
        XCTAssertEqual(sleeping.remainingSeconds, 3600)
        XCTAssertEqual(sender.reminderSendCount, 0)

        time.addTimeInterval(3600)
        sleeping.evaluateTick()
        XCTAssertEqual(sleeping.state, .awaitingUser)
        XCTAssertEqual(sender.reminderSendCount, 1)
        time.addTimeInterval(16 * 3600)
        sleeping.handleWake()
        XCTAssertEqual(sleeping.state, .countdown)
        XCTAssertEqual(sleeping.remainingSeconds, 3600)
        XCTAssertEqual(sender.reminderSendCount, 1)

        time.addTimeInterval(16 * 3600)
        let rebooted = makeMachine()
        rebooted.handleWake()
        XCTAssertEqual(rebooted.state, .countdown)
        XCTAssertEqual(rebooted.remainingSeconds, 3600)
        XCTAssertEqual(sender.reminderSendCount, 1)
    }

    func testBreakStartPreservesActiveSessionUntilFinished() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var fakeNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12, minute: 29))!
        testDefaults.set("work", forKey: AppStateMachine.workGatewayDefaultsKey)
        let m = AppStateMachine(
            routineStore: RoutineStore(defaults: testDefaults),
            networkMonitor: network,
            notificationManager: sender,
            defaults: testDefaults,
            calendar: calendar,
            enableLiveTimers: false,
            clock: { fakeNow }
        )
        m.breakWindows = [BreakWindow(isEnabled: true, startHour: 12, startMinute: 30, endHour: 13, endMinute: 30)]
        var closed = 0
        m.onCloseSessionWindow = { closed += 1 }
        m.startSessionNow()

        fakeNow.addTimeInterval(90)
        m.evaluateTick()
        XCTAssertEqual(m.state, .inSession)
        XCTAssertEqual(closed, 0)
        XCTAssertTrue(m.isOnScheduledBreak)

        for _ in 0..<m.sessionRoutine.exercises.count {
            m.markCurrentExerciseComplete()
        }
        XCTAssertEqual(m.state, .offWork)
        XCTAssertTrue(m.isOnScheduledBreak)
        XCTAssertEqual(closed, 1)
    }

    func testManualSessionRejectsSnoozeAndCancelRestoresCountdown() {
        let m = makeMachine()
        let deadline = m.targetFireDate
        time.addTimeInterval(60)
        var closed = 0
        m.onCloseSessionWindow = { closed += 1 }

        m.startSessionNow()
        XCTAssertFalse(m.canSnooze)
        m.snooze()
        XCTAssertEqual(m.state, .inSession)
        XCTAssertEqual(closed, 0)

        m.cancelSessionEarly()
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(m.state, .countdown)
        XCTAssertEqual(m.targetFireDate, deadline)

        time.addTimeInterval(3540)
        m.evaluateTick()
        XCTAssertEqual(m.state, .awaitingUser)
        XCTAssertTrue(m.canSnooze)
        m.startSessionNow()
        XCTAssertTrue(m.canSnooze)
        m.snooze()
        XCTAssertEqual(m.state, .countdown)
        XCTAssertEqual(m.remainingSeconds, 600)
    }

    func testChangingIntervalPreservesElapsedTimeAndSnooze() {
        let m = makeMachine()
        time.addTimeInterval(50 * 60)
        m.intervalMinutes = 61
        XCTAssertEqual(m.state, .countdown)
        XCTAssertEqual(m.remainingSeconds, 11 * 60)

        m.intervalMinutes = 40
        XCTAssertEqual(m.state, .awaitingUser)
        XCTAssertEqual(sender.reminderSendCount, 1)

        m.snoozeMinutes = 10
        m.snooze()
        let snoozeDeadline = m.targetFireDate
        m.intervalMinutes = 90
        XCTAssertEqual(m.targetFireDate, snoozeDeadline)
        time.addTimeInterval(120)
        m.snoozeMinutes = 15
        XCTAssertEqual(m.remainingSeconds, 13 * 60)

        // Legacy savedReminder.v1 payload without optional isSnooze field must still decode.
        let legacyDeadline = time.addingTimeInterval(1234)
        let legacy: [String: Any] = [
            "savedAt": time.timeIntervalSinceReferenceDate,
            "phase": [
                "countdown": [
                    "deadline": legacyDeadline.timeIntervalSinceReferenceDate,
                    "length": 3600.0
                ]
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: legacy)
        testDefaults.set(data, forKey: "savedReminder.v1")
        let restored = makeMachine()
        XCTAssertEqual(restored.state, .countdown)
        XCTAssertEqual(restored.remainingSeconds, 1234, accuracy: 0.01)
    }

    func testIndefinitePausePersistsAcrossDepartureBreakAndRestart() {
        let m = makeMachine()
        m.pause()
        XCTAssertTrue(m.isPaused)
        XCTAssertNil(m.pauseEnd)

        m.evaluateNetworkStatus(currentGateway: "home")
        XCTAssertEqual(m.state, .offWork)
        m.evaluateNetworkStatus(currentGateway: "work")
        XCTAssertTrue(m.isPaused)

        time.addTimeInterval(16 * 3600)
        let rebooted = makeMachine()
        rebooted.handleWake()
        XCTAssertTrue(rebooted.isPaused)

        rebooted.togglePause()
        XCTAssertEqual(rebooted.state, .countdown)
        XCTAssertEqual(rebooted.remainingSeconds, 3600)
    }

    func testAddBreakWindowDefaultsToDisabledDaytime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let evening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 20, minute: 0))!
        testDefaults.set("work", forKey: AppStateMachine.workGatewayDefaultsKey)
        let m = AppStateMachine(
            routineStore: RoutineStore(defaults: testDefaults),
            networkMonitor: network,
            notificationManager: sender,
            defaults: testDefaults,
            calendar: calendar,
            enableLiveTimers: false,
            clock: { evening }
        )
        XCTAssertEqual(m.state, .countdown)
        m.addBreakWindow()
        let added = m.breakWindows.last!
        XCTAssertFalse(added.isEnabled)
        XCTAssertEqual(added.startHour, 15)
        XCTAssertEqual(added.endHour, 15)
        XCTAssertEqual(added.endMinute, 30)
        XCTAssertEqual(m.state, .countdown)
        XCTAssertFalse(m.isOnScheduledBreak)
    }

    func testRoutineOverridesMergeWithBundledUpdatesAndMigrateLegacy() throws {
        let v1 = RoutineDocument.fallback
        var editedV1 = v1
        editedV1.exercises[1].holdSeconds = 8
        editedV1.exercises[1].reps = 3
        editedV1.exercises[1].normalizeTiming()
        editedV1.exercises.swapAt(0, 1)
        let legacyData = try JSONEncoder().encode(editedV1)
        testDefaults.set(legacyData, forKey: RoutineStore.customRoutineDefaultsKey)

        var v2 = v1
        v2.exercises[0].cue = "Updated jaw cue"
        v2.exercises[1].cue = "Updated chin cue"
        v2.exercises.append(
            Exercise(
                id: "wrist_stretch",
                title: "Wrist Stretch",
                cue: "Gently extend wrist.",
                timingMode: .holdAndReps,
                durationSeconds: 20,
                holdSeconds: 10,
                reps: 2,
                bilateral: false,
                animation: .shoulderBladeReset
            )
        )

        let store = RoutineStore(defaults: testDefaults, baseRoutine: v2)
        XCTAssertNil(testDefaults.data(forKey: RoutineStore.customRoutineDefaultsKey))
        XCTAssertNotNil(testDefaults.data(forKey: RoutineStore.overridesDefaultsKey))
        XCTAssertEqual(store.routine.exercises.map(\.id).prefix(2), ["chin_tucks", "jaw_unload"])
        XCTAssertEqual(store.routine.exercises[0].holdSeconds, 8)
        XCTAssertEqual(store.routine.exercises[0].reps, 3)
        XCTAssertEqual(store.routine.exercises[0].cue, "Updated chin cue")
        XCTAssertEqual(store.routine.exercises[1].cue, "Updated jaw cue")
        XCTAssertEqual(store.routine.exercises.last?.id, "wrist_stretch")

        store.resetToDefaults()
        XCTAssertNil(testDefaults.data(forKey: RoutineStore.overridesDefaultsKey))
        XCTAssertFalse(store.isCustomized)
    }

    func testRouterMACNormalizationAndPinningRejectsSameIPDifferentRouter() {
        XCTAssertEqual(NetworkMonitor.normalizeMAC("AA-BB-CC-DD-EE-0F"), "aa:bb:cc:dd:ee:0f")
        XCTAssertEqual(NetworkMonitor.normalizeMAC("0:1:2:3:4:5"), "00:01:02:03:04:05")
        XCTAssertNil(NetworkMonitor.normalizeMAC("00:00:00:00:00:00"))
        XCTAssertNil(NetworkMonitor.normalizeMAC("ff:ff:ff:ff:ff:ff"))
        XCTAssertNil(NetworkMonitor.normalizeMAC("not-a-mac"))

        network.currentGatewayIP = "192.168.1.1"
        network.gatewayMAC = "AA:11:22:33:44:55"
        let m = AppStateMachine(
            routineStore: RoutineStore(defaults: testDefaults),
            networkMonitor: network,
            notificationManager: sender,
            defaults: testDefaults,
            enableLiveTimers: false,
            activeHolds: { [] },
            clock: { [unowned self] in self.time }
        )
        m.useCurrentGatewayAsWorkIP()
        XCTAssertTrue(m.isAtWork)
        XCTAssertEqual(m.requiredMACs["192.168.1.1"], "aa:11:22:33:44:55")

        // Pending ARP keeps the connection in grace rather than immediately dropping.
        network.gatewayMAC = nil
        m.evaluateNetworkStatus(currentGateway: "192.168.1.1")
        XCTAssertTrue(m.isReconnecting)
        XCTAssertTrue(m.isAtWork)

        // Same IP on a home router with a different MAC is rejected immediately.
        network.gatewayMAC = "bb:66:77:88:99:00"
        m.evaluateNetworkStatus(currentGateway: "192.168.1.1")
        XCTAssertFalse(m.isReconnecting)
        XCTAssertFalse(m.isAtWork)
        XCTAssertEqual(m.state, .offWork)

        // Clearing the MAC restriction allows matching by IP alone.
        m.restrictToCurrentMAC("192.168.1.1", enabled: false)
        XCTAssertTrue(m.isAtWork)
    }

    func testRepeatUnansweredRemindersRespectIdleHoldAndActions() {
        let m = makeMachine()
        m.repeatReminderEnabled = true
        m.repeatReminderMinutes = 10
        m.idleEnabled = true

        time.addTimeInterval(3600)
        m.evaluateTick()
        XCTAssertEqual(m.state, .awaitingUser)
        XCTAssertEqual(sender.reminderSendCount, 1)

        // Fires again after 10 minutes unanswered.
        time.addTimeInterval(600)
        m.evaluateTick()
        XCTAssertEqual(sender.reminderSendCount, 2)

        // Does not repeat while user is idle.
        idle = 600
        time.addTimeInterval(600)
        m.evaluateTick()
        XCTAssertEqual(sender.reminderSendCount, 2)
        idle = 0
        time.addTimeInterval(60)
        m.evaluateTick()
        XCTAssertEqual(sender.reminderSendCount, 3)

        // Snooze cancels repeats.
        m.snooze()
        XCTAssertEqual(m.state, .countdown)
        time.addTimeInterval(500)
        m.evaluateTick()
        XCTAssertEqual(sender.reminderSendCount, 3)

        // Skip cancels repeats and resets to full interval.
        time.addTimeInterval(100)
        m.evaluateTick()
        XCTAssertEqual(sender.reminderSendCount, 4)
        m.skip()
        XCTAssertEqual(m.state, .countdown)
        XCTAssertEqual(m.remainingSeconds, 3600)
        time.addTimeInterval(600)
        m.evaluateTick()
        XCTAssertEqual(sender.reminderSendCount, 4)
    }

    func testHoldsForMeetingsScreenSharingAndFocusModes() {
        let m = makeMachine()
        m.repeatReminderEnabled = true
        m.repeatReminderMinutes = 5

        // Due reminder arriving during a meeting is held silently without sending a notification.
        holds = [.meeting]
        time.addTimeInterval(3600)
        m.evaluateTick()
        XCTAssertEqual(m.state, .countdown)
        XCTAssertTrue(m.isReminderHeld)
        XCTAssertEqual(m.activeHoldReason, .meeting)
        XCTAssertEqual(m.menuBarCountdownText, "Held")
        XCTAssertEqual(m.menuBarIconName, "bell.slash.fill")
        XCTAssertEqual(sender.reminderSendCount, 0)

        // Disabling meeting hold lets the reminder deliver immediately.
        m.holdDuringMeetings = false
        XCTAssertEqual(m.state, .awaitingUser)
        XCTAssertEqual(sender.reminderSendCount, 1)

        // Screen sharing clears the delivered banner and suppresses repeats until free.
        let clearsBeforeHold = sender.clearCount
        holds = [.screenSharing]
        m.evaluateTick()
        XCTAssertTrue(m.isReminderHeld)
        XCTAssertEqual(m.activeHoldReason, .screenSharing)
        XCTAssertGreaterThan(sender.clearCount, clearsBeforeHold)
        time.addTimeInterval(600)
        m.evaluateTick()
        XCTAssertEqual(sender.reminderSendCount, 1)

        // Clearing screen sharing re-delivers the held reminder once.
        holds = []
        m.evaluateTick()
        XCTAssertFalse(m.isReminderHeld)
        XCTAssertEqual(sender.reminderSendCount, 2)

        // Focus hold suppresses reminders until toggled off.
        holds = [.focusMode]
        m.evaluateTick()
        XCTAssertEqual(m.activeHoldReason, .focusMode)
        m.holdDuringFocus = false
        XCTAssertFalse(m.isReminderHeld)
        XCTAssertEqual(sender.reminderSendCount, 3)
    }

    func testSkipStartsFullIntervalRecordsHistoryAndRejectsEarlyManualSession() {
        let m = makeMachine()
        m.recordHistory = true

        // Cannot skip an early manual session.
        m.startSessionNow()
        XCTAssertFalse(m.canSnooze)
        m.skip()
        XCTAssertEqual(m.state, .inSession)
        XCTAssertTrue(m.skippedHistory.isEmpty)
        m.cancelSessionEarly()

        // Skip from due state records skippedHistory and resets full 60m interval.
        time.addTimeInterval(3600)
        m.evaluateTick()
        XCTAssertEqual(m.state, .awaitingUser)
        m.skip()
        XCTAssertEqual(m.state, .countdown)
        XCTAssertEqual(m.remainingSeconds, 3600)
        XCTAssertEqual(m.skippedHistory.count, 1)
    }

    func testWorkdayAwareStreaksCompletionRateAndRecentActivity() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 10) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
        }

        // Monday Dec 28, 2026
        time = day(2026, 12, 28, 12)
        let m = makeMachine(calendar: calendar)
        m.workDays = [2, 3, 4, 5, 6] // Mon-Fri
        m.recordHistory = true

        // Complete sessions on Wed Dec 23, Thu Dec 24, Fri Dec 25, skip Sat/Sun weekend, and complete Mon Dec 28.
        let completedDates = [
            day(2026, 12, 23),
            day(2026, 12, 24),
            day(2026, 12, 25),
            day(2026, 12, 28, 10),
            day(2026, 12, 28, 11)
        ]
        for date in completedDates {
            time = date
            m.startSessionNow()
            for _ in 0..<m.sessionRoutine.exercises.count { m.markCurrentExerciseComplete() }
        }
        // Skip once on Mon Dec 28.
        time = day(2026, 12, 28, 12)
        m.evaluateTick()
        m.skip()

        XCTAssertEqual(m.todayCompletedCount, 2)
        XCTAssertEqual(m.currentStreak, 4) // Wed, Thu, Fri, Mon bridging Sat/Sun
        XCTAssertEqual(m.longestStreak, 4)
        XCTAssertEqual(m.completionRatePercentage, 83) // 5 / 6 = 83.3% -> 83

        let recent = m.recentActivity(days: 14)
        XCTAssertEqual(recent.count, 14)
        XCTAssertEqual(recent.last?.completed, 2)
        XCTAssertEqual(recent.last?.skipped, 1)

        // Advance to Wed Dec 30 (missing Tue Dec 29 workday) -> currentStreak breaks to 0, longest remains 4.
        time = day(2026, 12, 30, 10)
        XCTAssertEqual(m.currentStreak, 0)
        XCTAssertEqual(m.longestStreak, 4)
    }

    func testAutomationURLParsingAndExecution() {
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://start")!), .start)
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://snooze")!), .snooze(minutes: nil))
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://snooze?minutes=15")!), .snooze(minutes: 15))
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://skip")!), .skip)
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://extend")!), .extend(minutes: 10))
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://extend?minutes=20")!), .extend(minutes: 20))
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://pause?minutes=45")!), .pause(minutes: 45, untilTomorrow: false))
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://pause?until=tomorrow")!), .pause(minutes: nil, untilTomorrow: true))
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://resume")!), .resume)
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://toggle-pause")!), .togglePause)
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://focus?hold=on")!), .setFocusHold(true))
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://focus?hold=false")!), .setFocusHold(false))
        XCTAssertEqual(AutomationCommand.parse(URL(string: "devstretch://settings")!), .openSettings)

        // Malformed URLs rejected.
        XCTAssertNil(AutomationCommand.parse(URL(string: "https://example.com/start")!))
        XCTAssertNil(AutomationCommand.parse(URL(string: "devstretch://snooze?minutes=abc")!))
        XCTAssertNil(AutomationCommand.parse(URL(string: "devstretch://focus?hold=maybe")!))
        XCTAssertNil(AutomationCommand.parse(URL(string: "devstretch://unknown")!))

        // Execute commands against AppStateMachine.
        let m = makeMachine()
        m.perform(.extend(minutes: 20))
        XCTAssertEqual(m.remainingSeconds, 4800)

        m.perform(.pause(minutes: 45, untilTomorrow: false))
        XCTAssertTrue(m.isPaused)
        m.perform(.resume)
        XCTAssertEqual(m.state, .countdown)

        var focusHeld = false
        var openedSettings = false
        m.perform(.setFocusHold(true), onSetFocusHold: { focusHeld = $0 })
        m.perform(.openSettings, onOpenSettings: { openedSettings = true })
        XCTAssertTrue(focusHeld)
        XCTAssertTrue(openedSettings)

        time.addTimeInterval(4800)
        m.evaluateTick()
        m.perform(.snooze(minutes: 15))
        XCTAssertEqual(m.remainingSeconds, 900)
    }

    func testHotKeyComboRecordingAndValidation() {
        XCTAssertEqual(HotKeyCombo.defaultCombo.displayString, "⌃⌥⌘S")
        XCTAssertNil(HotKeyCombo.defaultCombo.validationError)

        // Standalone modifiers ignored; bare Escape cancels.
        XCTAssertEqual(HotKeyCombo.record(keyCode: UInt16(kVK_Command), modifierFlags: [.command]), .ignore)
        XCTAssertEqual(HotKeyCombo.record(keyCode: UInt16(kVK_Escape), modifierFlags: []), .cancel)

        // Bare key and Shift-only rejected.
        if case .rejected = HotKeyCombo.record(keyCode: UInt16(kVK_ANSI_S), modifierFlags: []) {
        } else { XCTFail("Expected bare key to be rejected") }
        if case .rejected = HotKeyCombo.record(keyCode: UInt16(kVK_ANSI_S), modifierFlags: [.shift]) {
        } else { XCTFail("Expected Shift-only shortcut to be rejected") }

        // Reserved Command-only shortcuts rejected.
        for reserved in [kVK_ANSI_Q, kVK_ANSI_C, kVK_Tab] {
            if case .rejected = HotKeyCombo.record(keyCode: UInt16(reserved), modifierFlags: [.command]) {
            } else { XCTFail("Expected Command-only shortcut \(reserved) to be rejected") }
        }

        // Valid combos accepted and formatted properly.
        if case let .accepted(combo) = HotKeyCombo.record(keyCode: UInt16(kVK_ANSI_S), modifierFlags: [.shift, .command]) {
            XCTAssertEqual(combo.displayString, "⇧⌘S")
        } else { XCTFail("Expected ⇧⌘S to be accepted") }

        if case let .accepted(combo) = HotKeyCombo.record(keyCode: UInt16(kVK_Space), modifierFlags: [.option]) {
            XCTAssertEqual(combo.displayString, "⌥Space")
        } else { XCTFail("Expected ⌥Space to be accepted") }

        if case let .accepted(combo) = HotKeyCombo.record(keyCode: UInt16(kVK_F12), modifierFlags: []) {
            XCTAssertEqual(combo.displayString, "F12")
        } else { XCTFail("Expected F12 to be accepted") }
    }

    func testAllDailyActivityIncludesOlderThanFourteenDaysAndMergesSkips() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12, minute: 0))!
        time = base
        let m = makeMachine(calendar: calendar)
        m.recordHistory = true

        // 30 days ago: 2 completed, 1 skipped
        time = calendar.date(byAdding: .day, value: -30, to: base)!
        for _ in 0..<2 {
            m.startSessionNow()
            for _ in 0..<m.routine.exercises.count { m.markCurrentExerciseComplete() }
        }
        m.evaluateTick()
        time.addTimeInterval(3600)
        m.evaluateTick()
        m.skip()

        // 20 days ago: 1 skipped only
        time = calendar.date(byAdding: .day, value: -20, to: base)!
        m.evaluateTick()
        time.addTimeInterval(3600)
        m.evaluateTick()
        m.skip()

        // Today: 1 completed
        time = base
        m.startSessionNow()
        for _ in 0..<m.routine.exercises.count { m.markCurrentExerciseComplete() }

        let recent = m.recentActivity(days: 14)
        let recentCompleted = recent.reduce(0) { $0 + $1.completed }
        let recentSkipped = recent.reduce(0) { $0 + $1.skipped }
        XCTAssertEqual(recentCompleted, 1)
        XCTAssertEqual(recentSkipped, 0)

        let all = m.allDailyActivity
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all[0].day, calendar.startOfDay(for: base))
        XCTAssertEqual(all[0].completed, 1)
        XCTAssertEqual(all[0].skipped, 0)

        let twentyDaysAgo = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -20, to: base)!)
        XCTAssertEqual(all[1].day, twentyDaysAgo)
        XCTAssertEqual(all[1].completed, 0)
        XCTAssertEqual(all[1].skipped, 1)

        let thirtyDaysAgo = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -30, to: base)!)
        XCTAssertEqual(all[2].day, thirtyDaysAgo)
        XCTAssertEqual(all[2].completed, 2)
        XCTAssertEqual(all[2].skipped, 1)
    }

    func testAllowAnyNetworkRunsWithoutGatewayAndRespectsSchedule() {
        let localNetwork = MockNetworkMonitor(initialGateway: nil)
        let m = AppStateMachine(
            routineStore: RoutineStore(defaults: testDefaults),
            networkMonitor: localNetwork,
            notificationManager: sender,
            defaults: testDefaults,
            enableLiveTimers: false,
            activeHolds: { [unowned self] in self.holds },
            clock: { [unowned self] in self.time }
        )

        XCTAssertTrue(m.needsNetworkSetup)
        XCTAssertEqual(m.state, .offWork)

        m.allowAnyNetwork = true
        XCTAssertFalse(m.needsNetworkSetup)
        XCTAssertTrue(m.isOnWorkNetwork)
        XCTAssertTrue(m.isAtWork)
        XCTAssertEqual(m.state, .countdown)

        m.workDays = []
        XCTAssertEqual(m.state, .offWork)
        XCTAssertEqual(m.statusTitle, "Day off")

        m.workDays = Set(1...7)
        XCTAssertEqual(m.state, .countdown)

        m.addGateway("10.0.0.1")
        m.allowAnyNetwork = false
        XCTAssertEqual(m.state, .offWork)
        XCTAssertFalse(m.isReconnecting)
        XCTAssertEqual(m.gateways, ["10.0.0.1"])
    }

    func testWorkingHoursStartStopOvernightAndActiveSessionPreservation() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        }

        time = utc(2026, 12, 29, 8, 30)
        let m = makeMachine(calendar: calendar)
        m.allowAnyNetwork = true
        m.workingHours = WorkingHoursWindow(isEnabled: true, startHour: 9, startMinute: 0, endHour: 18, endMinute: 0)

        XCTAssertEqual(m.state, .offWork)
        XCTAssertFalse(m.isAtWork)
        XCTAssertTrue(m.isOutsideWorkingHours)
        XCTAssertEqual(m.statusTitle, "Outside working hours")

        time = utc(2026, 12, 29, 9, 0)
        m.evaluateTick()
        XCTAssertEqual(m.state, .countdown)
        XCTAssertTrue(m.isAtWork)
        XCTAssertEqual(m.remainingSeconds, 3600)

        time = utc(2026, 12, 29, 17, 55)
        m.evaluateTick()
        m.startSessionNow()
        XCTAssertEqual(m.state, .inSession)

        time = utc(2026, 12, 29, 18, 5)
        m.evaluateTick()
        XCTAssertEqual(m.state, .inSession)
        XCTAssertFalse(m.isAtWork)

        for _ in 0..<m.routine.exercises.count { m.markCurrentExerciseComplete() }
        XCTAssertEqual(m.state, .offWork)
        XCTAssertTrue(m.isOutsideWorkingHours)

        // Equal start/end disables the working-hours restriction.
        time = utc(2026, 12, 29, 20, 0)
        m.workingHours = WorkingHoursWindow(isEnabled: true, startHour: 9, startMinute: 0, endHour: 9, endMinute: 0)
        XCTAssertTrue(m.isAtWork)
        XCTAssertEqual(m.state, .countdown)

        // Overnight shift: 22:00–06:00.
        time = utc(2026, 12, 29, 14, 0)
        m.workingHours = WorkingHoursWindow(isEnabled: true, startHour: 22, startMinute: 0, endHour: 6, endMinute: 0)
        XCTAssertFalse(m.isAtWork)
        XCTAssertEqual(m.state, .offWork)

        time = utc(2026, 12, 29, 23, 0)
        m.evaluateTick()
        XCTAssertTrue(m.isAtWork)
        XCTAssertEqual(m.state, .countdown)

        time = utc(2026, 12, 30, 0, 0)
        m.evaluateTick()
        XCTAssertTrue(m.isAtWork)
        XCTAssertEqual(m.state, .awaitingUser)

        time = utc(2026, 12, 30, 5, 30)
        m.evaluateTick()
        XCTAssertTrue(m.isAtWork)
        XCTAssertEqual(m.state, .awaitingUser)

        // Sleeping across 06:00 into the next shift starts a fresh countdown instead of firing a stale reminder.
        let beforeEnd = utc(2026, 12, 30, 5, 45)
        let afterEnd = utc(2026, 12, 30, 6, 15)
        let schedule = ReminderSchedule(
            days: Set(1...7),
            workingHours: m.workingHours,
            breaks: [],
            calendar: calendar
        )
        XCTAssertTrue(schedule.crossedTimeOff(from: beforeEnd, to: afterEnd))
        time = utc(2026, 12, 30, 22, 0)
        m.evaluateTick()
        XCTAssertEqual(m.state, .countdown)
        XCTAssertEqual(m.remainingSeconds, 3600)
    }
}
