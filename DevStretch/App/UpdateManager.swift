import AppKit
import Combine
import Sparkle

@MainActor
final class UpdateManager: NSObject, ObservableObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = UpdateManager()
    private var controller: SPUStandardUpdaterController?
    private weak var machine: AppStateMachine?
    private var observations = Set<AnyCancellable>()
    private var deferredInstall: (() -> Void)?

    @Published private(set) var canCheck = false
    @Published private(set) var availableVersion: String?
    var updater: SPUUpdater? { controller?.updater }
    var repository: URL? {
        guard let value = Bundle.main.infoDictionary?["DevStretchRepository"] as? String,
              value.hasPrefix("https://github.com/") else { return nil }
        return URL(string: value)
    }

    func start(_ machine: AppStateMachine) {
        guard controller == nil, Bundle.main.bundleURL.pathExtension == "app",
              let info = Bundle.main.infoDictionary,
              let feed = info["SUFeedURL"] as? String, feed.hasPrefix("https://"),
              let key = info["SUPublicEDKey"] as? String,
              Data(base64Encoded: key)?.count == 32 else { return }
        self.machine = machine
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        Publishers.MergeMany([
            updater.publisher(for: \.lastUpdateCheckDate).map { _ in () }.eraseToAnyPublisher(),
            updater.publisher(for: \.automaticallyChecksForUpdates).map { _ in () }.eraseToAnyPublisher(),
            updater.publisher(for: \.automaticallyDownloadsUpdates).map { _ in () }.eraseToAnyPublisher(),
            updater.publisher(for: \.updateCheckInterval).map { _ in () }.eraseToAnyPublisher()
        ]).receive(on: RunLoop.main).sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &observations)
        machine.$state.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, self.machine?.state != .inSession else { return }
            let install = self.deferredInstall
            self.deferredInstall = nil
            install?()
        }.store(in: &observations)
        controller.startUpdater()
    }

    func check() {
        guard canCheck, machine?.state != .inSession else { return }
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        availableVersion = update.displayVersionString
        return machine?.state != .inSession
    }

    func standardUserDriverWillFinishUpdateSession() { availableVersion = nil }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard machine?.state == .inSession else { return false }
        deferredInstall = installHandler
        return true
    }
}
