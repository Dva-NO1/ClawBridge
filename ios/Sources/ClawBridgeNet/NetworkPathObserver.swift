import Foundation
import ClawBridgeProtocol
#if canImport(Network)
import Network
#endif
#if canImport(Darwin)
import Darwin
#endif

// MARK: - Pure Smart Auto-Network State Machine (100% Isomorphic with Android RelaySocketClient.kt)

/// Deterministic policy for Wi-Fi / 5G·4G automatic mode switching:
/// 1. When `autoNetworkSwitchEnabled` is OFF or user manually pinned a mode on this exact `networkKey`, keep current mode.
/// 2. On `WIFI` / `ETHERNET`: proactively switch to `LAN` (`switchToLanAutoProbe`) unless this exact Wi-Fi
///    network already failed an automatic LAN probe (`autoProbeFailedNetworkKey == net.networkKey`) and fell back to WAN.
/// 3. On `CELLULAR` (5G/4G): proactively switch to `WAN` (`switchToWan`) whenever WAN Relay is configured or paired.
public func decideAutoNetworkAction(
    net: PhysicalNetworkSnapshot,
    currentMode: ConnectionMode,
    autoNetworkSwitchEnabled: Bool,
    isWanConfiguredOrPaired: Bool,
    manualOverrideNetworkKey: String?,
    autoProbeFailedNetworkKey: String?
) -> AutoNetworkDecision {
    if !autoNetworkSwitchEnabled {
        return .keepCurrent
    }
    if let manualOverrideNetworkKey, manualOverrideNetworkKey == net.networkKey {
        return .keepCurrent
    }

    if net.kind.isLocalLanCapable {
        if let autoProbeFailedNetworkKey, autoProbeFailedNetworkKey == net.networkKey {
            return .keepCurrent
        } else if currentMode != .lan {
            return .switchToLanAutoProbe(hint: "检测到 \(net.displayLabel)，已自动切换为内网直连...")
        } else {
            return .keepCurrent
        }
    } else if net.kind == .cellular {
        if currentMode != .wan && isWanConfiguredOrPaired {
            return .switchToWan(hint: "检测到 5G/4G 移动网络，已自动切换为外网中继")
        } else {
            return .keepCurrent
        }
    } else {
        return .keepCurrent
    }
}

// MARK: - POSIX BSD Interface & Subnet Broadcast Inspector (Penetrates utun VPNs without Location/SSID Permissions)

public struct BSDInterfaceDetails: Sendable, Equatable {
    public let name: String
    public let index: UInt32
    public let ipv4Address: String
    public let netmask: String
    public let broadcastAddress: String?
    public let isVirtualTunnel: Bool
    public let isCellular: Bool

    public var subnetFingerprint: String {
        "\(ipv4Address)/\(netmask)"
    }
}

public enum POSIXInterfaceInspector {
    public static func isVirtualTunnelName(_ name: String) -> Bool {
        let lower = name.lowercased()
        let tunnelPrefixes = ["utun", "ipsec", "ppp", "tun", "tap", "wg", "gif", "stf", "awdl", "llw", "anpi"]
        return tunnelPrefixes.contains { lower.hasPrefix($0) }
    }

