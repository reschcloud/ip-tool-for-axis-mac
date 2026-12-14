// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Device model. Reference: Linux internal/axis/device.go

/// `AxisDevice.source` values.
public enum DeviceSource {
    public static let mdns = "mDNS"
    public static let ssdp = "SSDP"
    public static let vapix = "VAPIX"
    /// Added by the user instead of discovered
    public static let manual = "Manual"
}

/// A discovered Axis device. Empty fields or `nil` mean “unknown”. The same type carries
/// partial updates that `merge` combines.
public struct AxisDevice: Sendable, Hashable {
    /// Serial number = MAC address without separators, upper case
    public var serial = ""
    /// Address or resolved/entered host name
    public var ip = ""
    public var port = 0
    /// Manual URL: "http" or "https" ("" = detect)
    public var scheme = ""
    /// HTTPS port from a manual URL (0 = default)
    public var httpsPort = 0
    /// IPv4 address behind a host name (`ip` stays the host name)
    public var resolvedIPv4 = ""
    /// All known IPv6 addresses (without zone); display: `preferredIPv6`
    public var ipv6: [String] = []
    /// Bookkeeping for `ipv6`: addresses from mDNS/DNS/manual input …
    public var ipv6Other: [String] = []
    /// … and the last complete neighbor-table list
    public var ipv6Neighbor: [String] = []
    /// Updates only: `ipv6` is the complete current neighbor list
    public var ipv6Full = false
    /// Network interface the device was discovered on / is reached through
    public var iface = ""
    public var name = ""
    /// From mDNS (without “.local”) or – if `hostnameSet` – read from/written to the device
    public var hostname = ""
    /// Host name comes from the device configuration (takes precedence over mDNS)
    public var hostnameSet = false
    public var model = ""
    public var firmware = ""
    public var needsSetup: Bool?
    /// Device information is only readable after logging in
    public var locked: Bool?
    /// Valid credentials are known (until `authFailed`)
    public var unlocked = false
    /// The last credentials used were rejected (until `unlocked`)
    public var authFailed = false
    /// State/protocol query has finished (even if unsuccessful)
    public var enriched = false
    /// Device speaks HTTPS
    public var https: Bool?
    /// The HTTPS certificate is trusted and valid for the host name (`certificateHostname`)
    public var certValid: Bool?
    public var online = false
    /// Updates only: the device has signed off (mDNS) → offline
    public var gone = false
    /// Last reply from the device (ping, HTTP, mDNS, SSDP)
    public var lastSeen: Date?
    /// Round-trip time of the last ping, `nil` = no reply (see `pingAt`)
    public var ping: Duration?
    /// Time of the last ping (`nil` = never)
    public var pingAt: Date?
    /// Has replied to a ping at least once
    public var pingable = false
    /// Address used for the last ping (all tried addresses without a reply)
    public var pingAddr = ""
    /// "mDNS", "SSDP", "VAPIX", "Manual" (see `DeviceSource`)
    public var source = ""
    /// The host name could not be resolved (`nil` = not determined, e.g. an IP address)
    public var resolveFailed: Bool?
    /// IPv4 address is outside the directly attached networks
    public var remoteIPv4: Bool?
    /// Preferred IPv6 address is outside the directly attached networks
    public var remoteIPv6: Bool?
    /// IPv4 is outside every local network and the device did not answer (ADR 0010)
    public var noRouteIPv4: Bool?

    public init(serial: String = "", ip: String = "", port: Int = 0, name: String = "",
                hostname: String = "", hostnameSet: Bool = false, model: String = "",
                firmware: String = "", needsSetup: Bool? = nil, locked: Bool? = nil,
                unlocked: Bool = false, authFailed: Bool = false, enriched: Bool = false,
                https: Bool? = nil, online: Bool = false, source: String = "",
                scheme: String = "", httpsPort: Int = 0, iface: String = "", ipv6: [String] = [],
                lastSeen: Date? = nil, gone: Bool = false) {
        self.serial = serial; self.ip = ip; self.port = port; self.name = name
        self.hostname = hostname; self.hostnameSet = hostnameSet; self.model = model
        self.firmware = firmware; self.needsSetup = needsSetup; self.locked = locked
        self.unlocked = unlocked; self.authFailed = authFailed; self.enriched = enriched
        self.https = https; self.online = online; self.source = source
        self.scheme = scheme; self.httpsPort = httpsPort; self.iface = iface; self.ipv6 = ipv6
        self.lastSeen = lastSeen; self.gone = gone
    }

