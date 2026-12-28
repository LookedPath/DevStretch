import Carbon.HIToolbox
import AppKit
import SwiftUI

@MainActor
final class AppServices {
    static let shared = AppServices()

    let routineStore: RoutineStore
    let networkMonitor: NetworkMonitor
    let notificationManager: NotificationManager
    let launchAtLoginManager: LaunchAtLoginManager
    let stateMachine: AppStateMachine
    let sessionWindowController: SessionWindowController
    let settingsWindowController: SettingsWindowController

    private init() {
        let routineStore = RoutineStore()
        let networkMonitor = NetworkMonitor()
        let notificationManager = NotificationManager()
        let launchAtLoginManager = LaunchAtLoginManager()
        let stateMachine = AppStateMachine(
            routineStore: routineStore,
            networkMonitor: networkMonitor,
            notificationManager: notificationManager
        )
        let sessionWindowController = SessionWindowController(stateMachine: stateMachine)
        let settingsWindowController = SettingsWindowController(
            stateMachine: stateMachine,
            networkMonitor: networkMonitor,
            notificationManager: notificationManager,
            launchAtLoginManager: launchAtLoginManager
        )

        self.routineStore = routineStore
        self.networkMonitor = networkMonitor
        self.notificationManager = notificationManager
        self.launchAtLoginManager = launchAtLoginManager
        self.stateMachine = stateMachine
        self.sessionWindowController = sessionWindowController
        self.settingsWindowController = settingsWindowController

        stateMachine.onPresentSessionWindow = { [weak sessionWindowController] in
            sessionWindowController?.presentSessionPopup()
        }

        stateMachine.onSessionFinished = { [weak sessionWindowController] in
            sessionWindowController?.presentCompletion()
        }

        stateMachine.onCloseSessionWindow = { [weak sessionWindowController] in
            sessionWindowController?.closeSessionPopupProgrammatically()
        }

        notificationManager.onStartSessionFromNotification = { [weak stateMachine] in
            stateMachine?.startSessionNow()
        }

        notificationManager.onSnoozeFromNotification = { [weak stateMachine] in
            stateMachine?.snooze()
        }

        notificationManager.onSkipFromNotification = { [weak stateMachine] in
            stateMachine?.skip()
        }
    }

    func handleURL(_ url: URL) {
        guard let command = AutomationCommand.parse(url) else { return }
        stateMachine.perform(
            command,
            onSetFocusHold: { held in
                SystemActivityDetector.shared.setAutomationFocusHeld(held)
            },
            onOpenSettings: { [weak settingsWindowController] in
                settingsWindowController?.showSettings()
            }
        )
    }

    func handleDidFinishLaunching() {
        UpdateManager.shared.start(stateMachine)
        StretchShortcut.shared.configure(UserDefaults.standard.bool(forKey: "stretchShortcut"))
        NSApp.setActivationPolicy(.accessory)
        notificationManager.configureCategoriesAndRequestPermission()
        stateMachine.handleWake()
        launchAtLoginManager.refreshStatus()
    }
}

@MainActor
final class AppCoordinator: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppServices.shared.handleDidFinishLaunching()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            AppServices.shared.handleURL(url)
        }
    }
}

/// Register a single system hotkey without monitoring other keystrokes.
@MainActor
final class StretchShortcut: ObservableObject {
    static let shared = StretchShortcut()
    private static let comboDefaultsKey = "stretchShortcutCombo"

    @Published private(set) var enabled = false
    @Published private(set) var combo: HotKeyCombo
    @Published private(set) var error: String?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.comboDefaultsKey),
           let decoded = try? JSONDecoder().decode(HotKeyCombo.self, from: data),
           decoded.validationError == nil {
            combo = decoded
        } else {
            combo = .defaultCombo
        }
    }

    func configure(_ requested: Bool) {
        error = nil
        guard requested != enabled else { return }
        if requested {
            guard installHandlerIfNeeded() else { return }
            let registered = register(combo)
            guard let registered else {
                error = "Shortcut unavailable. Check for conflicts."
                return
            }
            hotKey = registered
        } else if let hotKey {
            UnregisterEventHotKey(hotKey)
            self.hotKey = nil
        }
        enabled = requested
        UserDefaults.standard.set(enabled, forKey: "stretchShortcut")
    }

    func setCombo(_ newCombo: HotKeyCombo) {
        error = nil
        if let validationError = newCombo.validationError {
            error = validationError
            return
        }
        let previous = combo
        if enabled {
            guard installHandlerIfNeeded() else { return }
            if let existing = hotKey {
                UnregisterEventHotKey(existing)
                hotKey = nil
            }
            if let registered = register(newCombo) {
                hotKey = registered
            } else {
                // Restore the previous binding so the user is never silently left without a shortcut.
                hotKey = register(previous)
                error = "Shortcut unavailable. Check for conflicts."
                return
            }
        }
        combo = newCombo
        if let encoded = try? JSONEncoder().encode(newCombo) {
            UserDefaults.standard.set(encoded, forKey: Self.comboDefaultsKey)
        }
    }

    func resetCombo() {
        setCombo(.defaultCombo)
    }

    private func installHandlerIfNeeded() -> Bool {
        if handler != nil { return true }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x44535452, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            Task { @MainActor in AppServices.shared.stateMachine.startSessionNow() }
            return noErr
        }, 1, &eventType, nil, &handler)
        guard result == noErr else {
            error = "Could not install shortcut."
            return false
        }
        return true
    }

    private func register(_ target: HotKeyCombo) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let result = RegisterEventHotKey(
            target.keyCode,
            target.carbonModifiers,
            EventHotKeyID(signature: 0x44535452, id: 1),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        return result == noErr ? ref : nil
    }
}
