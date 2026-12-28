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
    }

    func handleDidFinishLaunching() {
        UpdateManager.shared.start(stateMachine)
        StretchShortcut.shared.configure(UserDefaults.standard.bool(forKey: "stretchShortcut"))
        NSApp.setActivationPolicy(.accessory)
        notificationManager.configureCategoriesAndRequestPermission()
        networkMonitor.refreshNow()
        launchAtLoginManager.refreshStatus()
    }
}

@MainActor
final class AppCoordinator: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppServices.shared.handleDidFinishLaunching()
    }
}

/// Register a single system hotkey without monitoring other keystrokes.
@MainActor
final class StretchShortcut: ObservableObject {
    static let shared = StretchShortcut()
    @Published private(set) var enabled = false
    @Published private(set) var error: String?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func configure(_ requested: Bool) {
        error = nil
        guard requested != enabled else { return }
        if requested {
            if handler == nil {
                var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
                let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                    var id = EventHotKeyID()
                    guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                            nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                          id.signature == 0x44535452, id.id == 1 else { return OSStatus(eventNotHandledErr) }
                    Task { @MainActor in AppServices.shared.stateMachine.startSessionNow() }
                    return noErr
                }, 1, &eventType, nil, &handler)
                guard result == noErr else { error = "Could not install shortcut."; return }
            }
            let result = RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(controlKey | optionKey | cmdKey),
                                             EventHotKeyID(signature: 0x44535452, id: 1),
                                             GetApplicationEventTarget(), 0, &hotKey)
            guard result == noErr else { error = "Shortcut unavailable. Check for conflicts."; return }
        } else if let hotKey {
            UnregisterEventHotKey(hotKey)
            self.hotKey = nil
        }
        enabled = requested
        UserDefaults.standard.set(enabled, forKey: "stretchShortcut")
    }
}
