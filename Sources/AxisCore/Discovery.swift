// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Network
import dnssd
import os

// Discovery runs on two tracks like AXIS IP Utility:
//   - Bonjour/mDNS: NWBrowser for both service types, resolved with dns_sd (host name + IPv4)
//   - SSDP/UPnP: multicast M-SEARCH now and then every 30 s
// Every find is enriched afterwards (see Enrichment), throttled per address.
// Reference: Linux internal/axis/discovery.go

/// Something discovery reports.
public enum DiscoveryEvent: Sendable, Equatable {
    /// Partial information about a device – merge it with `DeviceRegistry.update`.
    case device(AxisDevice)
    /// A discovery method does not work (the others keep running).
    case warning(String)
}

public struct DiscoveryOptions: Sendable {
    public var bonjour = true
    public var ssdp = true
    /// Enrich finds (model, factory state, HTTPS …)
    public var enrich = true
    public var httpsOnly = false
    /// Only change in tests
    public var httpsPort = 443
    public var ssdpInterval: Duration = .seconds(30)
    /// How long to collect SSDP responses per round
    public var ssdpListen: Duration = .seconds(4)
    /// Only change in tests
    public var ssdpHost = "239.255.255.250"
    public var ssdpPort: UInt16 = 1900

    public init(bonjour: Bool = true, ssdp: Bool = true, enrich: Bool = true, httpsOnly: Bool = false) {
        self.bonjour = bonjour; self.ssdp = ssdp; self.enrich = enrich; self.httpsOnly = httpsOnly
    }
}

public enum Discovery {
    static let mdnsTypes = ["_axis-video._tcp", "_vapix-http._tcp"]
    static let ssdpTargets = ["urn:axis-com:service:BasicService:1", "upnp:rootdevice"]

    /// Searches until the stream is no longer consumed (or the consuming task is cancelled).
    public static func events(_ opts: DiscoveryOptions = DiscoveryOptions()) -> AsyncStream<DiscoveryEvent> {
        AsyncStream { cont in
            let task = Task {
                await run(opts, cont)
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(_ opts: DiscoveryOptions, _ out: AsyncStream<DiscoveryEvent>.Continuation) async {
        let (finds, findsCont) = AsyncStream.makeStream(of: AxisDevice.self)
        let emit: @Sendable (AxisDevice) -> Void = { dev in
            out.yield(.device(dev))
            findsCont.yield(dev)
        }
        let warn: @Sendable (String) -> Void = { out.yield(.warning($0)) }

        await withTaskGroup(of: Void.self) { group in
            if opts.bonjour {
                for type in mdnsTypes {
                    group.addTask { await browse(type, emit: emit, warn: warn) }
                }
            }
            if opts.ssdp {
                group.addTask {
                    while !Task.isCancelled {
                        await ssdpRound(opts, emit: emit, warn: warn)
                        try? await Task.sleep(for: opts.ssdpInterval)
                    }
                }
            }
            // Enrichment of every find, at most every 30 s per address
            group.addTask {
                await withTaskGroup(of: Void.self) { enrichers in
                    var throttle = EnrichThrottle()
                    for await dev in finds {
                        guard opts.enrich, dev.online, throttle.due(dev) else { continue }
                        enrichers.addTask {
                            if let upd = await Enrichment.enrich(dev, httpsOnly: opts.httpsOnly,
                                                                 httpsPort: opts.httpsPort) {
                                out.yield(.device(upd))
                            }
                        }
                    }
                }
            }
            await group.waitForAll()
        }
        findsCont.finish()
    }

    // MARK: - Bonjour

    /// Browses one service type until cancelled.
    private static func browse(_ type: String, emit: @escaping @Sendable (AxisDevice) -> Void,
                               warn: @escaping @Sendable (String) -> Void) async {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: NWParameters())
        let warned = OSAllocatedUnfairLock(initialState: false)
        browser.stateUpdateHandler = { state in
            let message: String?
            switch state {
            case let .waiting(e) where e == .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)):
                message = tr("Local network access denied – allow it in System Settings › Privacy & Security › Local Network")
            case let .failed(e):
                message = tr(format: "Bonjour/mDNS not available: %@", e.localizedDescription)
            default:
                message = nil
            }
            if let message, warned.withLock({ w in defer { w = true }; return !w }) { warn(message) }
        }
        browser.browseResultsChangedHandler = { _, changes in
            for change in changes {
                switch change {
                case let .added(result):
                    guard let svc = BonjourService(result) else { continue }
                    Task { if let dev = await svc.resolve() { emit(dev) } }
                case let .removed(result):
                    guard let svc = BonjourService(result) else { continue }
                    let (label, mac) = splitServiceName(svc.name)
                    let serial = normMAC(mac)
                    if !serial.isEmpty {
                        emit(AxisDevice(serial: serial, name: label, online: false, source: "mDNS"))
                    }
                default:
                    break
                }
            }
        }
        browser.start(queue: .global())
        await withTaskCancellationHandler {
            // Runs until discovery is cancelled
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        } onCancel: {
            browser.cancel()
        }
    }

