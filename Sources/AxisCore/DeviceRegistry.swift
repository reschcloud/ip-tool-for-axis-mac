// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

/// Merges the partial results of discovery (mDNS, SSDP, enrichment, IP scan) into devices.
/// Value type without its own synchronization – the owner (actor or MainActor) serializes
/// access.
public struct DeviceRegistry: Sendable {
    private var devs: [String: AxisDevice] = [:]
    private var byEP: [String: String] = [:] // IP:port -> key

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
            if d.serial.isEmpty {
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
            if !d.online { return Change() }
            devs[key] = AxisDevice()
            ch.added = true
        }
        devs[key]!.merge(d)
        let e = devs[key]!.endpoint
        if !e.isEmpty { byEP[e] = key }
        ch.key = key
        return ch
    }

    public subscript(key: String) -> AxisDevice? { devs[key] }

    public var count: Int { devs.count }

    /// All devices, sorted by IP address.
    public var all: [AxisDevice] {
        devs.values.sorted { ipLess($0.ip, $1.ip) }
    }
}
