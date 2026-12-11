// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Darwin
import Foundation
import os

// ICMP echo and the IPv6 neighbor table.
// Reference: Linux internal/axis/ping.go and ipv6.go (Ping, PingAllNodes, Neighbors6).
//
// macOS allows unprivileged ICMP datagram sockets (no root needed). Differences to Linux:
// the kernel neither assigns the identifier nor filters replies by it, an IPv4 reply comes
// with its IP header, and the IPv4 checksum must be computed by us (ICMPv6: the kernel).
// There is no netlink: the neighbor table comes from `ndp -an`.

/// Why a ping failed.
public enum PingError: Error, Equatable, Sendable {
    /// No reply within the timeout
    case noReply
    /// Sending was impossible (no socket, no route …)
    case failed(String)

    public var isTimeout: Bool { self == .noReply }
}

public enum Ping {
    private static let seq = OSAllocatedUnfairLock(initialState: UInt16(0))

    /// Sends one echo request to `addr` (IPv4, IPv6, link-local with zone) and returns the
    /// round-trip time.
    public static func ping(_ addr: String, timeout: Duration = .milliseconds(600)) async throws(PingError) -> Duration {
        guard let a = IPAddr(addr) else { throw .failed(tr(format: "Invalid address %@", addr)) }
        let s = seq.withLock { v in v &+= 1; return v }
        let result: Result<Duration, PingError> = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                do {
                    cont.resume(returning: .success(try blockingPing(a, seq: s, timeout: timeout)))
                } catch {
                    cont.resume(returning: .failure(error as? PingError ?? .failed(error.localizedDescription)))
                }
            }
        }
        return try result.get()
    }

    private static func blockingPing(_ a: IPAddr, seq: UInt16, timeout: Duration) throws(PingError) -> Duration {
        let v4 = a.is4
        let fd = socket(v4 ? AF_INET : AF_INET6, SOCK_DGRAM, v4 ? IPPROTO_ICMP : IPPROTO_ICMPV6)
        guard fd >= 0 else { throw .failed(String(cString: strerror(errno))) }
        defer { close(fd) }
        let ident = UInt16.random(in: 1...UInt16.max)
        var msg: [UInt8] = [v4 ? 8 : 128, 0, 0, 0, UInt8(ident >> 8), UInt8(ident & 0xff),
                            UInt8(seq >> 8), UInt8(seq & 0xff), 0x61, 0x78, 0x69, 0x73] // "axis"
        if v4 {
            let c = icmpChecksum(msg)
            msg[2] = UInt8(c >> 8)
            msg[3] = UInt8(c & 0xff)
        }
        var dst = sockaddrStorage(a, port: 0)
        let start = ContinuousClock.now
        let dlen = socklen_t(dst.ss_len)
        let sent = withUnsafePointer(to: &dst) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, msg, msg.count, 0, $0, dlen) }
        }
        guard sent == msg.count else { throw .failed(String(cString: strerror(errno))) }
        var buf = [UInt8](repeating: 0, count: 1500)
        let deadline = start + timeout
        while true {
            let left = deadline - ContinuousClock.now
            guard left > .zero else { throw .noReply }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ms = Int32(max(1, left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000))
            guard poll(&pfd, 1, ms) > 0 else { continue }
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { continue }
            var off = 0
            if v4 && buf[0] >> 4 == 4 { off = Int(buf[0] & 0x0f) * 4 } // skip the IP header
            guard n - off >= 8 else { continue }
            let reply: UInt8 = v4 ? 0 : 129
            if buf[off] == reply && UInt16(buf[off + 4]) << 8 | UInt16(buf[off + 5]) == ident
                && UInt16(buf[off + 6]) << 8 | UInt16(buf[off + 7]) == seq {
                return ContinuousClock.now - start
            }
        }
    }

    /// Internet checksum (RFC 1071).
    static func icmpChecksum(_ b: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < b.count {
            sum += UInt32(b[i]) << 8 | UInt32(b[i + 1])
            i += 2
        }
        if i < b.count { sum += UInt32(b[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
        return ~UInt16(sum)
    }

    /// Tries the addresses in order and returns the first reply. `noReply` = at least one
    /// attempt timed out – then a failed fallback (e.g. no IPv6 route) is not reported as
    /// “ping not possible”.
    public static func pingAny(_ addrs: [String], timeout: Duration = .milliseconds(600),
                               using ping: PingFunction = { try await Ping.ping($0, timeout: $1) })
        async -> (rtt: Duration?, used: String, noReply: Bool, error: PingError?) {
        guard !addrs.isEmpty else { return (nil, "", false, .failed(tr("No address"))) }
        var noReply = false
        var last: PingError?
        for a in addrs {
            do {
                return (try await ping(a, timeout), a, false, nil)
            } catch {
                let e = error as? PingError ?? .failed(error.localizedDescription)
                last = e
                if e.isTimeout { noReply = true }
            }
        }
        return (nil, addrs.joined(separator: ", "), noReply, last)
    }

    /// Sends two ICMPv6 echo requests to ff02::1 on `iface`; the replies fill the neighbor
    /// table. Errors don't matter: then just what the kernel already knows.
    public static func pingAllNodes(_ iface: String) async {
        let index = ifaceIndex(iface)
        guard index != 0 else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                defer { cont.resume() }
                let fd = socket(AF_INET6, SOCK_DGRAM, IPPROTO_ICMPV6)
                guard fd >= 0 else { return }
                defer { close(fd) }
                var idx = index
                setsockopt(fd, IPPROTO_IPV6, IPV6_MULTICAST_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
                let msg: [UInt8] = [128, 0, 0, 0, 0x41, 0x58, 0, 1]
                var dst = sockaddrStorage(IPAddr(bytes: [0xff, 2] + [UInt8](repeating: 0, count: 13) + [1], zone: iface),
                                          port: 0)
                let dlen = socklen_t(dst.ss_len)
                for _ in 0..<2 {
                    _ = withUnsafePointer(to: &dst) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, msg, msg.count, 0, $0, dlen) }
                    }
                    usleep(100_000)
                }
            }
        }
    }
}

