// Putting this device on the camera's access point, and getting back off it.
//
// macOS (`MacWifiJoiner`): `networksetup -setairportnetwork <iface> <ssid> [password]`, interface from
//   `networksetup -listallhardwareports`. The camera's network has no internet, so the Mac is offline while joined.
//   Secure firmware (1.30+) hides the SSID of its WPA2 AP; the join names it, so macOS probes for it directly. Not
//   used: `-addpreferredwirelessnetworkatindex` (it edits the saved-network list, usually needs admin rights, and only
//   joins after a Wi-Fi restart).
//   Leaving: macOS 14.4+ redacts the current SSID (networksetup says "not associated", ipconfig shows <redacted>), so
//   when the previous network is unknown we power-cycle Wi-Fi and let macOS rejoin its preferred network.
// iOS (`HotspotWifiJoiner`, compiled under #if os(iOS), not exercised yet): NEHotspotConfiguration, hidden first then
//   visible, joinOnce. Ported from fuji-bridge FujiBridge/WifiJoin.swift (MIT, Copyright (c) 2026 Thomas Marchand).
//   The app needs the Hotspot Configuration capability (com.apple.developer.networking.HotspotConfiguration) and
//   NSLocalNetworkUsageDescription; iOS shows "“Dial In” wants to join Wi-Fi network “FUJIFILM-…”".
import Foundation
#if os(iOS)
import NetworkExtension
#endif

public enum CameraNetwork {
    /// An interface's IPv4 address and netmask, both as one big-endian number (192.168.0.2 = 0xC0A80002).
    struct InterfaceAddress: Equatable {
        var interface: String
        var address: UInt32
        var netmask: UInt32

        /// In the same /24 as `host`, or on the same IP network going by the netmask. The /24 alone is not enough: an
        /// X-T30 II is 192.168.0.1 too, but gave its clients 192.168.42.2, 192.168.48.2 and 192.168.60.2.
        func isOnNetwork(of host: UInt32) -> Bool {
            address >> 8 == host >> 8 || (netmask != 0 && address & netmask == host & netmask)
        }

        /// "192.168.48.2/16"
        var description: String { "\(FujiPTPIP.ipv4String(address))/\(netmask.nonzeroBitCount)" }
    }

    /// Every IPv4 address of this device, or of one interface.
    static func interfaceAddresses(_ interface: String? = nil) -> [InterfaceAddress] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        func ipv4(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
            p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { p in
            let e = p.pointee
            let name = String(cString: e.ifa_name)
            guard let addr = e.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET), let mask = e.ifa_netmask,
                  interface == nil || name == interface else { return nil }
            return InterfaceAddress(interface: name, address: ipv4(addr), netmask: ipv4(mask))
        }
    }

    /// IPv4 addresses on Wi-Fi-like interfaces (en*) on the same IP network as `host`, the camera.
    public static func addresses(near host: String = FujiPTPIP.defaultHost, interface: String? = nil) -> Set<String> {
        guard let host = FujiPTPIP.ipv4(host) else { return [] }
        return Set(interfaceAddresses(interface).filter { $0.interface.hasPrefix("en") && $0.isOnNetwork(of: host) }
            .map { FujiPTPIP.ipv4String($0.address) })
    }

    /// Every IPv4 address on `interface` (to say which other network macOS moved Wi-Fi to).
    public static func allAddresses(interface: String) -> Set<String> {
        Set(interfaceAddresses(interface).map { FujiPTPIP.ipv4String($0.address) })
    }

    /// Waits until an address on `host`'s network appears that wasn't there `before`.
    public static func waitForAddress(near host: String = FujiPTPIP.defaultHost, interface: String? = nil,
                                      changedFrom before: Set<String> = [], timeout: Duration) async -> Set<String>? {
        let deadline = ContinuousClock.now + timeout
        repeat {
            if Task.isCancelled { return nil }
            let now = addresses(near: host, interface: interface)
            if !now.isEmpty && now != before { return now }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
        } while ContinuousClock.now < deadline
        return nil
    }
}

#if os(macOS)
/// Joins and leaves Wi-Fi networks with `networksetup` (no entitlement, no Location permission needed).
public struct MacWifiJoiner: Sendable {
    public let interface: String
    private let log: @Sendable (String) -> Void

    public init(interface: String, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.interface = interface
        self.log = log
    }

    /// "en0": the device listed under "Hardware Port: Wi-Fi".
    public static func wifiInterface() -> String? {
        guard let out = try? run(["-listallhardwareports"]).output else { return nil }
        return parseWifiInterface(out)
    }

