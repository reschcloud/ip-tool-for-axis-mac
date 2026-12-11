// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// A discovered Axis device. Empty fields or `nil` mean “unknown”.
public struct AxisDevice: Sendable, Hashable {
    /// Serial number = MAC address without separators, upper case
    public var serial = ""
    public var ip = ""
    public var port = 0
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
    public var online = false
    /// "mDNS", "SSDP", "VAPIX", "IP scan"
    public var source = ""

    public init(serial: String = "", ip: String = "", port: Int = 0, name: String = "",
                hostname: String = "", hostnameSet: Bool = false, model: String = "",
                firmware: String = "", needsSetup: Bool? = nil, locked: Bool? = nil,
                unlocked: Bool = false, authFailed: Bool = false, enriched: Bool = false,
                https: Bool? = nil, online: Bool = false, source: String = "") {
        self.serial = serial; self.ip = ip; self.port = port; self.name = name
        self.hostname = hostname; self.hostnameSet = hostnameSet; self.model = model
        self.firmware = firmware; self.needsSetup = needsSetup; self.locked = locked
        self.unlocked = unlocked; self.authFailed = authFailed; self.enriched = enriched
        self.https = https; self.online = online; self.source = source
    }

    /// Identifies a device across discovery runs.
    public var key: String { serial.isEmpty ? ip : serial }

    /// IP:port, empty if unknown.
    public var endpoint: String {
        ip.isEmpty ? "" : "\(ip):\(port == 0 ? 80 : port)"
    }

    /// Takes over all known fields from `u`.
    public mutating func merge(_ u: AxisDevice) {
        func set(_ dst: inout String, _ v: String) { if !v.isEmpty { dst = v } }
        set(&serial, u.serial)
        // A link-local address never replaces a routable one: mDNS often reports both.
        if !u.ip.isEmpty && !(isLinkLocal(u.ip) && !ip.isEmpty && !isLinkLocal(ip)) {
            ip = u.ip
            if u.port != 0 { port = u.port }
        }
        // State only applies to the address it was determined for.
        let sameAddr = u.ip.isEmpty || u.ip == ip
        set(&name, u.name)
        // Older firmware announces “axis-<serial>” via mDNS regardless of the configured
        // host name – so the configured one takes precedence.
        if !u.hostname.isEmpty && (u.hostnameSet || !hostnameSet) {
            hostname = u.hostname
        }
        hostnameSet = hostnameSet || u.hostnameSet
        set(&model, u.model)
        set(&firmware, u.firmware)
        if source.isEmpty { source = u.source } // how the device was found first
        if let ns = u.needsSetup, sameAddr {
            needsSetup = ns
            if ns { // factory state: no users, hence no valid login either
                unlocked = false; authFailed = false
            }
        }
        if let l = u.locked, sameAddr { locked = l }
        if let h = u.https, sameAddr { https = h }
        enriched = enriched || u.enriched
        if u.unlocked {
            unlocked = true; authFailed = false
            needsSetup = false // valid login → a user exists
        } else if u.authFailed {
            unlocked = false; authFailed = true
        }
        online = u.online
    }

    /// Short state. `httpsOnly` = setting “Use HTTPS only”.
    public func status(httpsOnly: Bool = false) -> DeviceStatus {
        switch true {
        case !online: .offline
        case httpsOnly && https == false: .noHTTPS
        case needsSetup == true: .noPassword
        case authFailed: .wrongPassword
        case isLinkLocal(ip): .linkLocal
        case unlocked: .loggedIn
        default: .notLoggedIn
        }
    }

    /// “HTTPS”, “HTTP” or "" (unknown).
    public var connection: String {
        switch https {
        case nil: ""
        case true?: "HTTPS"
        case false?: "HTTP"
        }
    }

    /// Address of the web interface.
    public func webURL(httpsPort: Int = 443) -> URL? {
        if https == true {
            return URL(string: httpsPort == 443 ? "https://\(ip)/" : "https://\(ip):\(httpsPort)/")
        }
        if port != 0 && port != 80 {
            return URL(string: "http://\(ip):\(port)/")
        }
        return URL(string: "http://\(ip)/")
    }

    /// The device requires a login we do not know yet.
    public var isLocked: Bool { locked == true && !unlocked }
}

extension AxisDevice {
    /// Numeric sort key for the IP column (invalid/empty addresses last).
    public var ipSortKey: UInt64 { ipv4Value(ip).map(UInt64.init) ?? UInt64.max }
}

/// Device state as shown in the list (sorts in this order).
public enum DeviceStatus: Sendable, Equatable, CaseIterable, Comparable {
    case offline, noHTTPS, noPassword, wrongPassword, linkLocal, loggedIn, notLoggedIn

    /// Localized label.
    public var label: String {
        switch self {
        case .offline: tr("Offline")
        case .noHTTPS: tr("No HTTPS")
        case .noPassword: tr("No password set")
        case .wrongPassword: tr("Wrong password")
        case .linkLocal: tr("Link-local address")
        case .loggedIn: tr("Logged in")
        case .notLoggedIn: tr("Not logged in")
        }
    }
}

// MARK: - Helpers

/// Address from 169.254.0.0/16.
public func isLinkLocal(_ ip: String) -> Bool { ip.hasPrefix("169.254.") }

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

/// IPv4 address as a number, `nil` if invalid.
public func ipv4Value(_ s: String) -> UInt32? {
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var v: UInt32 = 0
    for p in parts {
        guard p.count <= 3, let b = UInt8(p) else { return nil }
        v = v << 8 | UInt32(b)
    }
    return v
}

/// Sorts IPv4 addresses numerically (invalid addresses as text).
public func ipLess(_ a: String, _ b: String) -> Bool {
    if let va = ipv4Value(a), let vb = ipv4Value(b) { return va < vb }
    return a < b
}
