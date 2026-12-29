import AppKit
import Combine
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSToolbarDelegate {
    private let navigation = SettingsNavigation()
    private var identifiers: [NSToolbarItem.Identifier] {
        SettingsNavigation.Page.allCases.map { NSToolbarItem.Identifier($0.rawValue) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let page = SettingsNavigation.Page(rawValue: id.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = page.rawValue
        item.image = NSImage(systemSymbolName: page.icon, accessibilityDescription: page.rawValue)
        item.target = self
        item.action = #selector(selectPage(_:))
        return item
    }

    @objc private func selectPage(_ sender: NSToolbarItem) {
        if let page = SettingsNavigation.Page(rawValue: sender.itemIdentifier.rawValue) {
            navigation.page = page
            window?.toolbar?.selectedItemIdentifier = sender.itemIdentifier
        }
    }

    private var window: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private let stateMachine: AppStateMachine
    private let networkMonitor: NetworkMonitor
    private let notificationManager: NotificationManager
    private let launchAtLoginManager: LaunchAtLoginManager

    init(
        stateMachine: AppStateMachine,
        networkMonitor: NetworkMonitor,
        notificationManager: NotificationManager,
        launchAtLoginManager: LaunchAtLoginManager
    ) {
        self.stateMachine = stateMachine
        self.networkMonitor = networkMonitor
        self.notificationManager = notificationManager
        self.launchAtLoginManager = launchAtLoginManager
        super.init()

        navigation.$page
            .receive(on: RunLoop.main)
            .sink { [weak self] page in
                let id = NSToolbarItem.Identifier(page.rawValue)
                if self?.window?.toolbar?.selectedItemIdentifier != id {
                    self?.window?.toolbar?.selectedItemIdentifier = id
                }
            }
            .store(in: &cancellables)
    }

    func showSettings() {
        networkMonitor.refreshNow()
        launchAtLoginManager.refreshStatus()
        Task {
            await notificationManager.refreshAuthorizationStatus()
        }

        let window = ensureWindow()
        if !window.isVisible {
            centerOnActiveScreen(window)
        }

        // Defer one tick so MenuBarExtra popover dismissal completes first,
        // then bring the standard (.normal level) window to the front cleanly.
        DispatchQueue.main.async {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }

    func closeSettings() {
        window?.close()
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            return window
        }

        let rootView = SettingsView(
            navigation: navigation,
            stateMachine: stateMachine,
            networkMonitor: networkMonitor,
            notificationManager: notificationManager,
            launchAtLoginManager: launchAtLoginManager,
            onClose: { [weak self] in
                self?.closeSettings()
            }
        )

        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 580),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "DevStretch Settings"
        let toolbar = NSToolbar(identifier: "DevStretch.Settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        newWindow.toolbarStyle = .preference
        newWindow.toolbar = toolbar
        toolbar.selectedItemIdentifier = NSToolbarItem.Identifier(navigation.page.rawValue)
        newWindow.isReleasedWhenClosed = false
        // Normal window level so Settings goes behind other apps whenever unfocused
        newWindow.level = .normal
        newWindow.collectionBehavior = [.moveToActiveSpace]
        newWindow.contentView = NSHostingView(rootView: rootView)

        self.window = newWindow
        return newWindow
    }

    private func centerOnActiveScreen(_ window: NSWindow) {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let screen = targetScreen else {
            window.center()
            return
        }

        let visible = screen.visibleFrame
        let size = window.frame.size
        let originX = visible.midX - (size.width / 2.0)
        let originY = visible.midY - (size.height / 2.0)
        window.setFrameOrigin(NSPoint(x: round(originX), y: round(originY)))
    }
}