    /// Identifies a device across discovery runs: serial number, otherwise the address
    /// including a non-default port.
    public var key: String {
        if !serial.isEmpty { return serial }
        if ip.isEmpty { return "" }
        return port != 0 && port != 80 ? joinHostPort(ip, port) : ip
    }

    /// address:port, empty if unknown.
    public var endpoint: String {
        ip.isEmpty ? "" : joinHostPort(ip, port == 0 ? 80 : port)
    }

    /// The IPv4 address, "" for IPv6-only devices and unresolved host names.
    public var ipv4: String {
        if !resolvedIPv4.isEmpty { return resolvedIPv4 }
        guard let a = IPAddr(ip), a.is4 else { return "" }
        return a.description
    }

    /// The address is an IP address (not a host name).
    public var isHostname: Bool { !ip.isEmpty && IPAddr(ip) == nil }

    /// Takes over all known fields from `u`.
    public mutating func merge(_ u: AxisDevice) {
        func set(_ dst: inout String, _ v: String) { if !v.isEmpty { dst = v } }
        set(&serial, u.serial)
        // A link-local address never replaces a routable one: mDNS often reports both.
        if !u.ip.isEmpty && !(isAnyLinkLocal(u.ip) && !ip.isEmpty && !isAnyLinkLocal(ip)) {
            if u.ip != ip {
                // Address changed (DHCP, mDNS, manual): drop metadata of the old address.
                resolvedIPv4 = ""; iface = ""; pingAddr = ""
                remoteIPv4 = nil; remoteIPv6 = nil; noRouteIPv4 = nil; resolveFailed = nil
                ipv6 = []; ipv6Other = []; ipv6Neighbor = []
                if let a = IPAddr(u.ip), a.is6, !u.ipv6Full { ipv6Other = [a.withoutZone.description] }
            }
            ip = u.ip
            if u.port != 0 { port = u.port }
        }
        set(&scheme, u.scheme)
        if u.httpsPort != 0 { httpsPort = u.httpsPort }
        set(&resolvedIPv4, u.resolvedIPv4)
        // State only applies to the address it was determined for.
        let sameAddr = u.ip.isEmpty || u.ip == ip
        set(&name, u.name)
        set(&iface, u.iface)
        // IPv6 addresses come from mDNS/DNS/manual input (incremental) and from the neighbor
        // table (complete list). The neighbor list must not remove mDNS/DNS addresses.
        for a in ipv6 where !ipv6Other.contains(a) && !ipv6Neighbor.contains(a) { ipv6Other.append(a) }
        if u.ipv6Full {
            ipv6Neighbor = u.ipv6
        } else {
            for a in u.ipv6 where !ipv6Other.contains(a) { ipv6Other.append(a) }
        }
        ipv6 = (ipv6Other + ipv6Neighbor).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        if let t = u.lastSeen, lastSeen.map({ t > $0 }) ?? true { lastSeen = t }
        // Older firmware announces “axis-<serial>” via mDNS regardless of the configured
        // host name – so the configured one takes precedence.
        if !u.hostname.isEmpty && (u.hostnameSet || !hostnameSet) { hostname = u.hostname }
        hostnameSet = hostnameSet || u.hostnameSet
        set(&model, u.model)
        set(&firmware, u.firmware)
        if source.isEmpty { source = u.source } // how the device was found first
        if let ns = u.needsSetup, sameAddr {
            needsSetup = ns
            if ns { unlocked = false; authFailed = false } // factory state: no users, no valid login
        }
        if let l = u.locked, sameAddr { locked = l }
        if let h = u.https, sameAddr { https = h }
        if let v = u.certValid, sameAddr { certValid = v }
        if let at = u.pingAt, pingAt.map({ at > $0 }) ?? true, sameAddr {
            ping = u.ping
            pingAt = at
            pingable = pingable || u.ping != nil
            set(&pingAddr, u.pingAddr)
        }
        enriched = enriched || u.enriched
        if let r = u.resolveFailed { resolveFailed = r }
        if let r = u.remoteIPv4 { remoteIPv4 = r }
        if let r = u.remoteIPv6 { remoteIPv6 = r }
        if let r = u.noRouteIPv4 { noRouteIPv4 = r }
        if u.unlocked {
            unlocked = true; authFailed = false
            needsSetup = false // valid login → a user exists
        } else if u.authFailed {
            unlocked = false; authFailed = true
        }
        // Online is only ever set, never cleared by missing information: devices go offline
        // by signing off (`gone`) or by missing signs of life (`DeviceRegistry.expire`).
        if u.gone { online = false } else if u.online { online = true }
    }

