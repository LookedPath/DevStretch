import Combine
import Foundation
import Network
import SystemConfiguration

struct GatewayRoute: Equatable {
    let gateway: String
    let interface: String?

    static func isTunnel(_ name: String?) -> Bool {
        guard let name else { return false }
        return ["utun", "tun", "tap", "ppp", "ipsec"].contains { name.hasPrefix($0) }
    }

    // Only keep the previous physical route if macOS still lists its router
    // on that exact interface. A VPN address alone cannot establish continuity.
    static func resolve(primary: GatewayRoute?, previous: GatewayRoute?,
                        services: [[String: Any]]) -> GatewayRoute? {
        guard primary == nil || isTunnel(primary?.interface),
              let previous, let name = previous.interface, name.hasPrefix("en"),
              services.contains(where: {
                  ($0["InterfaceName"] as? String) == name &&
                  ($0["Router"] as? String) == previous.gateway
              }) else { return primary }
        return previous
    }
}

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

    private var lastPhysicalRoute: GatewayRoute?
    private var pathKnown = false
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
        guard !pathKnown || isConnected else { return }
        let route = Self.readRoute(previous: lastPhysicalRoute)
        if let route, !GatewayRoute.isTunnel(route.interface) {
            lastPhysicalRoute = route
        }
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
                self.pathKnown = true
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
    nonisolated static func readRoute(previous: GatewayRoute?) -> GatewayRoute? {
        guard let store = SCDynamicStoreCreate(nil, "com.devstretch.gateway" as CFString, nil, nil) else {
            return nil
        }

        let keys = [
            "State:/Network/Global/IPv4" as CFString,
            "State:/Network/Global/IPv6" as CFString
        ]

        var primary: GatewayRoute?
        for key in keys {
            if let value = SCDynamicStoreCopyValue(store, key) as? [String: Any],
               let router = value["Router"] as? String {
                let trimmed = router.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    primary = GatewayRoute(gateway: trimmed, interface: value["PrimaryInterface"] as? String)
                    break
                }
            }
        }
        guard previous != nil, primary == nil || GatewayRoute.isTunnel(primary?.interface) else {
            return primary
        }
        let patterns = ["State:/Network/Service/[^/]+/IPv[46]"] as CFArray
        let services = SCDynamicStoreCopyMultiple(store, nil, patterns) as? [String: [String: Any]]
        return GatewayRoute.resolve(primary: primary, previous: previous,
                                    services: services.map { Array($0.values) } ?? [])
    }
}