    // MARK: - SSDP

    private static func ssdpRound(_ opts: DiscoveryOptions, emit: @escaping @Sendable (AxisDevice) -> Void,
                                  warn: @escaping @Sendable (String) -> Void) async {
        let responses: [SSDPResponse]
        do {
            responses = try await ssdpSearch(host: opts.ssdpHost, port: opts.ssdpPort, listen: opts.ssdpListen)
        } catch {
            warn(tr(format: "SSDP: %@", error.localizedDescription))
            return
        }
        var seen = Set<String>()
        await withTaskGroup(of: Void.self) { group in
            for r in responses {
                let h = parseSSDP(r.message)
                guard let loc = h["location"], !loc.isEmpty, !seen.contains(loc) else { continue }
                let hint = ((h["server"] ?? "") + (h["st"] ?? "") + (h["usn"] ?? "")).lowercased()
                guard hint.contains("axis") || isAxisOUI(normMAC(h["usn"] ?? "")) else { continue }
                seen.insert(loc)
                group.addTask { emit(await ssdpFetch(ip: r.from, location: loc)) }
            }
        }
    }

    /// Loads the device description, but only from the responding device itself.
    private static func ssdpFetch(ip: String, location: String) async -> AxisDevice {
        var dev = AxisDevice(ip: ip, port: 80, online: true, source: "SSDP")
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
    static func ssdpSearch(host: String, port: UInt16, listen: Duration) async throws -> [SSDPResponse] {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global().async {
                    cont.resume(with: Result { try ssdpSearchBlocking(host: host, port: port, listen: listen,
                                                                       cancelled: { cancelled.withLock { $0 } }) })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private static func ssdpSearchBlocking(host: String, port: UInt16, listen: Duration,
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
            for st in ssdpTargets {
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

// MARK: - Bonjour resolution (dns_sd)

/// A Bonjour service from NWBrowser, reduced to Sendable values.
struct BonjourService: Sendable {
    var name: String
    var type: String
    var domain: String
    var interfaceIndex: UInt32
    var txt: [String: String]

    init?(_ r: NWBrowser.Result) {
        guard case let .service(name, type, domain, interface) = r.endpoint else { return nil }
        self.name = name
        self.type = type
        self.domain = domain.isEmpty ? "local." : domain
        self.interfaceIndex = interface.map { UInt32($0.index) } ?? 0
        if case let .bonjour(record) = r.metadata {
            txt = record.dictionary
        } else {
            txt = [:]
        }
    }

    /// Host name, IPv4 address and port; `nil` if not resolvable or loopback only.
    func resolve() async -> AxisDevice? {
        guard let target = await DNSQuery<ResolvedTarget>.resolve(name: name, type: type, domain: domain,
                                                                  interfaceIndex: interfaceIndex),
              let ip = await DNSQuery<String>.ipv4(host: target.host, interfaceIndex: interfaceIndex)
        else { return nil }
        let (label, mac) = splitServiceName(name)
        var dev = AxisDevice(ip: ip, port: target.port, name: label, online: true, source: "mDNS")
        var host = target.host
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasSuffix(".local") { host.removeLast(6) }
        dev.hostname = host
        let mac2 = txt.first { $0.key.caseInsensitiveCompare("macaddress") == .orderedSame }?.value ?? ""
        dev.serial = normMAC(mac2)
        if dev.serial.isEmpty { dev.serial = normMAC(mac) }
        return dev
    }
}

struct ResolvedTarget: Sendable {
    var host: String
    var port: Int
}

/// One dns_sd query with timeout. All callbacks run on `queue`, which serializes the state.
private final class DNSQuery<T: Sendable>: @unchecked Sendable {
    private let queue = DispatchQueue(label: "axisiptool.dnssd")
    private var ref: DNSServiceRef?
    private var cont: CheckedContinuation<T?, Never>?

    /// `start` creates the query with the context pointer; it must return the service ref.
    private func run(timeout: TimeInterval,
                     _ start: @escaping @Sendable (UnsafeMutableRawPointer, inout DNSServiceRef?) -> DNSServiceErrorType) async -> T? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
                queue.async {
                    self.cont = c
                    let ctx = Unmanaged.passRetained(self).toOpaque() // released in finish
                    var r: DNSServiceRef?
                    guard start(ctx, &r) == kDNSServiceErr_NoError, let r else {
                        self.finish(nil)
                        return
                    }
                    self.ref = r
                    DNSServiceSetDispatchQueue(r, self.queue)
                    self.queue.asyncAfter(deadline: .now() + timeout) { self.finish(nil) }
                }
            }
        } onCancel: {
            queue.async { self.finish(nil) }
        }
    }

    /// Only call on `queue`.
    fileprivate func finish(_ value: T?) {
        guard let c = cont else { return }
        cont = nil
        if let r = ref {
            DNSServiceRefDeallocate(r)
            ref = nil
        }
        c.resume(returning: value)
        Unmanaged.passUnretained(self).release()
    }

    fileprivate static func from(_ ctx: UnsafeMutableRawPointer?) -> DNSQuery<T> {
        Unmanaged<DNSQuery<T>>.fromOpaque(ctx!).takeUnretainedValue()
    }
}

extension DNSQuery where T == ResolvedTarget {
    static func resolve(name: String, type: String, domain: String, interfaceIndex: UInt32) async -> ResolvedTarget? {
        await DNSQuery().run(timeout: 5) { ctx, ref in
            DNSServiceResolve(&ref, 0, interfaceIndex, name, type, domain, { _, _, _, err, _, host, port, _, _, ctx in
                let q = DNSQuery<ResolvedTarget>.from(ctx)
                guard err == kDNSServiceErr_NoError, let host else { return q.finish(nil) }
                q.finish(ResolvedTarget(host: String(cString: host), port: Int(UInt16(bigEndian: port))))
            }, ctx)
        }
    }
}

extension DNSQuery where T == String {
    /// First IPv4 address of `host` that is not loopback (services published locally on lo are ignored).
    static func ipv4(host: String, interfaceIndex: UInt32) async -> String? {
        await DNSQuery().run(timeout: 5) { ctx, ref in
            DNSServiceGetAddrInfo(&ref, 0, interfaceIndex, DNSServiceProtocol(kDNSServiceProtocol_IPv4), host,
                                  { _, _, _, err, _, addr, _, ctx in
                let q = DNSQuery<String>.from(ctx)
                guard err == kDNSServiceErr_NoError, let addr, addr.pointee.sa_family == sa_family_t(AF_INET)
                else { return }
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
                let ip = cString(buf)
                if !ip.hasPrefix("127.") { q.finish(ip) }
            }, ctx)
        }
    }
}

// MARK: - Parsers

/// NUL-terminated C buffer → String.
func cString(_ buf: [CChar]) -> String {
    String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// “AXIS M3045-V - ACCC8E123456” → (“AXIS M3045-V”, “ACCC8E123456”)
func splitServiceName(_ name: String) -> (label: String, mac: String) {
    guard let r = name.range(of: " - ", options: .backwards) else { return (name, "") }
    return (String(name[..<r.lowerBound]), String(name[r.upperBound...]))
}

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
