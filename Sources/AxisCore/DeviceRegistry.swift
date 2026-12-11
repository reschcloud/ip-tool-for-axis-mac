// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Reference: Linux internal/axis/registry.go

/// Without any sign of life a device is offline after `maxAge` (`DeviceRegistry.expire`).
/// Devices that don't answer pings only respond to the background check every
/// `checkInterval` – `maxAgeNoPing` applies to them, otherwise they would flicker offline.
public enum Monitoring {
    /// Background checks: VAPIX query, IPv6 neighbors, SSDP, HTTPS probe cache
    public static let checkInterval: Duration = .seconds(10)
    public static let pingInterval: Duration = .seconds(2)
    public static let pingTimeout: Duration = .milliseconds(600)
    public static let maxAge: TimeInterval = 10
    public static let maxAgeNoPing: TimeInterval = 2 * 10 + 5
    /// Re-resolve host names for ping and display
    public static let resolveTTL: TimeInterval = 60
}

/// Merges the partial results of discovery (mDNS, SSDP, enrichment, ping, manual input) into
/// devices. Value type without its own synchronization – the owner (actor or MainActor)
/// serializes access.
public struct DeviceRegistry: Sendable {
    private var devs: [String: AxisDevice] = [:]
    private var byEP: [String: String] = [:] // address:port -> key

    /// What an update changed in the device list.
    public struct Change: Sendable, Equatable {
        /// Key of the updated device ("" = ignored)
        public var key = ""
        /// `key` is new in the list
        public var added = false
        /// This key is gone (merged into `key`)
        public var removed = ""
    }

    public init() {}

    /// Takes over `d` and returns the change.
    @discardableResult
    public mutating func update(_ d: AxisDevice) -> Change {
        var key = d.key
        let ep = d.endpoint
        if key.isEmpty { return Change() }
        var ch = Change()
        if !ep.isEmpty, let old = byEP[ep], old != key {
            let od = devs[old]
            if od == nil || od!.endpoint != ep {
                byEP[ep] = nil // stale mapping from an earlier address (e.g. DHCP change)
            } else if d.serial.isEmpty {
                key = old // message without serial belongs to the known device at this address
            } else if let od, od.serial.isEmpty {
                // Device was only known by address (e.g. SSDP) – now we know the serial
                devs[old] = nil
                ch.removed = old
                if devs[key] == nil {
                    devs[key] = od
                    ch.added = true
                }
            }
        }
        if devs[key] == nil {
            if !d.online || d.gone { return Change() }
            devs[key] = AxisDevice()
            ch.added = true
        }
        let oldEP = devs[key]!.endpoint
        devs[key]!.merge(d)
        let newEP = devs[key]!.endpoint
        if !oldEP.isEmpty && oldEP != newEP && byEP[oldEP] == key { byEP[oldEP] = nil }
        if !newEP.isEmpty { byEP[newEP] = key }
        ch.key = key
        return ch
    }

    /// Resets the login state of all devices.
    public mutating func clearAuth() {
        for k in devs.keys {
            devs[k]!.unlocked = false
            devs[k]!.authFailed = false
        }
    }

    /// Removes a device (e.g. a manual entry the user deleted).
    public mutating func remove(_ key: String) {
        guard let d = devs.removeValue(forKey: key) else { return }
        if byEP[d.endpoint] == key { byEP[d.endpoint] = nil }
    }

    /// Marks devices without a sign of life for `maxAge` as offline and returns their keys.
    @discardableResult
    public mutating func expire(now: Date = Date(), maxAge: TimeInterval = Monitoring.maxAge) -> [String] {
        var keys: [String] = []
        for (k, d) in devs {
            let limit = d.pingable ? maxAge : max(maxAge, Monitoring.maxAgeNoPing)
            if d.online, let seen = d.lastSeen, now.timeIntervalSince(seen) > limit {
                devs[k]!.online = false
                keys.append(k)
            }
        }
        return keys
    }

    public subscript(key: String) -> AxisDevice? { devs[key] }

    public var count: Int { devs.count }

    /// All devices, sorted by IP address.
    public var all: [AxisDevice] {
        devs.values.sorted { ipLess($0.ipv4.isEmpty ? $0.ip : $0.ipv4, $1.ipv4.isEmpty ? $1.ip : $1.ipv4) }
    }
}