    static func parseWifiInterface(_ out: String) -> String? {
        let lines = out.components(separatedBy: .newlines)
        for (i, line) in lines.enumerated() where line.hasPrefix("Hardware Port:") {
            let port = line.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces)
            guard port == "Wi-Fi" || port == "AirPort" else { continue }
            if i + 1 < lines.count, lines[i + 1].hasPrefix("Device:") {
                return lines[i + 1].dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// The network the Mac is on now, if macOS will say (often it won't: SSIDs are redacted without Location access).
    public func currentNetwork() -> String? {
        if let out = try? Self.run(["-getairportnetwork", interface]).output,
           let r = out.range(of: "Current Wi-Fi Network: ") {
            let name = out[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        if let out = try? Self.shell("/usr/sbin/ipconfig", ["getsummary", interface]).output {
            for line in out.components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("SSID : ") {
                    let name = String(t.dropFirst("SSID : ".count))
                    if !name.isEmpty && name != "<redacted>" { return name }
                }
            }
        }
        return nil
    }

    public func preferredNetworks() -> [String] {
        guard let out = try? Self.run(["-listpreferredwirelessnetworks", interface]).output else { return [] }
        return out.components(separatedBy: .newlines).dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// What `networksetup -setairportnetwork` said.
    enum JoinOutcome: Equatable {
        case joined
        /// "Could not find network …": no answer for that SSID (yet). Retryable right after a wake.
        case notFound(String)
        case failed(String)
    }

    /// networksetup often exits 0 on failure, so the text decides. Never echoes the password, even if a tool did.
    static func joinOutcome(status: Int32, output: String, password: String = "") -> JoinOutcome {
        var text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if !password.isEmpty { text = text.replacingOccurrences(of: password, with: "<redacted>") }
        if text.localizedCaseInsensitiveContains("could not find network") { return .notFound(text) }
        if status != 0 || text.localizedCaseInsensitiveContains("could not") || text.localizedCaseInsensitiveContains("failed")
            || text.localizedCaseInsensitiveContains("error") {
            return .failed(text.isEmpty ? "exit \(status)" : text)
        }
        return .joined
    }

    /// `networksetup -setairportnetwork <iface> <ssid> [password]` (macOS stores the password in the keychain). The
    /// caller should still wait for an address on the camera's subnet (`CameraNetwork.waitForAddress`).
    /// Hidden networks (secure firmware 1.30+: a Bluetooth-started WPA2 AP that doesn't broadcast its SSID): naming the
    /// SSID makes macOS probe for it directly, which a hidden AP answers; the scan list (and so a join by picking from it)
    /// never shows it. `HYPOTHESIS`: not yet observed against a secure body; the by-hand fallback is Other Network….
    public func join(_ creds: CameraWifiCredentials) throws {
        var args = ["-setairportnetwork", interface, creds.ssid]
        if !creds.password.isEmpty { args.append(creds.password) }
        log("networksetup -setairportnetwork \(interface) \(creds.ssid)\(creds.password.isEmpty ? "" : " ••••")\(creds.hidden ? " (hidden network: directed join)" : "")")
        let r = try Self.run(args)
        switch Self.joinOutcome(status: r.status, output: r.output, password: creds.password) {
        case .joined: return
        case .notFound(let text), .failed(let text): throw ImportError.wifiJoin("macOS couldn't join \(creds.ssid): \(text)")
        }
    }

    /// The first join after a Bluetooth wake: the AP can report "up" before it answers probes, and a hidden one is
    /// never in a cached scan, so "could not find network" is retried `attempts` times, `pause` apart. Other failures
    /// throw at once.
    public func joinAfterWake(_ creds: CameraWifiCredentials, attempts: Int = 3, pause: Duration = .seconds(3)) async throws {
        var attempt = 1
        while true {
            do {
                try join(creds)
                return
            } catch let ImportError.wifiJoin(why) where why.localizedCaseInsensitiveContains("could not find network") && attempt < attempts {
                attempt += 1
                log("\(creds.ssid) not answering yet\(creds.hidden ? " (hidden network)" : ""); trying again in \(pause) (\(attempt)/\(attempts))")
                try await Task.sleep(for: pause)
            }
        }
    }

    /// Back to the previous network: by name when known, else Wi-Fi off/on so macOS picks its preferred network.
    public func leave(cameraSSID: String, previous: String?) async {
        if let previous, previous != cameraSSID {
            log("rejoining \(previous)")
            if (try? join(CameraWifiCredentials(ssid: previous))) != nil { return }
            log("couldn't rejoin \(previous) by name; turning Wi-Fi off and on instead")
        } else {
            log("turning Wi-Fi off and on so macOS rejoins its usual network")
        }
        _ = try? Self.run(["-setairportpower", interface, "off"])
        try? await Task.sleep(for: .seconds(2))
        _ = try? Self.run(["-setairportpower", interface, "on"])
    }

    /// Drop the camera from the preferred list so the Mac doesn't hop onto it later. Usually needs admin rights;
    /// returns false (and the caller prints the sudo command) when refused.
    public func forget(_ ssid: String) -> Bool {
        guard let r = try? Self.run(["-removepreferredwirelessnetwork", interface, ssid]) else { return false }
        return r.status == 0 && !r.output.localizedCaseInsensitiveContains("error")
    }

    // MARK: Process

    struct Result { var status: Int32; var output: String }

    static func run(_ args: [String]) throws -> Result { try shell("/usr/sbin/networksetup", args) }

    static func shell(_ path: String, _ args: [String]) throws -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}
#endif

#if os(iOS)
/// iPhone: joins the camera's network with NEHotspotConfiguration (system prompt, join once). Not exercised yet.
/// Requires the Hotspot Configuration capability. iOS won't join for a backgrounded app.
public enum HotspotWifiJoiner {
    public static func join(_ creds: CameraWifiCredentials, host: String = FujiPTPIP.defaultHost,
                            log: @Sendable (String) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        guard !creds.ssid.isEmpty else { throw ImportError.wifiJoin("The camera did not provide a Wi-Fi network name.") }
        let lease = HotspotJoinRegistry.shared.begin(creds.ssid)
        var succeeded = false
        defer {
            if !succeeded, HotspotJoinRegistry.shared.isCurrent(creds.ssid, lease) {
                NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: creds.ssid)
            }
        }
        var lastError: ImportError?
        // Bluetooth-started APs hide their SSID; some firmware broadcasts it anyway, and a hidden join of a visible
        // network can fail: try the other way once (fuji-bridge).
        for hidden in creds.hidden ? [true, false] : [false, true] {
            try Task.checkCancellation()
            let cfg = creds.password.isEmpty
                ? NEHotspotConfiguration(ssid: creds.ssid)
                : NEHotspotConfiguration(ssid: creds.ssid, passphrase: creds.password, isWEP: false)
            cfg.hidden = hidden
            cfg.joinOnce = true
            do {
                try await apply(cfg, ssid: creds.ssid, lease: lease)
                log("iOS accepted \(creds.ssid) (\(hidden ? "hidden" : "visible"))")
            } catch let e as NSError where e.domain == NEHotspotConfigurationErrorDomain {
                switch NEHotspotConfigurationError(rawValue: e.code) {
                case .alreadyAssociated:
                    log("already on \(creds.ssid)")
                case .userDenied:
                    throw ImportError.wifiJoin("Joining \(creds.ssid) was cancelled.")
                default:
                    lastError = .wifiJoin("iOS couldn't join \(creds.ssid): \(e.localizedDescription)")
                    continue
                }
            }
            try Task.checkCancellation()
            // apply() returns when iOS accepts the configuration, not when the phone is on the network.
            // An unchanged DHCP address is valid after an alreadyAssociated answer. A stale pre-join address alone
            // is not evidence; confirm the current Wi-Fi interface and, when entitled, the SSID/BSSID.
            if await CameraNetwork.waitForAddress(near: host, interface: "en0", timeout: .seconds(15)) != nil {
                try Task.checkCancellation()
                if let network = await NEHotspotNetwork.fetchCurrent() {
                    try Task.checkCancellation()
                    guard network.ssid == creds.ssid else {
                        lastError = .wifiJoin("This iPhone is still on another Wi-Fi network. Join \(creds.ssid) and try again.")
                        continue
                    }
                    if !creds.bssid.isEmpty, network.bssid.lowercased() != creds.bssid.lowercased() {
                        throw ImportError.wifiJoin("This Wi-Fi network belongs to a different camera. Connect to \(creds.ssid) and try again.")
                    }
                }
                try Task.checkCancellation()
                log("on the camera's network; en0 has \(CameraNetwork.interfaceAddresses("en0").map(\.description))")
                succeeded = true
                return
            }
            try Task.checkCancellation()
            log("no address on the camera's network; en0 has \(CameraNetwork.interfaceAddresses("en0").map(\.description))")
            lastError = .wifiJoin("This iPhone didn't end up on \(creds.ssid).")
        }
        throw lastError ?? .wifiJoin("Couldn't join \(creds.ssid).")
    }

    /// Forget the camera network (joinOnce also drops it when the app leaves the foreground).
    public static func leave(_ ssid: String) {
        HotspotJoinRegistry.shared.invalidate(ssid)
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
    }

    /// iOS may keep a system join prompt open after its task is cancelled. The late callback must not revive that
    /// network or remove a later session's configuration. A per-SSID lease identifies only this opening attempt.
    private static func apply(_ cfg: NEHotspotConfiguration, ssid: String, lease: UUID) async throws {
        let waiter = WirelessCallbackWait<Void>()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                guard waiter.install(cont) else { return }
                NEHotspotConfigurationManager.shared.apply(cfg) { error in
                    if waiter.isCancelled, HotspotJoinRegistry.shared.isCurrent(ssid, lease) {
                        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
                    }
                    if let error { waiter.finish(.failure(error)) } else { waiter.finish(.success(())) }
                }
            }
            try Task.checkCancellation()
        } onCancel: {
            waiter.finish(.failure(CancellationError()))
            if HotspotJoinRegistry.shared.isCurrent(ssid, lease) {
                NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
            }
        }
    }
}

private final class HotspotJoinRegistry: @unchecked Sendable {
    static let shared = HotspotJoinRegistry()
    private let lock = NSLock()
    private var leases: [String: UUID] = [:]

    func begin(_ ssid: String) -> UUID {
        lock.withLock { let id = UUID(); leases[ssid] = id; return id }
    }

    func isCurrent(_ ssid: String, _ id: UUID) -> Bool { lock.withLock { leases[ssid] == id } }
    func invalidate(_ ssid: String) { lock.withLock { leases[ssid] = nil } }
}
#endif