    /// “0.4 ms”, “no reply” or "" (not pinged yet).
    public var pingText: String {
        guard pingAt != nil else { return "" }
        guard let p = ping else { return tr("no reply") }
        let ms = Double(p.components.seconds) * 1000 + Double(p.components.attoseconds) / 1e15
        return ms < 10 ? String(format: "%.1f ms", ms) : "\(Int(ms)) ms"
    }

    /// Short state. `httpsOnly` = setting “Use HTTPS only”.
    public func status(httpsOnly: Bool = false) -> DeviceStatus {
        // Discovered via multicast, but unreachable: the address is not in any local network.
        // A ping would prove otherwise (stale classification).
        if noRouteIPv4 == true && !pingable { return .noRoute }
        if !online { return .offline }
        if resolveFailed == true { return .unresolved }
        // Before “No VAPIX response”: with HTTPS only, a device without HTTPS is never queried
        if httpsOnly && https == false { return .noHTTPS }
        if enriched && needsSetup == nil && locked == nil && !unlocked && !authFailed { return .noVAPIX }
        if needsSetup == true { return .noPassword }
        if authFailed { return .wrongPassword }
        if unlocked { return .loggedIn }
        if isAnyLinkLocal(ip) { return .linkLocal }
        return .notLoggedIn
    }

    /// “HTTPS”, “HTTP” or "" (unknown).
    public var connection: String {
        switch https {
        case nil: ""
        case true?: "HTTPS"
        case false?: "HTTP"
        }
    }

    /// Address of the web interface. `host` replaces the device address (double click on a
    /// host name or address cell); a zone stays in the URL then (`%25`), otherwise it is
    /// dropped. `defaultHTTPSPort` only differs in tests.
    public func webURLString(host: String? = nil, defaultHTTPSPort: Int = 443) -> String {
        var scheme = "http", port = self.port
        switch self.scheme {
        case "https": scheme = "https"; port = httpsPort != 0 ? httpsPort : defaultHTTPSPort
        case "http": break // explicitly given by the user, keep HTTP even if HTTPS is available
        default: if https == true { scheme = "https"; port = defaultHTTPSPort }
        }
        if port == 0 { port = scheme == "https" ? 443 : 80 }
        let urlHost: String
        if let host {
            urlHost = host.contains(":") ? "[" + host.replacingOccurrences(of: "%", with: "%25") + "]" : host
        } else {
            urlHost = ip.contains(":") ? "[\(IPAddr(ip)?.withoutZone.description ?? ip)]" : ip
        }
        if (scheme == "http" && port == 80) || (scheme == "https" && port == 443) {
            return "\(scheme)://\(urlHost)/"
        }
        return "\(scheme)://\(urlHost):\(port)/"
    }

    public func webURL(defaultHTTPSPort: Int = 443) -> URL? { URL(string: webURLString(defaultHTTPSPort: defaultHTTPSPort)) }

    /// A VAPIX client for the device that tries its IPv6 address first and falls back to IPv4.
    public func client(user: String = "", password: String = "", httpsOnly: Bool = false,
                       defaultHTTPSPort: Int = 443) -> VapixClient {
        VapixClient(host: ip, port: port, user: user, password: password, httpsOnly: httpsOnly,
                    httpsPort: httpsPort != 0 ? httpsPort : defaultHTTPSPort, scheme: scheme,
                    candidates: endpoints)
    }

    /// Addresses to try for VAPIX, in order of preference: the IPv6 address first (link-local
    /// with its zone), then IPv4, then the host name for a fresh DNS lookup. Empty when the
    /// device has no IPv6 address or is IPv6-only – then the host is dialled as it is.
    public var endpoints: [String] {
        guard !ip.isEmpty else { return [] }
        if let a = IPAddr(ip), a.is6 { return [] } // reached via IPv6 anyway
        let v6 = ipv6Endpoint
        guard !v6.isEmpty else { return [] }
        var out = [v6]
        if !ipv4.isEmpty { out.append(ipv4) }
        if !out.contains(ip) { out.append(ip) }
        return out
    }

