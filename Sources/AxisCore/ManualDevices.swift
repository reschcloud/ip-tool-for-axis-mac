// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Manual devices: single addresses, host names, complete URLs, CIDR prefixes, ranges and
// last-octet wildcards; several entries separated by comma, semicolon or whitespace.
// Reference: Linux internal/axis/manual.go (ADR 0006)

/// One entry of the user's input (as typed) and the devices it expands to.
public struct ManualEntry: Sendable, Equatable {
    public var spec: String
    public var devices: [AxisDevice]
}

public enum Manual {
    public static let maxAddresses = 1024

    /// Parses the manual input. The whole input is validated and expanded atomically.
    public static func parse(_ input: String) throws(ConfigError) -> [ManualEntry] {
        let specs = split(input)
        if specs.isEmpty { throw ConfigError(tr("No address, host name, URL or range given")) }
        var entries: [ManualEntry] = []
        var total = 0
        var seen = Set<String>()
        for spec in specs where seen.insert(spec).inserted {
            let devs = try devices(spec)
            total += devs.count
            if total > maxAddresses {
                throw ConfigError(tr(format: "More than %d addresses – please narrow the range", maxAddresses))
            }
            entries.append(ManualEntry(spec: spec, devices: devs))
        }
        return entries
    }

    /// Splits on commas, semicolons and whitespace. A standalone “-” or “..” between two
    /// addresses is joined again so that spaced ranges like “10.0.0.1 - 10.0.0.5” work.
    static func split(_ s: String) -> [String] {
        let t = s.replacing("–", with: "-").replacing("—", with: "-")
        let raw = t.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }).map(String.init)
        var out: [String] = []
        var i = 0
        while i < raw.count {
            let tok = raw[i]
            if (tok == "-" || tok == "..") && !out.isEmpty && i + 1 < raw.count {
                if IPAddr(out[out.count - 1]) != nil && (IPAddr(raw[i + 1]) != nil || Int(raw[i + 1]) != nil) {
                    out[out.count - 1] += tok + raw[i + 1]
                    i += 2
                    continue
                }
                i += 1
                continue
            }
            out.append(tok)
            i += 1
        }
        return out
    }

    /// Parses one entry.
    static func devices(_ spec: String) throws(ConfigError) -> [AxisDevice] {
        if spec.contains("://") { return [try fromURL(spec)] }
        if spec.contains("/") { return try fromPrefix(spec) }
        if spec.contains("*") { return try fromWildcard(spec) }
        if let r = try fromRange(spec) { return r }
        if looksLikeIP(spec) || IPAddr(spec) != nil { return [try device(spec)] }
        guard validHostname(spec) else {
            throw ConfigError(tr(format: "Invalid address, host name, URL or range “%@”", spec))
        }
        return [host(spec)]
    }

    /// Validates a single IP address (IPv4, IPv6, link-local IPv6 with “%interface”) and
    /// returns the update that starts monitoring it.
    public static func device(_ addr: String) throws(ConfigError) -> AxisDevice {
        let t = addr.trimmingCharacters(in: .whitespaces)
        guard let a = IPAddr(t), !a.isUnspecified, !a.isMulticast else {
            throw ConfigError(tr(format: "Invalid IP address “%@”", t))
        }
        return try fromAddr(a)
    }

    private static func fromAddr(_ a: IPAddr, scheme: String = "", port: Int = 0) throws(ConfigError) -> AxisDevice {
        if a.isUnspecified || a.isMulticast || a.isLoopback || a.isBroadcast {
            throw ConfigError(tr(format: "Invalid IP address “%@” (not a camera address)", a.description))
        }
        if a.is6 && a.isLinkLocal && a.zone.isEmpty {
            throw ConfigError(tr(format: "Link-local IPv6 address “%@” needs an interface, e.g. %@%%en0",
                                 a.description, a.description))
        }
        var dev = host(a.description, scheme: scheme, port: port)
        if a.is6 { dev.ipv6 = [a.withoutZone.description] }
        dev.iface = ifaceForIP(dev.ip)
        return dev
    }

    /// The monitoring update for an address or host name.
    private static func host(_ h: String, scheme: String = "", port: Int = 0) -> AxisDevice {
        var host = h.trimmingCharacters(in: .whitespaces)
        if host.hasSuffix(".") { host.removeLast() }
        let a = IPAddr(host)
        if a == nil { host = host.lowercased() } // DNS names are case-insensitive
        var dev = AxisDevice(ip: host, port: 80, online: true, source: DeviceSource.manual, lastSeen: Date())
        if let a {
            if a.is4 { dev.remoteIPv4 = isRemoteIP(host) } else { dev.remoteIPv6 = isRemoteIP(host) }
        } else {
            dev.hostname = host // shown in the host name column; the address columns stay empty
        }
        switch scheme {
        case "https":
            dev.scheme = "https"
            if port != 0 && port != 443 { dev.httpsPort = port }
        case "http":
            dev.scheme = "http"
            if port != 0 { dev.port = port }
        default: break
        }
        return dev
    }

    private static func fromURL(_ raw: String) throws(ConfigError) -> AxisDevice {
        guard let u = URLComponents(string: raw) else { throw ConfigError(tr(format: "Invalid URL “%@”", raw)) }
        if u.user != nil || u.password != nil {
            throw ConfigError(tr(format: "URL “%@” contains user name/password – use the login dialog instead", raw))
        }
        let scheme = (u.scheme ?? "").lowercased()
        guard scheme == "http" || scheme == "https" else {
            throw ConfigError(tr(format: "Only http:// and https:// URLs are supported, not “%@”", raw))
        }
        var host = u.percentEncodedHost ?? ""
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        host = host.removingPercentEncoding ?? host
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { throw ConfigError(tr(format: "URL “%@” has no host", raw)) }
        var port = 0
        if let p = u.port {
            guard (1...65535).contains(p) else { throw ConfigError(tr(format: "Invalid port in “%@”", raw)) }
            port = p
        }
        if let a = IPAddr(host) { return try fromAddr(a, scheme: scheme, port: port) }
        guard validHostname(host) else { throw ConfigError(tr(format: "Invalid host “%@” in URL", host)) }
        return Manual.host(host, scheme: scheme, port: port)
    }

    /// Expands a CIDR prefix. For IPv4 network and broadcast addresses are skipped (except /31, /32).
    private static func fromPrefix(_ spec: String) throws(ConfigError) -> [AxisDevice] {
        let parts = spec.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let a = IPAddr(String(parts[0])), a.zone.isEmpty, let bits = Int(parts[1]),
              bits >= 0, bits <= a.bytes.count * 8 else {
            throw ConfigError(tr(format: "Invalid address range “%@”", spec))
        }
        let p = IPPrefix(a, bits)
        if p.addr != a {
            throw ConfigError(tr(format: "Invalid address range “%@”: host bits set (did you mean %@?)", spec, p.description))
        }
        var start = p.addr
        var end = lastAddr(p)
        if start.is4 && bits <= 30 {
            start = next(start)!
            end = prev(end)!
        }
        return try expand(start, end)
    }

    static func lastAddr(_ p: IPPrefix) -> IPAddr {
        var b = p.addr.bytes
        for i in b.indices {
            let bits = p.bits - i * 8
            if bits <= 0 { b[i] = 0xff } else if bits < 8 { b[i] |= UInt8(0xff >> bits) }
        }
        return IPAddr(bytes: b)
    }

    /// “192.168.0.*” (last octet only) → .1–.254.
    private static func fromWildcard(_ spec: String) throws(ConfigError) -> [AxisDevice] {
        guard spec.hasSuffix(".*"), spec.filter({ $0 == "*" }).count == 1 else {
            throw ConfigError(tr(format: "Invalid address range “%@” (only the last octet may be “*”)", spec))
        }
        guard let base = IPAddr(String(spec.dropLast(2)) + ".0"), base.is4 else {
            throw ConfigError(tr(format: "Invalid address range “%@”", spec))
        }
        var e = base.bytes
        e[3] = 254
        return try expand(next(base)!, IPAddr(bytes: e))
    }

    /// “START-END”, “START..END” and the last-octet shorthand “192.168.0.10-20”; `nil` if
    /// `spec` doesn't look like a range.
    private static func fromRange(_ spec: String) throws(ConfigError) -> [AxisDevice]? {
        for sep in ["..", "-"] {
            guard let r = spec.range(of: sep), r.lowerBound > spec.startIndex, r.upperBound < spec.endIndex else { continue }
            let left = spec[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = spec[r.upperBound...].trimmingCharacters(in: .whitespaces)
            guard let start = IPAddr(left) else {
                if sep == ".." { throw ConfigError(tr(format: "Invalid address range “%@”", spec)) }
                continue // e.g. a host name with a hyphen
            }
            let end: IPAddr
            if let n = Int(right), start.is4 {
                guard (0...255).contains(n) else { throw ConfigError(tr(format: "Invalid last octet “%@”", right)) }
                var b = start.bytes
                guard UInt8(n) >= b[3] else { throw ConfigError(tr(format: "Range “%@” ends before it starts", spec)) }
                b[3] = UInt8(n)
                end = IPAddr(bytes: b)
            } else if let e = IPAddr(right) {
                end = e
            } else {
                throw ConfigError(tr(format: "Invalid range end “%@”", right))
            }
            if start.is4 != end.is4 { throw ConfigError(tr(format: "Range “%@” mixes IPv4 and IPv6", spec)) }
            if end.withoutZone < start.withoutZone { throw ConfigError(tr(format: "Range “%@” ends before it starts", spec)) }
            return try expand(start, end)
        }
        return nil
    }

    private static func expand(_ start: IPAddr, _ end: IPAddr) throws(ConfigError) -> [AxisDevice] {
        var out: [AxisDevice] = []
        var a: IPAddr? = start
        while let cur = a {
            out.append(try fromAddr(cur))
            if cur.withoutZone == end.withoutZone { return out }
            if out.count >= maxAddresses {
                throw ConfigError(tr(format: "More than %d addresses – please narrow the range", maxAddresses))
            }
            a = next(cur)
        }
        throw ConfigError(tr("Invalid address range"))
    }

    static func next(_ a: IPAddr) -> IPAddr? {
        var b = a.bytes
        for i in b.indices.reversed() {
            if b[i] == 0xff { b[i] = 0 } else { b[i] += 1; return IPAddr(bytes: b, zone: a.zone) }
        }
        return nil
    }

    static func prev(_ a: IPAddr) -> IPAddr? {
        var b = a.bytes
        for i in b.indices.reversed() {
            if b[i] == 0 { b[i] = 0xff } else { b[i] -= 1; return IPAddr(bytes: b, zone: a.zone) }
        }
        return nil
    }

    /// Distinguishes a mistyped address from a host name.
    static func looksLikeIP(_ s: String) -> Bool {
        if s.contains(":") { return s.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." || $0 == "%" } }
        return s.contains(".") && s.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }
    }

    /// DNS/mDNS names (letters, digits, hyphen, underscore), at least one letter.
    static func validHostname(_ s: String) -> Bool {
        var s = s
        if s.hasSuffix(".") { s.removeLast() }
        guard !s.isEmpty, s.count <= 253 else { return false }
        var letter = false
        for label in s.split(separator: ".", omittingEmptySubsequences: false) {
            guard (1...63).contains(label.count) else { return false }
            for (i, c) in label.enumerated() {
                if c.isASCII && c.isLetter {
                    letter = true
                } else if c.isASCII && c.isNumber || c == "_" {
                } else if c == "-" {
                    if i == 0 || i == label.count - 1 { return false }
                } else {
                    return false
                }
            }
        }
        return letter
    }

    /// The manual entry a device belongs to (`nil` = not added manually).
    public static func spec(for d: AxisDevice, in manual: [String]) -> String? {
        for spec in manual {
            guard let entries = try? parse(spec) else { continue }
            for e in entries where e.devices.contains(where: { sameTarget($0, d) }) { return spec }
        }
        return nil
    }

    static func sameTarget(_ entry: AxisDevice, _ d: AxisDevice) -> Bool {
        if !entry.ip.isEmpty && (entry.ip.caseInsensitiveCompare(d.ip) == .orderedSame || entry.ip == d.resolvedIPv4) {
            return true
        }
        return !entry.hostname.isEmpty && entry.hostname.caseInsensitiveCompare(d.hostname) == .orderedSame
    }
}
