import Combine
import Foundation
import Network
import SystemConfiguration

@MainActor
protocol NetworkMonitoring: AnyObject {
    var currentGatewayIP: String? { get }
    var interfaceName: String? { get }
    var isConnected: Bool { get }
    var gatewayPublisher: AnyPublisher<String?, Never> { get }
    func refreshNow()
}

@MainActor
final class NetworkMonitor: ObservableObject, NetworkMonitoring {
    @Published private(set) var interfaceName: String?
    @Published private(set) var currentGatewayIP: String?
    @Published private(set) var isConnected: Bool = false

    var gatewayPublisher: AnyPublisher<String?, Never> {
        $currentGatewayIP.combineLatest($interfaceName).map { $0.0 }.eraseToAnyPublisher()
    }

    static func validGateway(_ value: String) -> Bool {
        IPv4Address(value) != nil || IPv6Address(value) != nil
    }

    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.devstretch.networkmonitor", qos: .utility)
    private var followUpTask: Task<Void, Never>?

    init() {
        refreshNow()
        startMonitoring()
    }

    deinit {
        monitor.cancel()
        followUpTask?.cancel()
    }

    func refreshNow() {
        let route = Self.readRoute()
        let gateway = route?.gateway
        if interfaceName != route?.interface { interfaceName = route?.interface }
        if currentGatewayIP != gateway {
            currentGatewayIP = gateway
        }
    }

    private func startMonitoring() {
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)


            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnected = satisfied
                if satisfied {
                    self.refreshNow()
                } else {
                    self.interfaceName = nil
                    self.currentGatewayIP = nil
                }

                // DHCP router keys in SCDynamicStore can populate slightly after NWPath becomes satisfied.
                self.followUpTask?.cancel()
                if satisfied {
                    self.followUpTask = Task { @MainActor [weak self] in
                        for delayMs in [450, 1500] {
                            try? await Task.sleep(for: .milliseconds(delayMs))
                            guard !Task.isCancelled, let self else { return }
                            self.refreshNow()
                        }
                    }
                }
            }
        }
        monitor.start(queue: monitorQueue)
    }

    /// Reads the active default gateway IP from macOS SystemConfiguration dynamic store.
    /// Works across Wi-Fi, Ethernet, and Thunderbolt docks without Location Services or SSID permissions.
    nonisolated static func readRoute() -> (gateway: String, interface: String?)? {
        guard let store = SCDynamicStoreCreate(nil, "com.devstretch.gateway" as CFString, nil, nil) else {
            return nil
        }

        let keys = [
            "State:/Network/Global/IPv4" as CFString,
            "State:/Network/Global/IPv6" as CFString
        ]

        for key in keys {
            if let value = SCDynamicStoreCopyValue(store, key) as? [String: Any],
               let router = value["Router"] as? String {
                let trimmed = router.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return (trimmed, value["PrimaryInterface"] as? String)
                }
            }
        }
        return nil
    }
}
