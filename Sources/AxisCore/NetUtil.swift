// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Darwin
import Foundation

// Address parsing and local network classification.
// Reference: Linux internal/axis/localnet.go and ipv6.go (IsRemoteIP, ForeignIPv4,
// ReachHint, IfaceForIP, EUI64LinkLocal, PickIPv6).

/// An IPv4 or IPv6 address, optionally with a zone (“fe80::1%en0”).
public struct IPAddr: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// 4 or 16 bytes in network order
    public let bytes: [UInt8]
    public let zone: String

    public init?(_ s: String) {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") && t.hasSuffix("]") { t = String(t.dropFirst().dropLast()) }
        var zone = ""
        if let i = t.firstIndex(of: "%") {
            zone = String(t[t.index(after: i)...])
            t = String(t[..<i])
            if zone.isEmpty { return nil }
        }
        var v4 = in_addr()
        var v6 = in6_addr()
        if zone.isEmpty, !t.contains(":"), inet_pton(AF_INET, t, &v4) == 1 {
            // inet_pton accepts only dotted quads – no “10.1” shorthands
            bytes = withUnsafeBytes(of: &v4) { Array($0) }
        } else if t.contains(":"), inet_pton(AF_INET6, t, &v6) == 1 {
            let b = withUnsafeBytes(of: &v6) { Array($0) }
            // IPv4-mapped (::ffff:a.b.c.d) → IPv4
            if zone.isEmpty && b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {
                bytes = Array(b[12...])
            } else {
                bytes = b
            }
        } else {
            return nil
        }
        self.zone = zone
    }

    public init(bytes: [UInt8], zone: String = "") {
        self.bytes = bytes
        self.zone = bytes.count == 16 ? zone : ""
    }

    public var is4: Bool { bytes.count == 4 }
    public var is6: Bool { bytes.count == 16 }

    /// Without zone.
    public var withoutZone: IPAddr { IPAddr(bytes: bytes) }

    public var isLoopback: Bool {
        is4 ? bytes[0] == 127 : bytes == [UInt8](repeating: 0, count: 15) + [1]
    }
    public var isUnspecified: Bool { bytes.allSatisfy { $0 == 0 } }
    public var isMulticast: Bool { is4 ? bytes[0] >= 224 && bytes[0] < 240 : bytes[0] == 0xff }
    /// 169.254.0.0/16 or fe80::/10
    public var isLinkLocal: Bool {
        is4 ? bytes[0] == 169 && bytes[1] == 254 : bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80
    }
    public var isBroadcast: Bool { is4 && bytes.allSatisfy { $0 == 255 } }
    /// Unicast, not loopback/link-local/multicast/unspecified.
    public var isGlobalUnicast: Bool {
        !isLoopback && !isLinkLocal && !isMulticast && !isUnspecified && !isBroadcast
    }

    /// IPv4 address as a number (nil for IPv6).
    public var v4Value: UInt32? {
        is4 ? bytes.reduce(0) { $0 << 8 | UInt32($1) } : nil
    }

    public var description: String {
        var out = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if is4 {
            var a = in_addr()
            withUnsafeMutableBytes(of: &a) { $0.copyBytes(from: bytes) }
            inet_ntop(AF_INET, &a, &out, socklen_t(out.count))
            return cString(out)
        }
        var a = in6_addr()
        withUnsafeMutableBytes(of: &a) { $0.copyBytes(from: bytes) }
        inet_ntop(AF_INET6, &a, &out, socklen_t(out.count))
        return cString(out) + (zone.isEmpty ? "" : "%" + zone)
    }

    public static func < (a: IPAddr, b: IPAddr) -> Bool {
        a.bytes.count != b.bytes.count ? a.bytes.count < b.bytes.count : a.bytes.lexicographicallyPrecedes(b.bytes)
    }

    /// The first `bits` bits, the rest zero.
    public func masked(_ bits: Int) -> IPAddr {
        var b = bytes
        for i in b.indices {
            let keep = max(0, min(8, bits - i * 8))
            b[i] &= keep == 8 ? 0xff : UInt8(truncatingIfNeeded: 0xff << (8 - keep))
        }
        return IPAddr(bytes: b)
    }
}

