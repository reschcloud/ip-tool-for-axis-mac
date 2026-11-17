// SPDX-License-Identifier: GPL-3.0-or-later

/// Führt die Teilergebnisse der Suche (mDNS, SSDP, Anreicherung, IP-Scan) zu Geräten
/// zusammen. Werttyp ohne eigene Synchronisation – der Besitzer (Actor bzw. MainActor)
/// serialisiert die Zugriffe.
public struct DeviceRegistry: Sendable {
    private var devs: [String: AxisDevice] = [:]
    private var byEP: [String: String] = [:] // IP:Port -> Schlüssel

    /// Was ein Update an der Geräteliste geändert hat.
    public struct Change: Sendable, Equatable {
        /// Schlüssel des aktualisierten Geräts ("" = ignoriert)
        public var key = ""
        /// `key` ist neu in der Liste
        public var added = false
        /// dieser Schlüssel ist entfallen (in `key` aufgegangen)
        public var removed = ""
    }

    public init() {}

    /// Übernimmt `d` und liefert die Änderung.
    @discardableResult
    public mutating func update(_ d: AxisDevice) -> Change {
        var key = d.key
        let ep = d.endpoint
        if key.isEmpty { return Change() }
        var ch = Change()
        if !ep.isEmpty, let old = byEP[ep], old != key {
            let od = devs[old]
            if d.serial.isEmpty {
                key = old // Nachricht ohne Seriennummer gehört zum bekannten Gerät dieser Adresse
            } else if let od, od.serial.isEmpty {
                // Gerät war nur per Adresse bekannt (z. B. SSDP) – jetzt kennen wir die Seriennummer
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

    /// Alle Geräte, sortiert nach IP-Adresse.
    public var all: [AxisDevice] {
        devs.values.sorted { ipLess($0.ip, $1.ip) }
    }
}
