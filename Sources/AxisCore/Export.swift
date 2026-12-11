// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Device list export (app “Export device list …”, CLI `list -json/-csv`).
// Reference: Linux internal/axis/export.go

/// The exported view of a device. Empty fields mean “unknown”. Status values are English
/// regardless of the UI language so that scripts can rely on them.
public struct DeviceRecord: Codable, Sendable, Equatable {
    public var model, serial, mac, hostname, ipv4, ipv6: String
    public var ipv6All: [String]
    public var interface, firmware, connection, status: String
    public var online: Bool
    public var url, source: String
    public var lastSeen: Date?

    enum CodingKeys: String, CodingKey {
        case model, serial, mac, hostname, ipv4, ipv6, ipv6All = "ipv6_all", interface, firmware, connection,
             status, online, url, source, lastSeen = "last_seen"
    }

    public init(_ d: AxisDevice, httpsOnly: Bool = false) {
        model = d.model
        serial = d.serial
        mac = formatMAC(d.serial)
        hostname = d.hostname
        ipv4 = d.ipv4
        ipv6 = d.preferredIPv6
        ipv6All = d.ipv6
        interface = d.iface
        firmware = d.firmware
        connection = d.connection
        status = d.status(httpsOnly: httpsOnly).englishLabel
        online = d.online
        url = d.ip.isEmpty ? "" : d.webURLString()
        source = d.source
        lastSeen = d.lastSeen
    }
}

extension DeviceStatus {
    /// The label in English (exports, scripts).
    public var englishLabel: String {
        switch self {
        case .noRoute: "Different subnet"
        case .offline: "Offline"
        case .unresolved: "Hostname not resolved"
        case .noVAPIX: "No VAPIX response"
        case .noHTTPS: "No HTTPS"
        case .noPassword: "No password set"
        case .wrongPassword: "Wrong password"
        case .loggedIn: "Logged in"
        case .linkLocal: "Link-local address"
        case .notLoggedIn: "Not logged in"
        }
    }
}

/// “AC:CC:8E:00:00:01” from a serial number, "" if it is not a MAC address.
public func formatMAC(_ serial: String) -> String {
    let m = normMAC(serial)
    guard m.count == 12 else { return "" }
    return stride(from: 0, to: 12, by: 2).map { String(m.dropFirst($0).prefix(2)) }.joined(separator: ":")
}

/// The devices as an indented JSON array.
public func devicesJSON(_ devs: [AxisDevice], httpsOnly: Bool = false) throws -> Data {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    enc.dateEncodingStrategy = .iso8601
    var data = try enc.encode(devs.map { DeviceRecord($0, httpsOnly: httpsOnly) })
    data.append(0x0a)
    return data
}

/// The devices semicolon-separated with a header row (for spreadsheets). Cells a spreadsheet
/// would run as a formula are prefixed with an apostrophe: host names and models come from
/// the network.
public func devicesCSV(_ devs: [AxisDevice], httpsOnly: Bool = false) -> String {
    var rows = [["Model", "Serial", "MAC", "Hostname", "IPv4", "IPv6", "Interface", "Firmware", "Connection",
                 "Status", "URL", "Source", "Last seen"]]
    let iso = ISO8601DateFormatter()
    for d in devs {
        let r = DeviceRecord(d, httpsOnly: httpsOnly)
        rows.append([r.model, r.serial, r.mac, r.hostname, r.ipv4, r.ipv6, r.interface, r.firmware, r.connection,
                     r.status, r.url, r.source, r.lastSeen.map(iso.string) ?? ""].map(csvSafe))
    }
    return csvLines(rows, separator: ";")
}

/// Prefixes formula-like cells with an apostrophe.
func csvSafe(_ s: String) -> String {
    guard let c = s.first, "=+-@\t\r".contains(c) else { return s }
    return "'" + s
}

/// CSV with quoting where needed (RFC 4180), lines ending in \n.
public func csvLines(_ rows: [[String]], separator: Character) -> String {
    rows.map { row in
        row.map { cell in
            cell.contains(separator) || cell.contains("\"") || cell.contains("\n") || cell.contains("\r")
                ? "\"" + cell.replacing("\"", with: "\"\"") + "\"" : cell
        }.joined(separator: String(separator))
    }.joined(separator: "\n") + "\n"
}
