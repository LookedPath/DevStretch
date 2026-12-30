import AppKit
import SwiftUI

struct MenuBarDropdownView: View {
    @ObservedObject private var updates = UpdateManager.shared
    @ObservedObject var stateMachine: AppStateMachine
    @ObservedObject var networkMonitor: NetworkMonitor
    let onOpenSettings: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var needsSetup: Bool {
        stateMachine.needsNetworkSetup && stateMachine.state == .offWork
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(stateMachine.statusTitle, systemImage: stateMachine.menuBarIconName)
                .font(.headline)
                .foregroundStyle(.primary)
            if stateMachine.state == .countdown && !stateMachine.isIdle && !stateMachine.isReconnecting && !stateMachine.isReminderHeld {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = stateMachine.remainingSeconds(at: context.date)
                    VStack(alignment: .leading, spacing: 13) {
                        Text(AppStateMachine.formatDetailedRemaining(remaining))
                            .font(.system(size: 30, weight: .medium, design: .rounded))
                            .monospacedDigit()
                        ProgressView(value: max(0, 1 - remaining / stateMachine.countdownLength))
                            .accessibilityLabel("Time until stretch")
                    }
                }
            } else {
                Text(stateMachine.statusSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if needsSetup {
                Button {
                    if networkMonitor.currentGatewayIP == nil { dismiss(); onOpenSettings() }
                    else { stateMachine.useCurrentGatewayAsWorkIP() }
                } label: {
                    Label(networkMonitor.currentGatewayIP == nil ? "Set Up Network…" : "Use Current Network",
                          systemImage: "network").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                startButton.buttonStyle(.bordered)
            } else {
                startButton.buttonStyle(.borderedProminent).controlSize(.large)
            }

            HStack {
                switch stateMachine.state {
                case .countdown where stateMachine.isReminderHeld:
                    Button("Snooze \(stateMachine.snoozeMinutes)m") { stateMachine.snooze() }
                    Button("Skip") { stateMachine.skip() }
                    Spacer()
                    pauseMenu
                case .countdown:
                    Button("Add 10 min") { stateMachine.extendCountdown() }
                    Spacer()
                    pauseMenu
                case .awaitingUser:
                    Button("Snooze \(stateMachine.snoozeMinutes)m") { stateMachine.snooze() }
                    Button("Skip") { stateMachine.skip() }
                    Spacer()
                    pauseMenu
                case .paused:
                    Button("Resume Reminders") { stateMachine.togglePause() }
                default: EmptyView()
                }
            }
            Divider()
            if updates.updater != nil {
                Button {
                    dismiss()
                    updates.check()
                } label: {
                    Label(updates.availableVersion.map { "Update to \($0)…" } ?? "Check for Updates…",
                          systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.plain)
                .disabled(!updates.canCheck || stateMachine.state == .inSession)
            }
            HStack {
                Button { dismiss(); onOpenSettings() } label: { Label("Settings…", systemImage: "gearshape") }
                    .keyboardShortcut(",", modifiers: .command)
                Spacer()
                Button { NSApplication.shared.terminate(nil) } label: { Label("Quit", systemImage: "power") }
                    .keyboardShortcut("q", modifiers: .command)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(width: 290)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var pauseMenu: some View {
        Menu("Pause") {
            Button("30 minutes") { stateMachine.pause(minutes: 30) }
            Button("1 hour") { stateMachine.pause(minutes: 60) }
            Button("Until tomorrow") { stateMachine.pause(untilTomorrow: true) }
            Divider()
            Button("Until resumed") { stateMachine.pause() }
        }
        .fixedSize()
    }

    private var startButton: some View {
        let active = stateMachine.state == .inSession
        return Button {
            dismiss()
            stateMachine.startSessionNow()
        } label: {
            Label(active ? "Show Active Session" : (needsSetup ? "Try a Stretch" : "Start Stretch"),
                  systemImage: active ? "arrow.up.forward.app.fill" : "play.fill")
                .frame(maxWidth: .infinity)
        }
    }
}