/// A network prefix (“192.168.1.0/24”).
public struct IPPrefix: Sendable, Hashable, CustomStringConvertible {
    public let addr: IPAddr
    public let bits: Int

    public init(_ addr: IPAddr, _ bits: Int) {
        self.addr = addr.masked(bits)
        self.bits = bits
    }

    /// Parses “10.0.0.0/24”; `nil` if invalid.
    public init?(_ s: String) {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let a = IPAddr(String(parts[0])), a.zone.isEmpty, let n = Int(parts[1]),
              n >= 0, n <= a.bytes.count * 8 else { return nil }
        self.init(a, n)
    }

    public func contains(_ a: IPAddr) -> Bool {
        a.bytes.count == addr.bytes.count && a.masked(bits).bytes == addr.bytes
    }

    public var description: String { "\(addr)/\(bits)" }
}

// MARK: - Address helpers

/// Address from 169.254.0.0/16.
public func isLinkLocal(_ ip: String) -> Bool { ip.hasPrefix("169.254.") }

/// IPv6 fe80::/10.
public func isIPv6LinkLocal(_ s: String) -> Bool {
    guard let a = IPAddr(s) else { return false }
    return a.is6 && a.isLinkLocal
}

/// IPv4 169.254.0.0/16 or IPv6 fe80::/10.
public func isAnyLinkLocal(_ ip: String) -> Bool { isLinkLocal(ip) || isIPv6LinkLocal(ip) }

/// “IPv4”, “IPv6” or "" (no address, e.g. a host name).
public func addrFamily(_ s: String) -> String {
    guard let a = IPAddr(s) else { return "" }
    return a.is4 ? "IPv4" : "IPv6"
}

/// Encloses IPv6 addresses in brackets for URLs; the zone is percent-encoded (“%25en0”).
public func urlHost(_ host: String) -> String {
    guard host.contains(":") else { return host }
    return "[" + host.replacing("%", with: "%25") + "]"
}

/// “host:port”, IPv6 in brackets (zone kept as is).
public func joinHostPort(_ host: String, _ port: Int) -> String {
    host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
}

/// IPv4 address as a number, `nil` if invalid.
public func ipv4Value(_ s: String) -> UInt32? {
    guard let a = IPAddr(s), a.is4, !s.contains(":") else { return nil }
    return a.v4Value
}

/// Sorts addresses numerically (IPv4 before IPv6, invalid ones as text at the end).
public func ipLess(_ a: String, _ b: String) -> Bool {
    switch (IPAddr(a), IPAddr(b)) {
    case let (x?, y?): x < y
    case (_?, nil): true
    case (nil, _?): false
    default: a < b
    }
}

/// Link-local address built from a MAC (EUI-64), `nil` for an invalid MAC.
public func eui64LinkLocal(_ mac: String) -> IPAddr? {
    let n = normMAC(mac)
    guard n.count == 12 else { return nil }
    let b = stride(from: 0, to: 12, by: 2).map { UInt8(n.dropFirst($0).prefix(2), radix: 16)! }
    return IPAddr(bytes: [0xfe, 0x80, 0, 0, 0, 0, 0, 0, b[0] ^ 0x02, b[1], b[2], 0xff, 0xfe, b[3], b[4], b[5]])
}

/// The IPv6 address to display: link-local before all others; with several link-local
/// addresses the one built from the MAC (EUI-64), otherwise the lowest (stable).
public func pickIPv6(_ addrs: [String], mac: String) -> String {
    var ll: [IPAddr] = [], other: [IPAddr] = []
    for s in addrs {
        guard let a = IPAddr(s)?.withoutZone, a.is6 else { continue }
        if a.isLinkLocal { ll.append(a) } else if a.isGlobalUnicast { other.append(a) }
    }
    func pick(_ list: [IPAddr]) -> String? {
        guard !list.isEmpty else { return nil }
        if let eui = eui64LinkLocal(mac), list.contains(eui) { return eui.description }
        return list.min()!.description
    }
    return pick(ll) ?? pick(other) ?? ""
}

// MARK: - Local interfaces

