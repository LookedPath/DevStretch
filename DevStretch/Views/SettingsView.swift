import AppKit
import SwiftUI
import UserNotifications

final class SettingsNavigation: ObservableObject {
    enum Page: String, CaseIterable {
        case general = "General", schedule = "Schedule", routine = "Routine", appearance = "Appearance", updates = "Updates"

        var icon: String {
            switch self {
            case .general: "gearshape"
            case .schedule: "calendar"
            case .routine: "figure.mind.and.body"
            case .appearance: "paintbrush"
            case .updates: "arrow.down.circle"
            }
        }
    }
    @Published var page: Page = .general
}

struct SettingsView: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var stateMachine: AppStateMachine
    @ObservedObject var networkMonitor: NetworkMonitor
    @ObservedObject var notificationManager: NotificationManager
    @ObservedObject var launchAtLoginManager: LaunchAtLoginManager
    var onClose: (() -> Void)? = nil

    @State private var saved = false
    @State private var hideFeedback: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            switch navigation.page {
            case .general:
                GeneralSettings(stateMachine: stateMachine, networkMonitor: networkMonitor,
                                notificationManager: notificationManager, launchAtLoginManager: launchAtLoginManager)
            case .schedule: ScheduleSettings(stateMachine: stateMachine)
            case .routine: RoutineSettings(store: stateMachine.routineStore)
            case .appearance: AppearanceSettings()
            case .updates: UpdateSettings(inSession: stateMachine.state == .inSession)
            }
            Divider()
            HStack {
                if saved {
                    Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { onClose?() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 580, height: 580)
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)) { _ in
            hideFeedback?.cancel()
            saved = true
            hideFeedback = Task {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { saved = false }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLoginManager.refreshStatus()
            Task { await notificationManager.refreshAuthorizationStatus() }
        }
    }
}

private struct GeneralSettings: View {
    @ObservedObject var stateMachine: AppStateMachine
    @ObservedObject var networkMonitor: NetworkMonitor
    @ObservedObject var notificationManager: NotificationManager
    @ObservedObject var launchAtLoginManager: LaunchAtLoginManager
    @State private var address = ""
    @ObservedObject private var shortcut = StretchShortcut.shared
    @State private var clearHistory = false

