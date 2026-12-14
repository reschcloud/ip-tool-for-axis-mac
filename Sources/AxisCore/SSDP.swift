// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import os

// SSDP/UPnP: multicast M-SEARCH via a plain BSD UDP socket (Network.framework cannot receive
// the unicast replies to a multicast M-SEARCH). Reference: Linux internal/axis/discovery.go (ssdp)

enum SSDP {
    static let targets = ["urn:axis-com:service:BasicService:1", "upnp:rootdevice"]

    struct Warning: Sendable, Equatable {
        var text: String
        var detail: String?
    }

    /// One search round: M-SEARCH, collect replies, load the device descriptions. Returns why
    /// the search failed, nil if it ran.
    @discardableResult
    static func round(host: String, port: UInt16, listen: Duration,
                      emit: @escaping @Sendable (AxisDevice) -> Void) async -> Warning? {
        let responses: [SSDPResponse]
        do {
            responses = try await search(host: host, port: port, listen: listen)
        } catch {
            return warning(error)
        }
        var seen = Set<String>()
        await withTaskGroup(of: Void.self) { group in
            for r in responses {
                let h = parseSSDP(r.message)
                guard let loc = h["location"], !loc.isEmpty, !seen.contains(loc) else { continue }
                let hint = ((h["server"] ?? "") + (h["st"] ?? "") + (h["usn"] ?? "")).lowercased()
                guard hint.contains("axis") || isAxisOUI(normMAC(h["usn"] ?? "")) else { continue }
                seen.insert(loc)
                group.addTask { emit(await fetch(ip: r.from, location: loc)) }
            }
        }
        return nil
    }

    /// The warning for a failed search. macOS answers the multicast send with “No route to
    /// host” when local network access is not allowed (or there is no usable network).
    static func warning(_ error: Error) -> Warning {
        if (error as? POSIXError)?.code == .EHOSTUNREACH {
            return Warning(text: tr("SSDP search not possible: no access to the local network"),
                           detail: tr("macOS rejects the multicast search with “No route to host”. Usually access to the local network is not allowed: System Settings › Privacy & Security › Local Network › IP Tool for AXIS (in Terminal: the terminal app). Otherwise check the network connection, e.g. an active VPN or no network at all. Without SSDP, cameras are found via Bonjour/mDNS or can be added manually."))
        }
        return Warning(text: tr(format: "SSDP: %@", error.localizedDescription))
    }

    /// Loads the device description, but only from the responding device itself.
    static func fetch(ip: String, location: String) async -> AxisDevice {
        var dev = AxisDevice(ip: ip, port: 80, online: true, source: DeviceSource.ssdp, iface: ifaceForIP(ip),
                             lastSeen: Date())
        guard let url = URL(string: location), url.host == ip else { return dev }
        var req = URLRequest(url: url, timeoutInterval: 3)
        req.httpMethod = "GET"
        guard let (data, _) = try? await VapixSession.shared.data(for: req),
              let desc = parseRootDesc(data) else { return dev }
        dev.name = desc.friendlyName
        dev.model = desc.modelName
        dev.serial = normMAC(desc.serialNumber)
        if let p = URL(string: desc.presentationURL)?.port { dev.port = p }
        return dev
    }

    struct SSDPResponse: Sendable {
        var from: String
        var message: String
    }

    /// Sends M-SEARCH and collects the responses for `listen`. Blocking socket on a worker thread.
    static func search(host: String, port: UInt16, listen: Duration) async throws -> [SSDPResponse] {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global().async {
                    cont.resume(with: Result { try searchBlocking(host: host, port: port, listen: listen,
                                                                       cancelled: { cancelled.withLock { $0 } }) })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private static func searchBlocking(host: String, port: UInt16, listen: Duration,
                                           cancelled: () -> Bool) throws -> [SSDPResponse] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &dst.sin_addr) == 1 else { throw POSIXError(.EINVAL) }

        for round in 0..<2 {
            for st in targets {
                let msg = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: \(st)\r\n\r\n"
                let sent = msg.withCString { p in
                    withUnsafePointer(to: &dst) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(fd, p, strlen(p), 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                if sent < 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            }
            if round == 0 { usleep(200_000) }
        }

        var out: [SSDPResponse] = []
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = ContinuousClock.now + listen
        while ContinuousClock.now < deadline && !cancelled() {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { continue } // timeout → check deadline/cancellation
            var addr = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &addr, socklen_t(INET_ADDRSTRLEN))
            out.append(SSDPResponse(from: cString(addr),
                                    message: String(decoding: buf[0..<n], as: UTF8.self)))
        }
        return out
    }
}

// MARK: - Parsers

/// Headers of an SSDP response (lower-case keys).
func parseSSDP(_ msg: String) -> [String: String] {
    var h: [String: String] = [:]
    for line in msg.components(separatedBy: "\r\n").dropFirst() {
        guard let i = line.firstIndex(of: ":") else { continue }
        h[line[..<i].trimmingCharacters(in: .whitespaces).lowercased()] =
            line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
    }
    return h
}

/// The interesting fields of a UPnP device description.
struct RootDesc: Sendable, Equatable {
    var friendlyName = ""
    var modelName = ""
    var serialNumber = ""
    var presentationURL = ""
}

/// Parses rootdesc.xml (only the top-level device; no external entities).
func parseRootDesc(_ data: Data) -> RootDesc? {
    final class Delegate: NSObject, XMLParserDelegate {
        var path: [String] = []
        var text = ""
        var desc = RootDesc()
        func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            path.append(name)
            text = ""
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if path.count == 3 && path[0] == "root" && path[1] == "device" {
                let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
                switch name {
                case "friendlyName": desc.friendlyName = v
                case "modelName": desc.modelName = v
                case "serialNumber": desc.serialNumber = v
                case "presentationURL": desc.presentationURL = v
                default: break
                }
            }
            path.removeLast()
        }
    }
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    let d = Delegate()
    parser.delegate = d
    return parser.parse() ? d.desc : nil
}

