// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Ein gefundenes Axis-Gerät. Leere Felder bzw. `nil` bedeuten „unbekannt“.
public struct AxisDevice: Sendable, Hashable {
    /// Seriennummer = MAC ohne Trennzeichen, Großbuchstaben
    public var serial = ""
    public var ip = ""
    public var port = 0
    public var name = ""
    /// aus mDNS (ohne „.local“) oder – wenn `hostnameSet` – vom Gerät gelesen/gesetzt
    public var hostname = ""
    /// Hostname stammt aus der Gerätekonfiguration (Vorrang vor mDNS)
    public var hostnameSet = false
    public var model = ""
    public var firmware = ""
    public var needsSetup: Bool?
    /// Geräteinfos nur mit Anmeldung lesbar
    public var locked: Bool?
    /// gültige Zugangsdaten bekannt (bis `authFailed`)
    public var unlocked = false
    /// zuletzt verwendete Zugangsdaten wurden abgelehnt (bis `unlocked`)
    public var authFailed = false
    /// Abfrage von Zustand/Protokoll ist durch (auch wenn erfolglos)
    public var enriched = false
    /// Gerät spricht HTTPS
    public var https: Bool?
    public var online = false
    /// "mDNS", "SSDP", "VAPIX", "IP-Scan"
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

    /// Identifiziert ein Gerät über Suchläufe hinweg.
    public var key: String { serial.isEmpty ? ip : serial }

    /// IP:Port, leer wenn unbekannt.
    public var endpoint: String {
        ip.isEmpty ? "" : "\(ip):\(port == 0 ? 80 : port)"
    }

    /// Übernimmt alle bekannten Felder aus `u`.
    public mutating func merge(_ u: AxisDevice) {
        func set(_ dst: inout String, _ v: String) { if !v.isEmpty { dst = v } }
        set(&serial, u.serial)
        // Eine Link-Local-Adresse verdrängt keine routbare: mDNS meldet oft beide.
        if !u.ip.isEmpty && !(isLinkLocal(u.ip) && !ip.isEmpty && !isLinkLocal(ip)) {
            ip = u.ip
            if u.port != 0 { port = u.port }
        }
        // Zustandsangaben gelten nur für die Adresse, unter der sie ermittelt wurden.
        let sameAddr = u.ip.isEmpty || u.ip == ip
        set(&name, u.name)
        // mDNS kündigt bei älterer Firmware „axis-<seriennummer>“ an, unabhängig vom
        // konfigurierten Hostnamen – der aus der Konfiguration hat daher Vorrang.
        if !u.hostname.isEmpty && (u.hostnameSet || !hostnameSet) {
            hostname = u.hostname
        }
        hostnameSet = hostnameSet || u.hostnameSet
        set(&model, u.model)
        set(&firmware, u.firmware)
        if let ns = u.needsSetup, sameAddr {
            needsSetup = ns
            if ns { // Werkszustand: keine Benutzer, also auch keine gültige Anmeldung
                unlocked = false; authFailed = false
            }
        }
        if let l = u.locked, sameAddr { locked = l }
        if let h = u.https, sameAddr { https = h }
        enriched = enriched || u.enriched
        if u.unlocked {
            unlocked = true; authFailed = false
            needsSetup = false // gültige Anmeldung → es gibt einen Benutzer
        } else if u.authFailed {
            unlocked = false; authFailed = true
        }
        online = u.online
    }

    /// Kurzer, menschenlesbarer Zustand. `httpsOnly` = Einstellung „Nur HTTPS verwenden“.
    public func status(httpsOnly: Bool = false) -> String {
        switch true {
        case !online: "Offline"
        case httpsOnly && https == false: "Kein HTTPS"
        case needsSetup == true: "Kein Passwort gesetzt"
        case authFailed: "Passwort falsch"
        case isLinkLocal(ip): "Link-Local-Adresse"
        case unlocked: "Angemeldet"
        default: "Nicht angemeldet"
        }
    }

    /// „HTTPS“, „HTTP“ oder "" (unbekannt).
    public var connection: String {
        switch https {
        case nil: ""
        case true?: "HTTPS"
        case false?: "HTTP"
        }
    }

    /// Adresse der Weboberfläche.
    public func webURL(httpsPort: Int = 443) -> URL? {
        if https == true {
            return URL(string: httpsPort == 443 ? "https://\(ip)/" : "https://\(ip):\(httpsPort)/")
        }
        if port != 0 && port != 80 {
            return URL(string: "http://\(ip):\(port)/")
        }
        return URL(string: "http://\(ip)/")
    }

    /// Gerät verlangt eine Anmeldung, die wir noch nicht kennen.
    public var isLocked: Bool { locked == true && !unlocked }
}

// MARK: - Hilfsfunktionen

/// Adresse aus 169.254.0.0/16.
public func isLinkLocal(_ ip: String) -> Bool { ip.hasPrefix("169.254.") }

/// Sucht eine MAC-Adresse in `s` und gibt sie als 12 Hex-Großbuchstaben zurück.
public func normMAC(_ s: String) -> String {
    let re = /(?i)([0-9a-f]{2}[:-]?){5}[0-9a-f]{2}/
    guard let m = s.firstMatch(of: re) else { return "" }
    return String(m.output.0).replacing(":", with: "").replacing("-", with: "").uppercased()
}

/// Prüft, ob die MAC zu einem Axis-Herstellerpräfix gehört.
public func isAxisOUI(_ mac: String) -> Bool {
    ["00408C", "ACCC8E", "B8A44F", "E82725"].contains(String(mac.prefix(6)))
}

/// IPv4-Adresse als Zahl, `nil` wenn ungültig.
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

/// Sortiert IPv4-Adressen numerisch (ungültige Adressen als Text).
public func ipLess(_ a: String, _ b: String) -> Bool {
    if let va = ipv4Value(a), let vb = ipv4Value(b) { return va < vb }
    return a < b
}