/// An address of a local, active interface.
public struct LocalAddress: Sendable, Equatable {
    public var iface: String
    public var prefix: IPPrefix
    /// The interface's own address (not masked)
    public var addr: IPAddr
}

/// Addresses of all active interfaces (no loopback). Tests may override it.
nonisolated(unsafe) var localAddressesOverride: [LocalAddress]?

public func localAddresses() -> [LocalAddress] {
    if let o = localAddressesOverride { return o }
    var out: [LocalAddress] = []
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return [] }
    defer { freeifaddrs(head) }
    for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
        let ifa = p.pointee
        guard ifa.ifa_flags & UInt32(IFF_UP) != 0, ifa.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
              let sa = ifa.ifa_addr, let nm = ifa.ifa_netmask else { continue }
        let name = String(cString: ifa.ifa_name)
        guard let a = sockaddrIP(sa), let m = sockaddrIP(nm), a.bytes.count == m.bytes.count else { continue }
        let bits = m.bytes.reduce(0) { $0 + $1.nonzeroBitCount }
        out.append(LocalAddress(iface: name, prefix: IPPrefix(a.withoutZone, bits), addr: a.withoutZone))
    }
    return out
}

/// Address from a sockaddr (IPv4/IPv6), zone from the scope ID for link-local addresses.
func sockaddrIP(_ sa: UnsafePointer<sockaddr>) -> IPAddr? {
    switch Int32(sa.pointee.sa_family) {
    case AF_INET:
        return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in
            var a = p.pointee.sin_addr
            return IPAddr(bytes: withUnsafeBytes(of: &a) { Array($0) })
        }
    case AF_INET6:
        return sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in
            var a = p.pointee.sin6_addr
            var b = withUnsafeBytes(of: &a) { Array($0) }
            // KAME: the scope ID may be embedded in bytes 2–3 of link-local addresses
            if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { b[2] = 0; b[3] = 0 }
            let zone = p.pointee.sin6_scope_id != 0 ? ifaceName(Int(p.pointee.sin6_scope_id)) : ""
            return IPAddr(bytes: b, zone: zone)
        }
    default:
        return nil
    }
}

/// Interface name for an index ("" if unknown).
public func ifaceName(_ index: Int) -> String {
    guard index > 0 else { return "" }
    var buf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
    return if_indextoname(UInt32(index), &buf) == nil ? "" : cString(buf)
}

/// Interface index for a name (0 if unknown).
public func ifaceIndex(_ name: String) -> UInt32 { if_nametoindex(name) }

/// Prefixes of all active interfaces for one family; `nil` if there is no such address.
func localPrefixes(v4: Bool) -> [IPPrefix]? {
    let p = localAddresses().filter { $0.prefix.addr.is4 == v4 }.map(\.prefix)
    return p.isEmpty ? nil : p
}

/// Is `ip` outside the directly attached networks (traffic passes a router)? `nil` if unknown
/// (no address, e.g. an unresolved host name, or no local networks of that family).
public func isRemoteIP(_ ip: String) -> Bool? {
    guard let a = IPAddr(ip) else { return nil }
    if a.isLoopback || a.isLinkLocal { return false }
    guard let prefixes = localPrefixes(v4: a.is4) else { return nil }
    return !prefixes.contains { $0.contains(a.withoutZone) }
}

/// Is the IPv4 address outside every directly attached IPv4 network – the device is on the
/// same link, but unicast traffic would leave through the router? Unlike `isRemoteIP`,
/// link-local addresses count as foreign when this Mac has no 169.254/16 address itself.
public func foreignIPv4(_ ip: String) -> Bool? {
    guard let a = IPAddr(ip), a.is4, let prefixes = localPrefixes(v4: true) else { return nil }
    if a.isLoopback { return false }
    return !prefixes.contains { $0.contains(a) }
}

/// Interface for `ip`: the one owning the matching local prefix, or – for a routed address –
/// the outgoing interface. A zone is returned directly.
public func ifaceForIP(_ ip: String) -> String {
    guard let a = IPAddr(ip) else { return "" }
    if !a.zone.isEmpty { return a.zone }
    if let l = localAddresses().first(where: { $0.prefix.contains(a) }) { return l.iface }
    // Routed address: connecting a UDP socket only performs the route lookup and tells us
    // which local address (and therefore interface) would be used.
    guard let local = routeSource(a) else { return "" }
    return localAddresses().first { $0.addr == local }?.iface ?? ""
}

