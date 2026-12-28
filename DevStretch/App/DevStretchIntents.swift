import AppIntents
import Foundation

struct StartStretchIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Stretch Session"
    static let description = IntentDescription("Opens your guided desk stretch session in DevStretch.")
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppServices.shared.stateMachine.startSessionNow()
        }
        return .result()
    }
}

struct SnoozeStretchIntent: AppIntent {
    static let title: LocalizedStringResource = "Snooze Stretch Reminder"
    static let description = IntentDescription("Snoozes an active or held stretch reminder.")

    @Parameter(title: "Minutes")
    var minutes: Int?

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppServices.shared.stateMachine.snooze(minutes: minutes)
        }
        return .result()
    }
}

struct SkipStretchIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip Stretch Reminder"
    static let description = IntentDescription("Skips the current stretch reminder and starts a fresh interval.")

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppServices.shared.stateMachine.skip()
        }
        return .result()
    }
}

struct PauseRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Stretch Reminders"
    static let description = IntentDescription("Pauses DevStretch reminders for a duration, until tomorrow, or until resumed.")

    @Parameter(title: "Minutes")
    var minutes: Int?

    @Parameter(title: "Until Tomorrow", default: false)
    var untilTomorrow: Bool

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppServices.shared.stateMachine.pause(minutes: minutes, untilTomorrow: untilTomorrow)
        }
        return .result()
    }
}

struct ResumeRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Stretch Reminders"
    static let description = IntentDescription("Resumes paused DevStretch reminders.")

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppServices.shared.stateMachine.resume()
        }
        return .result()
    }
}

struct GetStretchStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Stretch Status"
    static let description = IntentDescription("Returns the current DevStretch reminder status and countdown.")

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let status = await MainActor.run {
            let machine = AppServices.shared.stateMachine
            return "\(machine.statusTitle) — \(machine.statusSubtitle)"
        }
        return .result(value: status)
    }
}

struct DevStretchFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Stretch Reminders"
    static let description: IntentDescription? = IntentDescription("Hold DevStretch reminders while this Focus is active.")

    @Parameter(title: "Hold Reminders", default: false)
    var holdReminders: Bool

    init() {
        self.holdReminders = false
    }

    init(holdReminders: Bool) {
        self.holdReminders = holdReminders
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: holdReminders ? "Hold stretch reminders" : "Allow stretch reminders")
    }

    static func suggestedFocusFilters(for context: FocusFilterSuggestionContext) async -> [DevStretchFocusFilter] {
        [DevStretchFocusFilter(holdReminders: true)]
    }

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            SystemActivityDetector.shared.setFocusFilterHeld(holdReminders)
            AppServices.shared.stateMachine.evaluateTick()
        }
        return .result()
    }
}

struct DevStretchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartStretchIntent(),
            phrases: [
                "Start a stretch in \(.applicationName)",
                "Open \(.applicationName)"
            ],
            shortTitle: "Start Stretch",
            systemImageName: "figure.flexibility"
        )
        AppShortcut(
            intent: SnoozeStretchIntent(),
            phrases: [
                "Snooze \(.applicationName)"
            ],
            shortTitle: "Snooze Reminder",
            systemImageName: "zzz"
        )
        AppShortcut(
            intent: SkipStretchIntent(),
            phrases: [
                "Skip stretch in \(.applicationName)"
            ],
            shortTitle: "Skip Reminder",
            systemImageName: "forward.end"
        )
        AppShortcut(
            intent: PauseRemindersIntent(),
            phrases: [
                "Pause \(.applicationName)"
            ],
            shortTitle: "Pause Reminders",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: ResumeRemindersIntent(),
            phrases: [
                "Resume \(.applicationName)"
            ],
            shortTitle: "Resume Reminders",
            systemImageName: "play.circle"
        )
    }
}
