// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Building blocks for ip-tool-for-axis-cli that live in AxisCore so they can be tested.
// Reference: Linux cmd/ip-tool-for-axis-cli/main.go

/// Wrong command line usage (exit code 2).
public struct UsageError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Parsed command line: flags may come before or after positional arguments
/// (“ip-tool-for-axis-cli info 10.0.0.5 -u admin” as well as “ip-tool-for-axis-cli info -u admin 10.0.0.5”).
public struct Arguments: Sendable, Equatable {
    public var values: [String: String] = [:]
    public var positional: [String] = []

    /// Parses `-name value`, `-name=value`, `--name value` and boolean flags (`-y`, `-sync=false`).
    public init(_ args: [String], valueFlags: Set<String> = [], boolFlags: Set<String> = []) throws(UsageError) {
        var i = 0
        while i < args.count {
            let a = args[i]
            i += 1
            guard a.hasPrefix("-"), a.count > 1, Double(a) == nil else {
                positional.append(a)
                continue
            }
            var name = String(a.drop { $0 == "-" })
            var value: String?
            if let eq = name.firstIndex(of: "=") {
                value = String(name[name.index(after: eq)...])
                name = String(name[..<eq])
            }
            if boolFlags.contains(name) {
                let v = (value ?? "true").lowercased()
                guard ["true", "1", "yes", "false", "0", "no"].contains(v) else {
                    throw UsageError(tr(format: "Invalid value for -%@: %@", name, value ?? ""))
                }
                values[name] = ["true", "1", "yes"].contains(v) ? "true" : "false"
            } else if valueFlags.contains(name) {
                if value == nil {
                    guard i < args.count else { throw UsageError(tr(format: "Option -%@ needs a value", name)) }
                    value = args[i]
                    i += 1
                }
                values[name] = value
            } else {
                throw UsageError(tr(format: "Unknown option %@", a))
            }
        }
    }

    public subscript(_ name: String) -> String? { values[name] }

    public func bool(_ name: String, default def: Bool = false) -> Bool {
        values[name].map { $0 == "true" } ?? def
    }

    /// Exactly one positional argument (the device address).
    public func single() throws(UsageError) -> String {
        guard positional.count == 1 else { throw UsageError(tr("Specify exactly one IP address")) }
        return positional[0]
    }
}

/// “5”, “10s”, “1.5s”, “500ms” or “1m”.
public func parseDuration(_ s: String) -> Duration? {
    let t = s.trimmingCharacters(in: .whitespaces).lowercased()
    for (suffix, factor) in [("ms", 0.001), ("s", 1.0), ("m", 60.0), ("", 1.0)] where t.hasSuffix(suffix) {
        guard let v = Double(t.dropLast(suffix.count)), v > 0, v.isFinite else { continue }
        return .milliseconds(Int64((v * factor * 1000).rounded()))
    }
    return nil
}

/// “10.0.0.5” or “10.0.0.5:8080” → host and HTTP port (default 80).
public func parseHostPort(_ s: String) throws(UsageError) -> (host: String, port: Int) {
    let parts = s.split(separator: ":", omittingEmptySubsequences: false)
    let host = parts.count == 2 ? String(parts[0]) : s
    var port = 80
    if parts.count == 2 {
        guard let p = Int(parts[1]), (1...65535).contains(p) else { throw UsageError(tr(format: "Invalid address %@", s)) }
        port = p
    }
    guard parts.count <= 2, !host.isEmpty, !host.contains(" ") else {
        throw UsageError(tr(format: "Invalid address %@", s))
    }
    return (host, port)
}

/// Columns separated by two spaces, padded to the widest cell; no trailing spaces.
public func formatTable(_ header: [String], _ rows: [[String]]) -> String {
    let all = [header] + rows
    let widths = header.indices.map { c in all.map { $0.indices.contains(c) ? $0[c].count : 0 }.max() ?? 0 }
    return all.map { row in
        header.indices.map { c in
            let cell = row.indices.contains(c) ? row[c] : ""
            return c == header.count - 1 ? cell : cell.padding(toLength: widths[c], withPad: " ", startingAt: 0)
        }.joined(separator: "  ").replacing(/\ +$/, with: "")
    }.joined(separator: "\n")
}

/// “Label:  value” lines with the values aligned.
public func formatFields(_ fields: [(String, String)]) -> String {
    let width = (fields.map { $0.0.count }.max() ?? 0) + 3 // colon + two spaces
    return fields.map { ($0.0 + ":").padding(toLength: width, withPad: " ", startingAt: 0) + $0.1 }
        .joined(separator: "\n")
}

/// The device list as printed by `ip-tool-for-axis-cli list`.
public func deviceTable(_ devices: [AxisDevice], httpsOnly: Bool) -> String {
    let header = ["Name", "Host name", "IP address", "Serial number", "Model", "Firmware", "Connection", "Status"]
        .map { tr($0).uppercased() }
    let rows = devices.map {
        [$0.name, $0.hostname, $0.ip, $0.serial, $0.model, $0.firmware, $0.connection, $0.status(httpsOnly: httpsOnly).label]
    }
    return formatTable(header, rows)
}

