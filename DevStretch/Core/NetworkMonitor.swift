import Combine
import Darwin
import Foundation
import Network
import SystemConfiguration

struct GatewayRoute: Equatable {
    let gateway: String
    let interface: String?
    let mac: String?

    init(gateway: String, interface: String?, mac: String? = nil) {
        self.gateway = gateway
        self.interface = interface
        self.mac = mac
    }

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
    var gatewayMAC: String? { get }
    var isConnected: Bool { get }
    var gatewayPublisher: AnyPublisher<String?, Never> { get }
    func refreshNow()
}

extension NetworkMonitoring {
    var gatewayMAC: String? { nil }
}

@MainActor
final class NetworkMonitor: ObservableObject, NetworkMonitoring {
    @Published private(set) var interfaceName: String?
    @Published private(set) var currentGatewayIP: String?
    @Published private(set) var gatewayMAC: String?
    @Published private(set) var isConnected: Bool = false

    var gatewayPublisher: AnyPublisher<String?, Never> {
        $currentGatewayIP.combineLatest($interfaceName, $gatewayMAC).map { $0.0 }.eraseToAnyPublisher()
    }

    static func validGateway(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return IPv4Address(trimmed) != nil || IPv6Address(trimmed) != nil
    }

    static func isLinkLocal(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("fe80:")
    }

    nonisolated static func normalizeMAC(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(6)
        for part in parts {
            guard (1...2).contains(part.count), let byte = UInt8(part, radix: 16) else { return nil }
            bytes.append(byte)
        }
        let normalized = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
        guard normalized != "00:00:00:00:00:00", normalized != "ff:ff:ff:ff:ff:ff" else { return nil }
        return normalized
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
        if gatewayMAC != route?.mac { gatewayMAC = route?.mac }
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
                    self.gatewayMAC = nil
                    self.currentGatewayIP = nil
                }

                // DHCP router keys in SCDynamicStore and ARP entries can populate slightly after NWPath becomes satisfied.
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

    /// Reads the active default gateway IP and its neighbor MAC address from macOS without extra permissions.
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
                    let iface = value["PrimaryInterface"] as? String
                    let mac = lookupNeighborMAC(gateway: trimmed, interface: iface)
                    primary = GatewayRoute(gateway: trimmed, interface: iface, mac: mac)
                    break
                }
            }
        }
        guard previous != nil, primary == nil || GatewayRoute.isTunnel(primary?.interface) else {
            return primary
        }
        let patterns = ["State:/Network/Service/[^/]+/IPv[46]"] as CFArray
        let services = SCDynamicStoreCopyMultiple(store, nil, patterns) as? [String: [String: Any]]
        let resolved = GatewayRoute.resolve(primary: primary, previous: previous,
                                            services: services.map { Array($0.values) } ?? [])
        if let previous, let resolved, resolved == previous {
            let refreshedMAC = lookupNeighborMAC(gateway: previous.gateway, interface: previous.interface) ?? previous.mac
            return GatewayRoute(gateway: previous.gateway, interface: previous.interface, mac: refreshedMAC)
        }
        return resolved
    }

    /// Queries the kernel ARP/NDP neighbor table via `sysctl(NET_RT_FLAGS, RTF_LLINFO)`.
    nonisolated static func lookupNeighborMAC(gateway: String, interface: String?) -> String? {
        let bareIP = gateway.split(separator: "%", maxSplits: 1).first.map(String.init) ?? gateway
        var targetV4 = in_addr()
        var targetV6 = in6_addr()
        let family: Int32
        if inet_pton(AF_INET, bareIP, &targetV4) == 1 {
            family = AF_INET
        } else if inet_pton(AF_INET6, bareIP, &targetV6) == 1 {
            family = AF_INET6
        } else {
            return nil
        }

        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, family, NET_RT_FLAGS, RTF_LLINFO]
        var len: Int = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &len, nil, 0) == 0, len > 0 else { return nil }

        var buffer = [UInt8](repeating: 0, count: len)
        var actualLen = len
        if sysctl(&mib, UInt32(mib.count), &buffer, &actualLen, nil, 0) != 0 {
            guard errno == ENOMEM else { return nil }
            actualLen = len * 2
            buffer = [UInt8](repeating: 0, count: actualLen)
            guard sysctl(&mib, UInt32(mib.count), &buffer, &actualLen, nil, 0) == 0 else { return nil }
        }

        guard let sdlDataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) else { return nil }
        let rtmHeaderSize = MemoryLayout<rt_msghdr>.size

        return buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + rtmHeaderSize <= actualLen {
                let rtm = raw.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self)
                let msglen = Int(rtm.rtm_msglen)
                guard msglen > 0, offset + msglen <= actualLen else { break }
                let msgEnd = offset + msglen
                let addrOffset = offset + rtmHeaderSize

                if addrOffset + 2 <= msgEnd {
                    let saLen = raw[addrOffset]
                    let saFamily = raw[addrOffset + 1]
                    let roundedLen = saLen > 0 ? ((Int(saLen) + 3) & ~3) : 4
                    let sdlOffset = addrOffset + roundedLen

                    var matchedIP = false
                    if family == AF_INET, saFamily == UInt8(AF_INET), addrOffset + MemoryLayout<sockaddr_in>.size <= msgEnd {
                        let sin = raw.loadUnaligned(fromByteOffset: addrOffset, as: sockaddr_in.self)
                        matchedIP = (sin.sin_addr.s_addr == targetV4.s_addr)
                    } else if family == AF_INET6, saFamily == UInt8(AF_INET6), addrOffset + MemoryLayout<sockaddr_in6>.size <= msgEnd {
                        var sin6 = raw.loadUnaligned(fromByteOffset: addrOffset, as: sockaddr_in6.self)
                        // KAME encodes interface index in bytes 2..3 for link-local IPv6 addresses.
                        if sin6.sin6_addr.__u6_addr.__u6_addr8.0 == 0xfe,
                           (sin6.sin6_addr.__u6_addr.__u6_addr8.1 & 0xc0) == 0x80 {
                            sin6.sin6_addr.__u6_addr.__u6_addr8.2 = 0
                            sin6.sin6_addr.__u6_addr.__u6_addr8.3 = 0
                        }
                        matchedIP = withUnsafeBytes(of: sin6.sin6_addr) { a in
                            withUnsafeBytes(of: targetV6) { b in a.elementsEqual(b) }
                        }
                    }

                    if matchedIP, sdlOffset + MemoryLayout<sockaddr_dl>.size <= msgEnd {
                        let sdl = raw.loadUnaligned(fromByteOffset: sdlOffset, as: sockaddr_dl.self)
                        let alen = Int(sdl.sdl_alen)
                        let nlen = Int(sdl.sdl_nlen)
                        let macStart = sdlOffset + sdlDataOffset + nlen
                        if sdl.sdl_family == UInt8(AF_LINK), alen == 6, macStart + 6 <= msgEnd {
                            var interfaceMatches = true
                            if let interface, !interface.isEmpty {
                                var ifBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                                if if_indextoname(UInt32(sdl.sdl_index), &ifBuf) != nil {
                                    interfaceMatches = (String(cString: ifBuf) == interface)
                                } else {
                                    interfaceMatches = false
                                }
                            }
                            if interfaceMatches {
                                let macString = (0..<6).map { String(format: "%02x", raw[macStart + $0]) }.joined(separator: ":")
                                if let normalized = normalizeMAC(macString) {
                                    return normalized
                                }
                            }
                        }
                    }
                }
                offset += msglen
            }
            return nil
        }
    }
}