    public static func isCellularInterfaceName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("pdp_ip") || lower.hasPrefix("rmnet") || lower.hasPrefix("ccmni")
    }

    public static func isCGNATOrFakeIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 100 && (64...127).contains(parts[1]) { return true }
        if parts[0] == 198 && (parts[1] == 18 || parts[1] == 19) { return true }
        if parts[0] == 169 && parts[1] == 254 { return true }
        return false
    }

    public static func activeIPv4Interfaces() -> [BSDInterfaceDetails] {
        #if canImport(Darwin)
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return []
        }
        defer { freeifaddrs(ifaddrPtr) }

        var results: [BSDInterfaceDetails] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let ifa = cursor?.pointee {
            defer { cursor = ifa.ifa_next }
            let flags = Int32(ifa.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: ifa.ifa_name)
            guard let ipv4 = ipv4String(from: addr) else { continue }
            if ipv4.hasPrefix("127.") { continue }

            let mask = ifa.ifa_netmask.flatMap { ipv4String(from: $0) } ?? "255.255.255.0"
            var bcast: String? = nil
            if (flags & IFF_BROADCAST) != 0, let dst = ifa.ifa_dstaddr {
                bcast = ipv4String(from: dst)
            }
            if bcast == nil {
                bcast = computeDirectedBroadcast(ip: ipv4, mask: mask)
            }

            let idx = if_nametoindex(ifa.ifa_name)
            results.append(
                BSDInterfaceDetails(
                    name: name,
                    index: idx,
                    ipv4Address: ipv4,
                    netmask: mask,
                    broadcastAddress: bcast,
                    isVirtualTunnel: isVirtualTunnelName(name),
                    isCellular: isCellularInterfaceName(name)
                )
            )
        }
        return results
        #else
        return []
        #endif
    }

    public static func primaryPhysicalLANInterface() -> BSDInterfaceDetails? {
        let candidates = activeIPv4Interfaces().filter { iface in
            !iface.isVirtualTunnel && !iface.isCellular && !isCGNATOrFakeIPv4(iface.ipv4Address)
        }
        return candidates.sorted { lhs, rhs in
            scoreLANInterface(lhs) > scoreLANInterface(rhs)
        }.first
    }

    public static func collectLANBroadcastTargets() -> [String] {
        var ordered: [String] = []
        var seen = Set<String>()
        func appendUnique(_ addr: String) {
            guard !addr.isEmpty, !seen.contains(addr) else { return }
            seen.insert(addr)
            ordered.append(addr)
        }

        for iface in activeIPv4Interfaces() where !iface.isVirtualTunnel && !iface.isCellular {
            if !isCGNATOrFakeIPv4(iface.ipv4Address), let bcast = iface.broadcastAddress {
                appendUnique(bcast)
            }
        }
        appendUnique("255.255.255.255")
        return ordered
    }

    public static func computeDirectedBroadcast(ip: String, mask: String) -> String? {
        guard let ipVal = parseIPv4UInt32(ip),
              let maskVal = parseIPv4UInt32(mask),
              maskVal != 0 else {
            return nil
        }
        let bcast = (ipVal & maskVal) | (~maskVal)
        let b0 = (bcast >> 24) & 0xFF
        let b1 = (bcast >> 16) & 0xFF
        let b2 = (bcast >> 8) & 0xFF
        let b3 = bcast & 0xFF
        return "\(b0).\(b1).\(b2).\(b3)"
    }

    private static func parseIPv4UInt32(_ str: String) -> UInt32? {
        let parts = str.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 <= 255 }) else { return nil }
        return (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
    }

    private static func scoreLANInterface(_ iface: BSDInterfaceDetails) -> Int {
        var score = 0
        if iface.name == "en0" { score += 50 }
        else if iface.name.hasPrefix("en") { score += 40 }
        if iface.ipv4Address.hasPrefix("192.168.") { score += 30 }
        else if iface.ipv4Address.hasPrefix("10.") { score += 25 }
        else if iface.ipv4Address.hasPrefix("172.") { score += 20 }
        return score
    }

    #if canImport(Darwin)
    private static func ipv4String(from sockaddrPtr: UnsafePointer<sockaddr>) -> String? {
        var addrIn = sockaddrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addrIn.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return nil
        }
        return String(cString: buffer)
    }
    #endif
}

// MARK: - Testable NetworkPathProviding & Production NWPathMonitor Observer

public protocol NetworkPathProviding: AnyObject, Sendable {
    func currentSnapshot() -> PhysicalNetworkSnapshot
    var snapshots: AsyncStream<PhysicalNetworkSnapshot> { get }
    func start()
    func stop()
}