/// Local source address the kernel would use for `a` (UDP connect, nothing is sent).
func routeSource(_ a: IPAddr) -> IPAddr? {
    let fd = socket(a.is4 ? AF_INET : AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var ss = sockaddrStorage(a, port: 9)
    let slen = socklen_t(ss.ss_len)
    let ok = withUnsafePointer(to: &ss) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, slen) }
    }
    guard ok == 0 else { return nil }
    var out = sockaddr_storage()
    var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let r = withUnsafeMutablePointer(to: &out) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    guard r == 0 else { return nil }
    return withUnsafePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrIP($0) } }?
        .withoutZone
}

/// sockaddr_in/sockaddr_in6 for an address (zone → scope ID).
func sockaddrStorage(_ a: IPAddr, port: UInt16) -> sockaddr_storage {
    var ss = sockaddr_storage()
    if a.is4 {
        withUnsafeMutablePointer(to: &ss) {
            $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in
                p.pointee.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                p.pointee.sin_family = sa_family_t(AF_INET)
                p.pointee.sin_port = port.bigEndian
                withUnsafeMutableBytes(of: &p.pointee.sin_addr) { $0.copyBytes(from: a.bytes) }
            }
        }
    } else {
        withUnsafeMutablePointer(to: &ss) {
            $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in
                p.pointee.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                p.pointee.sin6_family = sa_family_t(AF_INET6)
                p.pointee.sin6_port = port.bigEndian
                withUnsafeMutableBytes(of: &p.pointee.sin6_addr) { $0.copyBytes(from: a.bytes) }
                p.pointee.sin6_scope_id = a.zone.isEmpty ? 0 : ifaceIndex(a.zone)
            }
        }
    }
    return ss
}

// MARK: - Foreign subnet hint (ADR 0010)

/// How to reach a device on the local link whose address is in a subnet this Mac has no
/// address in: a temporary secondary address (alias) in that subnet.
public struct NoRouteHint: Sendable, Equatable {
    /// Device address
    public var ip: String
    /// Assumed subnet of the device (/24, /16 for link-local)
    public var subnet: IPPrefix
    /// Suggested secondary address
    public var address: IPAddr
    /// Interface to add it to ("" = unknown)
    public var iface: String
    /// Shell command that adds the address ("" = interface unknown)
    public var command: String
    /// Shell command that removes it again
    public var undo: String

    /// “192.168.1.250/24”
    public var cidr: String { "\(address)/\(subnet.bits)" }
}

/// The hint for a device address outside every local network; `nil` for local addresses,
/// non-IPv4 addresses and when the classification is impossible. `used` lists addresses that
/// must not be suggested (e.g. other cameras in that subnet). Never applied automatically:
/// that needs administrator rights (see ADR 0010).
public func reachHint(_ ip: String, iface: String = "", used: [String] = []) -> NoRouteHint? {
    guard let a = IPAddr(ip), a.is4, foreignIPv4(ip) == true else { return nil }
    let avoid = Set(used + localAddresses().map { $0.addr.description })
    // The device's netmask is unknown. A /24 containing the camera is always enough for
    // on-link reachability; 169.254.0.0/16 is link-local by definition.
    let subnet = IPPrefix(a, a.isLinkLocal ? 16 : 24)
    var cand = subnet.addr
    for o in stride(from: 250, through: 200, by: -1) {
        var b = subnet.addr.bytes
        b[3] = UInt8(o)
        cand = IPAddr(bytes: b)
        if cand != a && !avoid.contains(cand.description) { break }
    }
    var h = NoRouteHint(ip: a.description, subnet: subnet, address: cand,
                        iface: iface.isEmpty ? ifaceForIP(ip) : iface, command: "", undo: "")
    if !h.iface.isEmpty {
        let mask = prefixToMask(subnet.bits)
        h.command = "sudo ifconfig \(h.iface) alias \(cand) netmask \(mask)"
        h.undo = "sudo ifconfig \(h.iface) -alias \(cand)"
    }
    return h
}