    /// The IPv6 address to display (see `pickIPv6`).
    public var preferredIPv6: String { pickIPv6(ipv6, mac: serial) }

    /// Target for connections via IPv6, with zone for link-local (“fe80::…%en0”).
    public var ipv6Endpoint: String {
        let a = preferredIPv6
        return !a.isEmpty && isIPv6LinkLocal(a) && !iface.isEmpty ? a + "%" + iface : a
    }

    /// Scheme, host (with zone for link-local) and port of the web interface via IPv6 –
    /// protocol as determined via IPv4 or from a manual URL. host == "" without IPv6 address.
    public func webTargetIPv6(defaultHTTPSPort: Int = 443) -> (scheme: String, host: String, port: Int) {
        let host = ipv6Endpoint
        let http = port == 0 ? 80 : port
        switch scheme {
        case "https": return ("https", host, httpsPort != 0 ? httpsPort : defaultHTTPSPort)
        case "http": return ("http", host, http)
        default: return https == true ? ("https", host, defaultHTTPSPort) : ("http", host, http)
        }
    }

    /// Host name for a URL: mDNS names (stored without domain) get “.local”; a manually
    /// entered host name is used as is.
    public var webHostname: String {
        if hostname.isEmpty { return IPAddr(ip) == nil ? ip : "" }
        return hostname.contains(".") ? hostname : hostname + ".local"
    }

    /// The device requires a login we do not know yet.
    public var isLocked: Bool { locked == true && !unlocked }

    /// Can the first administrator be created? Yes in factory state or when the state is
    /// unknown. A configured device (also a locked one) needs a login instead; the API cannot
    /// change an existing password without one. An explicit answer of the device wins: in
    /// factory state the first user can be created even when the device info is locked.
    public var canCreateUser: Bool {
        if let ns = needsSetup { return ns }
        return !(isLocked || unlocked || authFailed)
    }

    /// Route classification for the Route column: "remote", "local", "no route" or "".
    public var route: String {
        if status() == .noRoute { return "no route" }
        guard remoteIPv4 != nil || remoteIPv6 != nil else { return "" }
        return remoteIPv4 == true || remoteIPv6 == true ? "remote" : "local"
    }
}

extension AxisDevice {
    /// Numeric sort key for the address column (IPv4 first, invalid/empty addresses last).
    public var ipSortKey: String {
        guard let a = IPAddr(ipv4.isEmpty ? ip : ipv4) else { return "~" + ip }
        return (a.is4 ? "4" : "6") + a.bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Device state as shown in the list (sorts in this order).
public enum DeviceStatus: Sendable, Equatable, CaseIterable, Comparable {
    case noRoute, offline, unresolved, noHTTPS, noVAPIX, noPassword, wrongPassword, loggedIn, linkLocal, notLoggedIn

    /// Localized label.
    public var label: String {
        switch self {
        case .noRoute: tr("Different subnet")
        case .offline: tr("Offline")
        case .unresolved: tr("Hostname not resolved")
        case .noVAPIX: tr("No VAPIX response")
        case .noHTTPS: tr("No HTTPS")
        case .noPassword: tr("No password set")
        case .wrongPassword: tr("Wrong password")
        case .loggedIn: tr("Logged in")
        case .linkLocal: tr("Link-local address")
        case .notLoggedIn: tr("Not logged in")
        }
    }
}

// MARK: - Helpers

/// Finds a MAC address in `s` and returns it as 12 upper-case hex digits.
public func normMAC(_ s: String) -> String {
    let re = /(?i)([0-9a-f]{2}[:-]?){5}[0-9a-f]{2}/
    guard let m = s.firstMatch(of: re) else { return "" }
    return String(m.output.0).replacing(":", with: "").replacing("-", with: "").uppercased()
}

/// Checks whether the MAC belongs to an Axis vendor prefix.
public func isAxisOUI(_ mac: String) -> Bool {
    ["00408C", "ACCC8E", "B8A44F", "E82725"].contains(String(mac.prefix(6)))
}