public final class NetworkPathObserver: NetworkPathProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let monitorQueue: DispatchQueue
    private var latestSnapshot: PhysicalNetworkSnapshot
    private var continuations: [UUID: AsyncStream<PhysicalNetworkSnapshot>.Continuation] = [:]
    private var wifiAttachmentEpoch: UInt64 = 1
    private var wasLanAttachedLastSample: Bool = false
    private var isStarted = false

    #if canImport(Network)
    private var monitor: NWPathMonitor?
    #endif

    public init(
        monitorQueue: DispatchQueue = DispatchQueue(label: "com.clawbridge.net.path-observer", qos: .utility),
        initialSnapshot: PhysicalNetworkSnapshot = PhysicalNetworkSnapshot(
            kind: .other,
            networkKey: "init",
            displayLabel: "检测中"
        )
    ) {
        self.monitorQueue = monitorQueue
        self.latestSnapshot = initialSnapshot
    }

    /// Pure classification helper mirroring Android `PhysicalNetworkDetector.classifyCapabilities`
    /// while penetrating active `utun` VPN tunnels.
    public static func classifyCapabilities(
        epochOrHandle: UInt64,
        hasWifi: Bool,
        hasEthernet: Bool,
        hasCellular: Bool,
        isSatisfied: Bool = true,
        isVPNActive: Bool = false,
        bsdInterfaceName: String? = nil,
        subnetFingerprint: String? = nil
    ) -> PhysicalNetworkSnapshot {
        if !isSatisfied && !hasWifi && !hasEthernet && !hasCellular {
            return PhysicalNetworkSnapshot(
                kind: .none,
                networkKey: "none",
                displayLabel: "无网络",
                bsdInterfaceName: nil,
                isVPNActive: false
            )
        }

        let ifaceTag = bsdInterfaceName ?? "if"
        let subnetTag = subnetFingerprint.map { ":\($0)" } ?? ""

        if hasWifi {
            return PhysicalNetworkSnapshot(
                kind: .wifi,
                networkKey: "wifi:\(ifaceTag)\(subnetTag):\(epochOrHandle)",
                displayLabel: "Wi-Fi",
                bsdInterfaceName: bsdInterfaceName ?? "en0",
                isVPNActive: isVPNActive
            )
        }
        if hasEthernet {
            return PhysicalNetworkSnapshot(
                kind: .ethernet,
                networkKey: "eth:\(ifaceTag)\(subnetTag):\(epochOrHandle)",
                displayLabel: "有线局域网",
                bsdInterfaceName: bsdInterfaceName,
                isVPNActive: isVPNActive
            )
        }
        if hasCellular {
            return PhysicalNetworkSnapshot(
                kind: .cellular,
                networkKey: "cell:\(epochOrHandle)",
                displayLabel: "5G/4G 移动网",
                bsdInterfaceName: bsdInterfaceName,
                isVPNActive: isVPNActive
            )
        }
        if !isSatisfied {
            return PhysicalNetworkSnapshot(
                kind: .none,
                networkKey: "none",
                displayLabel: "无网络",
                bsdInterfaceName: nil,
                isVPNActive: false
            )
        }
        return PhysicalNetworkSnapshot(
            kind: .other,
            networkKey: "other:\(epochOrHandle)",
            displayLabel: "在线网络",
            bsdInterfaceName: bsdInterfaceName,
            isVPNActive: isVPNActive
        )
    }

    public func currentSnapshot() -> PhysicalNetworkSnapshot {
        lock.lock()
        let snap = latestSnapshot
        lock.unlock()
        if snap.networkKey == "init" {
            let probed = probeCurrentSystemSnapshot()
            if probed.networkKey != "init" {
                updateSnapshotIfNeeded(probed)
                return probed
            }
        }
        return snap
    }

    public var snapshots: AsyncStream<PhysicalNetworkSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(32)) { cont in
            self.lock.lock()
            let initial = self.latestSnapshot
            self.continuations[id] = cont
            self.lock.unlock()
            cont.yield(initial)
            cont.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations.removeValue(forKey: id)
                self.lock.unlock()
            }
        }
    }

    public func start() {
        #if canImport(Network)
        lock.lock()
        if isStarted {
            lock.unlock()
            return
        }
        isStarted = true
        let nwMonitor = NWPathMonitor()
        self.monitor = nwMonitor
        lock.unlock()

        nwMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let snapshot = self.buildSnapshot(from: path)
            self.updateSnapshotIfNeeded(snapshot)
        }
        nwMonitor.start(queue: monitorQueue)
        #endif
    }

    public func stop() {
        #if canImport(Network)
        lock.lock()
        let activeMonitor = monitor
        monitor = nil
        isStarted = false
        lock.unlock()
        activeMonitor?.cancel()
        #endif
    }

    private func probeCurrentSystemSnapshot() -> PhysicalNetworkSnapshot {
        let ifaces = POSIXInterfaceInspector.activeIPv4Interfaces()
        let vpnActive = ifaces.contains { $0.isVirtualTunnel }
        if let lanIface = POSIXInterfaceInspector.primaryPhysicalLANInterface() {
            return Self.classifyCapabilities(
                epochOrHandle: 1,
                hasWifi: true,
                hasEthernet: false,
                hasCellular: false,
                isSatisfied: true,
                isVPNActive: vpnActive,
                bsdInterfaceName: lanIface.name,
                subnetFingerprint: lanIface.subnetFingerprint
            )
        }
        if ifaces.contains(where: { $0.isCellular }) {
            return Self.classifyCapabilities(
                epochOrHandle: 1,
                hasWifi: false,
                hasEthernet: false,
                hasCellular: true,
                isSatisfied: true,
                isVPNActive: vpnActive
            )
        }
        return latestSnapshot
    }

    #if canImport(Network)
    private func buildSnapshot(from path: NWPath) -> PhysicalNetworkSnapshot {
        var hasWifi = false
        var hasEthernet = false
        var hasCellular = false
        var hasVPN = false
        var wifiOrEthBsdName: String?

        // Inspect all underlying interfaces so utun* VPN tunnels never mask physical Wi-Fi / 5G!
        for iface in path.availableInterfaces {
            if POSIXInterfaceInspector.isVirtualTunnelName(iface.name) {
                hasVPN = true
                continue
            }
            switch iface.type {
            case .wifi:
                hasWifi = true
                if wifiOrEthBsdName == nil { wifiOrEthBsdName = iface.name }
            case .wiredEthernet:
                hasEthernet = true
                if wifiOrEthBsdName == nil { wifiOrEthBsdName = iface.name }
            case .cellular:
                hasCellular = true
            case .other:
                if POSIXInterfaceInspector.isVirtualTunnelName(iface.name) {
                    hasVPN = true
                }
            case .loopback:
                break
            @unknown default:
                break
            }
        }

        let posixLAN = POSIXInterfaceInspector.primaryPhysicalLANInterface()
        if !hasVPN {
            hasVPN = POSIXInterfaceInspector.activeIPv4Interfaces().contains { $0.isVirtualTunnel }
        }

        let lanNow = hasWifi || hasEthernet
        let epoch: UInt64 = {
            lock.lock()
            defer { lock.unlock() }
            if lanNow && !wasLanAttachedLastSample {
                wifiAttachmentEpoch &+= 1
            }
            wasLanAttachedLastSample = lanNow
            return wifiAttachmentEpoch
        }()

        let isSatisfied = (path.status == .satisfied)
        let fingerprint = posixLAN?.subnetFingerprint
        let chosenBsdName = posixLAN?.name ?? wifiOrEthBsdName

        // When Subnet Fingerprint is present, use stable fingerprint key so VPN utun toggles don't churn networkKey
        return Self.classifyCapabilities(
            epochOrHandle: fingerprint != nil ? 1 : epoch,
            hasWifi: hasWifi,
            hasEthernet: hasEthernet,
            hasCellular: hasCellular,
            isSatisfied: isSatisfied,
            isVPNActive: hasVPN,
            bsdInterfaceName: chosenBsdName,
            subnetFingerprint: fingerprint
        )
    }
    #endif

    private func updateSnapshotIfNeeded(_ newSnapshot: PhysicalNetworkSnapshot) {
        let listeners: [AsyncStream<PhysicalNetworkSnapshot>.Continuation] = {
            lock.lock()
            defer { lock.unlock() }
            if latestSnapshot == newSnapshot {
                return []
            }
            latestSnapshot = newSnapshot
            return Array(continuations.values)
        }()
        for cont in listeners {
            cont.yield(newSnapshot)
        }
    }
}