// MARK: - IPv6 neighbor table

/// An entry of the IPv6 neighbor table.
public struct Neighbor6: Sendable, Equatable {
    public var addr: String
    /// 12 upper-case hex characters
    public var mac: String
    public var iface: String
}

/// Reads the IPv6 neighbor table with `ndp -an` (no root needed).
public func neighbors6() async -> [Neighbor6] {
    guard let out = await runTool("/usr/sbin/ndp", ["-an"], timeout: .seconds(3)) else { return [] }
    return parseNDP(out)
}

/// Parses `ndp -an`:
///
///     Neighbor                      Linklayer Address  Netif Expire    St Flgs Prbs
///     fe80::aecc:8eff:fe12:3456%en0 ac:cc:8e:12:34:56    en0 23h59m59s S
///
/// macOS prints MAC bytes without leading zeros (“0:40:8c:1:2:3”).
func parseNDP(_ s: String) -> [Neighbor6] {
    var out: [Neighbor6] = []
    for line in s.split(whereSeparator: \.isNewline).dropFirst() {
        let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard f.count >= 3 else { continue }
        let mac = looseMAC(f[1])
        guard !mac.isEmpty, let a = IPAddr(f[0]), a.is6, !a.isMulticast else { continue }
        out.append(Neighbor6(addr: a.withoutZone.description, mac: mac, iface: f[2]))
    }
    return out
}

/// “0:40:8c:1:2:3” → “00408C010203”; "" if it is not a MAC.
func looseMAC(_ s: String) -> String {
    let parts = s.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 6, parts.allSatisfy({ (1...2).contains($0.count) && UInt8($0, radix: 16) != nil })
    else { return "" }
    return parts.map { ($0.count == 1 ? "0" : "") + $0.uppercased() }.joined()
}

/// Runs a tool and returns its standard output; `nil` on failure or timeout.
func runTool(_ path: String, _ args: [String], timeout: Duration) async -> String? {
    await withCheckedContinuation { cont in
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return cont.resume(returning: nil) }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            let secs = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            DispatchQueue.global().asyncAfter(deadline: .now() + secs, execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            cont.resume(returning: p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil)
        }
    }
}
