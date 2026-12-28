import SwiftUI

@main
struct DevStretchApp: App {
    @NSApplicationDelegateAdaptor(AppCoordinator.self) private var appDelegate
    @ObservedObject private var stateMachine: AppStateMachine = AppServices.shared.stateMachine

    var body: some Scene {
        MenuBarExtra {
            MenuBarDropdownView(
                stateMachine: stateMachine,
                networkMonitor: AppServices.shared.networkMonitor,
                onOpenSettings: {
                    AppServices.shared.settingsWindowController.showSettings()
                }
            )
        } label: {
            MenuBarLabelView(stateMachine: stateMachine)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarLabelView: View {
    @ObservedObject var stateMachine: AppStateMachine

    @AppStorage("showCountdown") private var showCountdown = true

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: stateMachine.menuBarIconName)
            if showCountdown { Text(stateMachine.menuBarCountdownText).monospacedDigit() }
        }
    }
}
