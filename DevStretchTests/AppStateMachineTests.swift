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
    private let network = MockNetworkMonitor(initialGateway: "work")
    private let sender = MockNotificationSender()

    private func makeMachine() -> AppStateMachine {
        testDefaults.set("work", forKey: AppStateMachine.workGatewayDefaultsKey)
        return AppStateMachine(routineStore: RoutineStore(defaults: testDefaults), networkMonitor: network,
                               notificationManager: sender, defaults: testDefaults, enableLiveTimers: false,
                               idleSeconds: { [unowned self] in self.idle },
                               clock: { [unowned self] in self.time })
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
        XCTAssertEqual(m.state, .offWork)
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
        XCTAssertEqual(m.state, .offWork)
        XCTAssertEqual(closed, 1)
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
}
