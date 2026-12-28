import AppKit
import SwiftUI

final class KeyableFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class SessionWindowController: NSObject, NSWindowDelegate {
    private var showingCompletion = false
    private var panel: KeyableFloatingPanel?
    private let stateMachine: AppStateMachine
    private var isClosingProgrammatically = false

    init(stateMachine: AppStateMachine) {
        self.stateMachine = stateMachine
        super.init()
    }

    func presentSessionPopup() {
        let panel = ensurePanel()

        if panel.isVisible && !showingCompletion {
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            return
        }
        showingCompletion = false
        let contentView = SessionPopupView(stateMachine: stateMachine)
        panel.contentView = NSHostingView(rootView: contentView)
        panel.setContentSize(NSSize(width: 470, height: 610))

        centerPanelOnActiveScreen(panel)

        // Properly foreground window for an LSUIElement (.accessory) menu bar app
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    func presentCompletion() {
        let panel = ensurePanel()
        showingCompletion = true
        panel.contentView = NSHostingView(rootView: CompletionView(stateMachine: stateMachine) { [weak self] in
            self?.closeSessionPopupProgrammatically()
        })
        panel.setContentSize(NSSize(width: 360, height: 240))
        centerPanelOnActiveScreen(panel)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    func closeSessionPopupProgrammatically() {
        guard let panel, panel.isVisible else { return }
        isClosingProgrammatically = true
        panel.close()
        isClosingProgrammatically = false
    }

    private func ensurePanel() -> KeyableFloatingPanel {
        if let panel {
            return panel
        }

        let rect = NSRect(x: 0, y: 0, width: 470, height: 600)
        let newPanel = KeyableFloatingPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newPanel.title = "DevStretch"
        newPanel.titleVisibility = .hidden
        newPanel.titlebarAppearsTransparent = true
        newPanel.isMovableByWindowBackground = true
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.isReleasedWhenClosed = false
        newPanel.hidesOnDeactivate = false
        newPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        newPanel.standardWindowButton(.zoomButton)?.isHidden = true
        newPanel.backgroundColor = .windowBackgroundColor
        newPanel.delegate = self

        self.panel = newPanel
        return newPanel
    }

    private func centerPanelOnActiveScreen(_ window: NSWindow) {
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
        let originY = visible.midY - (size.height / 2.0) + 16.0
        window.setFrameOrigin(NSPoint(x: round(originX), y: round(originY)))
    }

    func windowWillClose(_ notification: Notification) {
        panel?.contentView = nil
        guard !isClosingProgrammatically, !showingCompletion else { return }
        stateMachine.handleSessionWindowClosedEarly()
    }
}