    var body: some View {
        Form {
            Section {
                startupSection
                Toggle("Start or show a stretch with ⌃⌥⌘S", isOn: Binding(
                    get: { shortcut.enabled }, set: { shortcut.configure($0) }
                ))
                if let error = shortcut.error { Text(error).foregroundStyle(.orange) }
            }
            Section("Work network") {
                HStack {
                    Text(stateMachine.workGatewayIP.isEmpty ? "Not configured" : stateMachine.isReconnecting ? "Reconnecting…" : stateMachine.isOnWorkNetwork ? "Connected" : "Away")
                    Spacer()
                    Button("Use Current Network") { stateMachine.useCurrentGatewayAsWorkIP() }
                        .disabled(networkMonitor.currentGatewayIP == nil || stateMachine.gateways.contains(networkMonitor.currentGatewayIP ?? ""))
                }
                DisclosureGroup("Advanced") {
                    Text("Current gateway \(networkMonitor.currentGatewayIP ?? "unavailable")")
                    ForEach(stateMachine.gateways, id: \.self) { gateway in
                        HStack {
                            Text(gateway).monospaced()
                            Spacer()
                            if let name = stateMachine.requiredInterfaces[gateway] {
                                Button("Allow any interface (currently \(name))") {
                                    stateMachine.restrictToCurrentInterface(gateway, enabled: false)
                                }
                            } else if gateway == networkMonitor.currentGatewayIP, let name = networkMonitor.interfaceName {
                                Button("Limit to \(name)") { stateMachine.restrictToCurrentInterface(gateway, enabled: true) }
                            }
                            Button("Remove") { stateMachine.removeGateway(gateway) }
                        }
                    }
                    HStack {
                        TextField("Gateway IP", text: $address)
                        Button("Add") { stateMachine.addGateway(address); address = "" }
                            .disabled(!NetworkMonitor.validGateway(address) || stateMachine.gateways.contains(address))
                    }
                }
                Text("Networks with the same router IP can match. Check the gateway before enabling reminders.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                HStack {
                    Text(permission)
                    Spacer()
                    Button("Test") { Task { await notificationManager.sendTestNotification() } }
                    Button("System Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                if let result = notificationManager.testResult { Text(result).font(.caption) }
                if let error = notificationManager.deliveryError { Text(error).foregroundStyle(.red) }
                Toggle("Exercise chimes", isOn: $chimes)
            }
            Section("History") {
                Toggle("Save completed sessions on this Mac", isOn: $stateMachine.recordHistory)
                if !stateMachine.history.isEmpty {
                    DisclosureGroup("Daily totals") {
                        ForEach(stateMachine.dailyHistory, id: \.day) { day in
                            LabeledContent(day.day.formatted(date: .abbreviated, time: .omitted), value: "\(day.count)")
                        }
                        Button("Clear History…") { clearHistory = true }
                            .confirmationDialog("Delete all local session history?", isPresented: $clearHistory, titleVisibility: .visible) {
                                Button("Delete History", role: .destructive) { stateMachine.clearHistory() }
                            }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @AppStorage("exerciseChimes") private var chimes = true

    private var permission: String {
        switch notificationManager.authorizationStatus {
        case .authorized: return "Allowed"
        case .provisional: return "Quiet delivery"
        case .denied: return "Blocked"
        default: return "Awaiting permission"
        }
    }

    private var startupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Startup", systemImage: "power.circle")
                .font(.headline)

            Toggle(
                "Launch DevStretch automatically at login",
                isOn: Binding(
                    get: { launchAtLoginManager.isEnabled },
                    set: { launchAtLoginManager.setEnabled($0) }
                )
            )

            if launchAtLoginManager.requiresApproval {
                HStack(spacing: 8) {
                    Text("Approval needed in System Settings → General → Login Items.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Button("Open Login Items…") {
                        launchAtLoginManager.openSystemLoginItemsSettings()
                    }
                    .controlSize(.small)
                }
            } else if let error = launchAtLoginManager.lastError {
                HStack(spacing: 8) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("Open Login Items…") {
                        launchAtLoginManager.openSystemLoginItemsSettings()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

}

private struct ScheduleSettings: View {
    @ObservedObject var stateMachine: AppStateMachine
    @State private var custom = false
    private let presets = [15, 30, 45, 60, 90]

    var body: some View {
        Form {
            Section("Working days") {
                HStack {
                    ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                        Toggle(Calendar.current.shortStandaloneWeekdaySymbols[day - 1], isOn: Binding(
                            get: { stateMachine.workDays.contains(day) },
                            set: { enabled in
                                if enabled { stateMachine.workDays.insert(day) }
                                else { stateMachine.workDays.remove(day) }
                            }
                        ))
                        .toggleStyle(.button)
                        .accessibilityLabel(Calendar.current.standaloneWeekdaySymbols[day - 1])
                    }
                }
                if stateMachine.workDays.isEmpty { Text("Automatic reminders are off.").foregroundStyle(.orange) }
            }
            Section("Reminders") {
                Stepper("Snooze · \(stateMachine.snoozeMinutes) min", value: $stateMachine.snoozeMinutes, in: 1...120)
                Toggle("Restart countdown after 5 minutes away", isOn: $stateMachine.idleEnabled)
                Picker("Remind me every", selection: Binding(
                    get: { custom || !presets.contains(stateMachine.intervalMinutes) ? 0 : stateMachine.intervalMinutes },
                    set: { minutes in
                        custom = minutes == 0
                        if !custom { stateMachine.intervalMinutes = minutes }
                    }
                )) {
                    ForEach(presets, id: \.self) { Text("\($0) minutes").tag($0) }
                    Text("Custom").tag(0)
                }
                if custom || !presets.contains(stateMachine.intervalMinutes) {
                    Stepper("\(stateMachine.intervalMinutes) minutes", value: $stateMachine.intervalMinutes, in: 1...240)
                }
            }
            Section {
                breakScheduleSection
                if stateMachine.breakWindows.hasOverlap {
                    Text("Overlapping breaks run continuously until the last one ends.").foregroundStyle(.orange)
                }
                if stateMachine.breakWindows.contains(where: { $0.isEnabled && $0.ranges.isEmpty }) {
                    Text("Choose different start and end times. Equal times disable a break.").foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var breakScheduleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Non-Working Hours & Breaks", systemImage: "cup.and.saucer")
                    .font(.headline)
                Spacer()
                Button {
                    stateMachine.addBreakWindow()
                } label: {
                    Label("Add Break", systemImage: "plus")
                }
                .controlSize(.small)
            }

            Text("Pause stretch reminders automatically during lunch or off-hours even while connected to your work network. A fresh countdown starts automatically when the break ends.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                ForEach($stateMachine.breakWindows) { $window in
                    breakWindowRow(window: $window)
                }
            }
        }
    }

    private func breakWindowRow(window: Binding<BreakWindow>) -> some View {
        HStack(spacing: 8) {
            Toggle("Enable break", isOn: window.isEnabled)
                .labelsHidden()
                .help("Enable or disable this non-working time window")

            TextField("Break name", text: window.name)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .frame(minWidth: 115, maxWidth: 160)

            DatePicker(
                "Break starts",
                selection: Binding<Date>(
                    get: { window.wrappedValue.startDate() },
                    set: { newDate in
                        var updated = window.wrappedValue
                        updated.updateStart(from: newDate)
                        window.wrappedValue = updated
                    }
                ),
                displayedComponents: .hourAndMinute
            )
            .labelsHidden()
            .frame(width: 82)

            Text("to")
                .font(.caption)
                .foregroundStyle(.secondary)

            DatePicker(
                "Break ends",
                selection: Binding<Date>(
                    get: { window.wrappedValue.endDate() },
                    set: { newDate in
                        var updated = window.wrappedValue
                        updated.updateEnd(from: newDate)
                        window.wrappedValue = updated
                    }
                ),
                displayedComponents: .hourAndMinute
            )
            .labelsHidden()
            .frame(width: 82)

            Spacer(minLength: 0)

            if stateMachine.breakWindows.count > 1 {
                Button {
                    stateMachine.removeBreakWindow(id: window.wrappedValue.id)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove break window")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .opacity(window.wrappedValue.isEnabled ? 1.0 : 0.72)
    }

}

private struct AppearanceSettings: View {
    @AppStorage("animationVisualStyle") private var animationStyleRaw = AnimationVisualStyle.anatomicalAtlas.rawValue
    @AppStorage("reduceMotion") private var reduceMotion = false
    @AppStorage("showCountdown") private var showCountdown = true
    @State private var previewKind: ExerciseAnimationKind = .upperTrapezius
    @State private var previewSide: StretchSide = .left

    private var selectedStyle: AnimationVisualStyle {
        AnimationVisualStyle(rawValue: animationStyleRaw) ?? .anatomicalAtlas
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show countdown in menu bar", isOn: $showCountdown)
                Toggle("Reduce motion", isOn: $reduceMotion)
            }
            Section { animationStyleComparisonSection }
        }
        .formStyle(.grouped)
    }

    private var animationStyleComparisonSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Animation Visual Style", systemImage: "figure.mind.and.body")
                .font(.headline)

            Picker("Style", selection: $animationStyleRaw) {
                ForEach(AnimationVisualStyle.allCases) { style in
                    Text(style.title).tag(style.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(selectedStyle.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.08), Color.primary.opacity(0.03)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )

                ExerciseAnimationView(
                    kind: previewKind,
                    side: previewSide,
                    styleOverride: selectedStyle
                )
                .padding(.top, 30)
                .padding(10)

                HStack {
                    Picker("Exercise", selection: $previewKind) {
                        Text("1. Jaw Unload").tag(ExerciseAnimationKind.jawUnload)
                        Text("2. Chin Tucks").tag(ExerciseAnimationKind.chinTucks)
                        Text("3. Upper Trap").tag(ExerciseAnimationKind.upperTrapezius)
                        Text("4. Levator Scapulae").tag(ExerciseAnimationKind.levatorScapulae)
                        Text("5. Shoulder Blades").tag(ExerciseAnimationKind.shoulderBladeReset)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 155)

                    Spacer()

                    if previewKind == .upperTrapezius || previewKind == .levatorScapulae {
                        Picker("Side", selection: $previewSide) {
                            Text("L").tag(StretchSide.left)
                            Text("R").tag(StretchSide.right)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 56)
                    }
                }
                .padding(10)
            }
            .frame(height: 285)
        }
    }

}

private struct RoutineSettings: View {
    @ObservedObject var store: RoutineStore
    @AppStorage("autoStartExerciseTimer") private var autoStart = true
    @AppStorage("autoAdvance") private var autoAdvance = false
    @State private var confirmingReset = false

    var body: some View {
        Form {
            Section {
                Toggle("Start timer automatically on each step", isOn: $autoStart)
                Toggle("Advance when the timer finishes", isOn: $autoAdvance)
            }
            Section {
                HStack {
                    Text("\(store.activeRoutine.countLabel) · \(store.activeRoutine.durationLabel)")
                        .font(.headline)
                    Spacer()
                    Button("Reset Defaults…") { confirmingReset = true }.disabled(!store.isCustomized)
                }
                ForEach(store.routine.exercises) { exercise in
                    DisclosureGroup {
                        HStack {
                            Toggle("Include in routine", isOn: Binding(
                                get: { !store.disabled.contains(exercise.id) },
                                set: { store.setEnabled($0, id: exercise.id) }
                            ))
                            .disabled(store.activeRoutine.exercises.count == 1 && !store.disabled.contains(exercise.id))
                            Spacer()
                            Button("Move Up") { store.move(exercise.id, by: -1) }
                                .disabled(store.routine.exercises.first?.id == exercise.id)
                            Button("Move Down") { store.move(exercise.id, by: 1) }
                                .disabled(store.routine.exercises.last?.id == exercise.id)
                        }
                        if exercise.timingMode == .timedWithReps {
                            stepper("Duration", exercise, \.durationSeconds, 10...300, "s")
                        } else {
                            stepper("Hold", exercise, \.holdSeconds, exercise.bilateral ? 5...120 : 2...60, "s")
                        }
                        stepper(exercise.bilateral ? "Sets per side" : "Repetitions", exercise, \.reps, 1...30, "")
                    } label: {
                        HStack {
                            Text(exercise.title).strikethrough(store.disabled.contains(exercise.id))
                            Spacer()
                            Text("\(exercise.durationSeconds)s").foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("Changes apply to your next session.")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Restore all exercise defaults?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Restore Defaults", role: .destructive) { store.resetToDefaults() }
        }
    }

    private func stepper(_ title: String, _ exercise: Exercise, _ path: WritableKeyPath<Exercise, Int>,
                         _ range: ClosedRange<Int>, _ suffix: String) -> some View {
        Stepper("\(title) · \(exercise[keyPath: path])\(suffix)", value: Binding(
            get: { exercise[keyPath: path] },
            set: { value in
                var edited = exercise
                edited[keyPath: path] = value
                store.updateExercise(edited)
            }
        ), in: range)
    }
}

private struct UpdateSettings: View {
    @ObservedObject private var updates = UpdateManager.shared
    let inSession: Bool

    var body: some View {
        Form {
            Section("DevStretch") {
                let info = Bundle.main.infoDictionary
                LabeledContent("Version", value: info?["CFBundleShortVersionString"] as? String ?? "Local")
                if let version = updates.availableVersion { Text("Version \(version) is available") }
                if let date = updates.updater?.lastUpdateCheckDate {
                    LabeledContent("Last checked", value: date.formatted())
                }
                if updates.updater != nil {
                    Button("Check for Updates…") { updates.check() }.disabled(!updates.canCheck || inSession)
                    if inSession { Text("Finish your stretch before checking for updates.") }
                } else {
                    Text("This local build has no signed update feed. Install a release build for automatic updates.")
                        .foregroundStyle(.secondary)
                }
            }
            if let updater = updates.updater {
                Section("Automatic updates") {
                    Toggle("Check automatically", isOn: Binding(
                        get: { updater.automaticallyChecksForUpdates }, set: { updater.automaticallyChecksForUpdates = $0 }))
                    Picker("Check frequency", selection: Binding(
                        get: { updater.updateCheckInterval }, set: { updater.updateCheckInterval = $0 })) {
                        Text("Daily").tag(86400.0)
                        Text("Weekly").tag(604800.0)
                    }.disabled(!updater.automaticallyChecksForUpdates)
                    Toggle("Download and install automatically", isOn: Binding(
                        get: { updater.automaticallyDownloadsUpdates }, set: { updater.automaticallyDownloadsUpdates = $0 }))
                        .disabled(!updater.automaticallyChecksForUpdates)
                }
            }
            if let repo = updates.repository ?? URL(string: "https://github.com/LookedPath/DevStretch") {
                Section("GitHub") {
                    Link("Release notes", destination: repo.appendingPathComponent("releases"))
                    Link("Repository", destination: repo)
                    Link("Report an issue", destination: repo.appendingPathComponent("issues/new"))
                }
            }
        }.formStyle(.grouped)
    }
}