/// `ip-tool-for-axis-cli net`: applies -dhcp, -ip A/PREFIX (with -gw), -hostname (or “dhcp”) and -dns A,B
/// (or “dhcp”) to the current configuration. A missing prefix keeps the current one.
public func applyNetworkArguments(_ a: Arguments, to current: NetworkConfig) throws(ConfigError) -> NetworkConfig {
    var cfg = current
    if a.bool("dhcp") {
        cfg.dhcp = true
    } else if let ip = a["ip"], !ip.isEmpty {
        let parts = ip.split(separator: "/", maxSplits: 1).map(String.init)
        cfg.dhcp = false
        cfg.address = parts[0]
        if parts.count == 2 { cfg.prefix = try parsePrefix(parts[1]) }
        if let gw = a["gw"], !gw.isEmpty { cfg.gateway = gw }
    }
    switch a["hostname"] {
    case nil, "": break
    case "dhcp": cfg.hostnameFromDHCP = true
    case let h?: cfg.hostnameFromDHCP = false; cfg.hostname = h
    }
    switch a["dns"] {
    case nil, "": break
    case "dhcp": cfg.dnsFromDHCP = true
    case let list?:
        cfg.dnsFromDHCP = false
        cfg.dns = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    return cfg
}

/// `ip-tool-for-axis-cli time -ntp`: “off”, “dhcp” or servers separated by commas. Switching off keeps the
/// old servers on the device.
public func ntpFromArgument(_ s: String, old: NTPConfig?) -> NTPConfig {
    var cfg = NTPConfig(enabled: true)
    switch s.lowercased() {
    case "off", "aus": cfg.enabled = false
    case "dhcp": cfg.fromDHCP = true
    default: cfg.servers = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    if let old {
        cfg.legacy = old.legacy
        if !cfg.enabled {
            cfg.fromDHCP = old.fromDHCP
            cfg.servers = old.servers
        }
    }
    return cfg
}

/// Error text for users: connection problems name the device instead of “The request timed out.”
public func userMessage(for error: any Error, host: String) -> String {
    if let e = error as? URLError {
        switch e.code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet,
             .dnsLookupFailed:
            return tr(format: "Device %@ is not reachable (%@)", host, e.localizedDescription)
        default:
            break
        }
    }
    return error.localizedDescription
}

/// Short NTP description, e.g. “pool.ntp.org (active: pool.ntp.org), synchronized”.
public func describeNTP(_ t: NTPConfig) -> String {
    guard t.enabled else { return tr("off") }
    var s = t.fromDHCP ? tr("via DHCP") : t.servers.joined(separator: ", ")
    if !t.active.isEmpty { s += " (" + tr(format: "active: %@", t.active.joined(separator: ", ")) + ")" }
    if t.synced == true { s += ", " + tr("synchronized") }
    return s
}

/// What `ip-tool-for-axis-cli info` shows. `login` is only called when credentials are needed; it returns a
/// client whose login has been checked.
public func deviceInfo(host: String, port: Int = 80, httpsOnly: Bool = false, httpsPort: Int = 443,
                       login: @Sendable () async throws -> VapixClient) async throws -> [(String, String)] {
    let anon = VapixClient(host: host, port: port, httpsOnly: httpsOnly, httpsPort: httpsPort)
    var client: VapixClient?
    let info: AxisDevice
    do {
        info = try await anon.basicInfo()
    } catch let e as VapixError where e.isAuth { // newer firmware: only with login
        let c = try await login()
        client = c
        info = try await c.basicInfo()
    }
    var f = [(tr("Model"), info.model), (tr("Serial number"), info.serial), (tr("Firmware"), info.firmware),
             (tr("Connection"), await anon.isSecure() ? "HTTPS" : tr("HTTP (unencrypted)"))]
    if (try? await anon.needsInitialUser()) == true {
        f.append((tr("Status"), tr("factory state, no password set yet (ip-tool-for-axis-cli init)")))
        return f
    }
    let c: VapixClient
    if let client { c = client } else { c = try await login() }
    let n = try await c.network()
    f.append(("IPv4", tr(format: "%@/%d (%@), gateway %@", n.address, n.prefix,
                         n.dhcp ? "DHCP" : tr("static"), n.gateway.isEmpty ? "–" : n.gateway)))
    f.append((tr("Host name"), n.hostname + (n.hostnameFromDHCP ? " (DHCP)" : "")))
    f.append(("DNS", n.dns.joined(separator: ", ") + (n.dnsFromDHCP ? " (DHCP)" : "")))
    if let t = try? await c.ntp() { f.append(("NTP", describeNTP(t))) }
    return f
}
