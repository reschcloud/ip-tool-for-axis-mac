// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// Simplified IPv4/host name/DNS configuration of a device.
public struct NetworkConfig: Sendable, Equatable {
    public var dhcp = true
    public var address = ""
    public var prefix = 24
    public var gateway = ""
    public var hostname = ""
    public var hostnameFromDHCP = false
    public var dnsFromDHCP = false
    public var dns: [String] = []
    public var deviceName = "eth0"
    /// IPv6 enabled; `nil` = the firmware doesn't offer the setting
    public var ipv6: Bool?
    /// Device only knows param.cgi
    public var legacy = false

    public init(dhcp: Bool = true, address: String = "", prefix: Int = 24, gateway: String = "",
                hostname: String = "", hostnameFromDHCP: Bool = false, dnsFromDHCP: Bool = false,
                dns: [String] = [], deviceName: String = "eth0", ipv6: Bool? = nil, legacy: Bool = false) {
        self.dhcp = dhcp; self.address = address; self.prefix = prefix; self.gateway = gateway
        self.hostname = hostname; self.hostnameFromDHCP = hostnameFromDHCP
        self.dnsFromDHCP = dnsFromDHCP; self.dns = dns; self.deviceName = deviceName
        self.ipv6 = ipv6; self.legacy = legacy
    }

    /// Checks the input.
    public func validate() throws(ConfigError) {
        if !dhcp {
            guard let a = ipv4Value(address) else { throw .init(tr(format: "Invalid IP address “%@”", address)) }
            guard (1...32).contains(prefix) else { throw .init(tr(format: "Invalid prefix /%d", prefix)) }
            if !gateway.isEmpty {
                guard let g = ipv4Value(gateway) else { throw .init(tr(format: "Invalid gateway “%@”", gateway)) }
                let mask = prefixMask(prefix)
                if a & mask != g & mask { throw .init(tr("The gateway is not in the subnet")) }
            }
        }
        if !hostnameFromDHCP && hostname.isEmpty { throw .init(tr("Host name missing")) }
        if !hostnameFromDHCP && !isValidHostname(hostname) {
            throw .init(tr(format: "Invalid host name “%@” (letters, digits and hyphens only)", hostname))
        }
        for d in dns where ipv4Value(d) == nil {
            throw .init(tr(format: "Invalid DNS server “%@”", d))
        }
    }
}

/// NTP client settings.
public struct NTPConfig: Sendable, Equatable {
    public var enabled = false
    /// Obtain servers via DHCP
    public var fromDHCP = false
    /// Static servers
    public var servers: [String] = []
    /// Servers currently in use (read only)
    public var active: [String] = []
    /// `nil` = unknown
    public var synced: Bool?
    /// Device only knows param.cgi
    public var legacy = false

    public init(enabled: Bool = false, fromDHCP: Bool = false, servers: [String] = [],
                active: [String] = [], synced: Bool? = nil, legacy: Bool = false) {
        self.enabled = enabled; self.fromDHCP = fromDHCP; self.servers = servers
        self.active = active; self.synced = synced; self.legacy = legacy
    }

    public func validate() throws(ConfigError) {
        for s in servers where s.isEmpty || s.contains(where: { " ,;/".contains($0) }) {
            throw .init(tr(format: "Invalid NTP server “%@”", s))
        }
        if enabled && !fromDHCP && servers.isEmpty {
            throw .init(tr("Specify at least one NTP server or choose “via DHCP”"))
        }
    }
}

/// Invalid input in a configuration.
public struct ConfigError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Host name per RFC 1123: labels of 1–63 letters, digits and hyphens (not at the start or end),
/// separated by dots, at most 253 characters.
public func isValidHostname(_ s: String) -> Bool {
    guard !s.isEmpty, s.count <= 253 else { return false }
    return s.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
        (1...63).contains(label.count) && label.first != "-" && label.last != "-"
            && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}

/// Rules for the initial administrator (as on Linux: at least 8 characters).
public func validateInitialPassword(user: String, password: String, repeated: String) throws(ConfigError) {
    if user.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty {
        throw .init(tr("User name and password required"))
    }
    if password != repeated { throw .init(tr("Passwords do not match")) }
    if password.count < 8 { throw .init(tr("Please use at least 8 characters")) }
}

// MARK: - Subnet masks

private func prefixMask(_ p: Int) -> UInt32 {
    p <= 0 ? 0 : UInt32.max << UInt32(32 - min(p, 32))
}

/// Accepts “24”, “/24” or “255.255.255.0”.
public func parsePrefix(_ s: String) throws(ConfigError) -> Int {
    var t = s.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("/") { t.removeFirst() }
    if let n = Int(t), (0...32).contains(n) { return n }
    guard let m = ipv4Value(t) else { throw .init(tr(format: "Invalid subnet mask “%@”", s)) }
    let ones = (~m).leadingZeroBitCount
    // The mask must consist of contiguous ones
    guard prefixMask(ones) == m else { throw .init(tr(format: "Invalid subnet mask “%@”", s)) }
    return ones
}

/// Turns 24 into “255.255.255.0”.
public func prefixToMask(_ p: Int) -> String {
    let m = prefixMask(p)
    return [24, 16, 8, 0].map { String((m >> UInt32($0)) & 0xFF) }.joined(separator: ".")
}
