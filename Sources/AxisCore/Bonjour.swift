// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Network
import dnssd
import os

// Bonjour/mDNS: NWBrowser for both service types, resolved with dns_sd (host name, IPv4,
// IPv6, interface). Reference: Linux internal/axis/discovery.go (avahi, avahiResolve)

enum Bonjour {
    static let types = ["_axis-video._tcp", "_vapix-http._tcp"]

    /// Browses one service type until cancelled.
    static func browse(_ type: String, emit: @escaping @Sendable (AxisDevice) -> Void,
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
                    let serial = normMAC(svc.txtSerial.isEmpty ? mac : svc.txtSerial)
                    if !serial.isEmpty {
                        emit(AxisDevice(serial: serial, name: label, source: DeviceSource.mdns, gone: true))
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
}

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

    /// Serial number from TXT: _axis-video has “macaddress=…”, _vapix-http “sn=…” (its service
    /// name may lack the MAC suffix).
    var txtSerial: String {
        for (k, v) in txt where k.caseInsensitiveCompare("macaddress") == .orderedSame || k.caseInsensitiveCompare("sn") == .orderedSame {
            let m = normMAC(v)
            if !m.isEmpty { return m }
        }
        return ""
    }

    /// Host name, IPv4/IPv6 address, port and interface; `nil` if not resolvable or loopback only.
    func resolve() async -> AxisDevice? {
        guard let target = await DNSQuery<ResolvedTarget>.resolve(name: name, type: type, domain: domain,
                                                                  interfaceIndex: interfaceIndex),
              let ip = await DNSQuery<String>.address(host: target.host, interfaceIndex: interfaceIndex, v6: false)
        else { return nil }
        let (label, mac) = splitServiceName(name)
        var dev = AxisDevice(ip: ip, port: target.port, name: label, online: true, source: DeviceSource.mdns,
                             iface: ifaceName(Int(interfaceIndex)), lastSeen: Date())
        var host = target.host
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasSuffix(".local") { host.removeLast(6) }
        dev.hostname = host
        // IPv6 address (AAAA) if the device announces it via mDNS
        if let v6 = await DNSQuery<String>.address(host: target.host, interfaceIndex: interfaceIndex, v6: true),
           let a = IPAddr(v6), !a.isLoopback {
            dev.ipv6 = [a.withoutZone.description]
        }
        dev.serial = txtSerial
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
    private let queue = DispatchQueue(label: "iptoolforaxis.dnssd")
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
    /// First IPv4 (or IPv6) address of `host` that is not loopback (services published
    /// locally on lo are ignored). IPv6 waits less: many devices announce no AAAA record.
    static func address(host: String, interfaceIndex: UInt32, v6: Bool) async -> String? {
        let proto = DNSServiceProtocol(v6 ? kDNSServiceProtocol_IPv6 : kDNSServiceProtocol_IPv4)
        return await DNSQuery().run(timeout: v6 ? 2 : 5) { ctx, ref in
            DNSServiceGetAddrInfo(&ref, 0, interfaceIndex, proto, host, { _, _, _, err, _, addr, _, ctx in
                let q = DNSQuery<String>.from(ctx)
                guard err == kDNSServiceErr_NoError, let addr, let a = sockaddrIP(addr) else { return }
                if !a.isLoopback && !a.isUnspecified { q.finish(a.withoutZone.description) }
            }, ctx)
        }
    }
}

/// NUL-terminated C buffer → String.
func cString(_ buf: [CChar]) -> String {
    String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// “AXIS M3045-V - ACCC8E123456” → (“AXIS M3045-V”, “ACCC8E123456”)
func splitServiceName(_ name: String) -> (label: String, mac: String) {
    guard let r = name.range(of: " - ", options: .backwards) else { return (name, "") }
    return (String(name[..<r.lowerBound]), String(name[r.upperBound...]))
}
