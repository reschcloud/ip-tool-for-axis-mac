// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Enrichment of a discovered device: model/firmware/serial number, factory state, locked
// device information, protocol (HTTPS/HTTP) and route classification. Without credentials.
// Reference: Linux internal/axis/discovery.go (enrich, noRoute)

public enum Enrichment {
    /// Queries the device and returns a partial result to merge (`AxisDevice.merge`).
    /// Even on timeout or for an unreachable device there is a result with `enriched = true`
    /// (then without state); `nil` only if discovery itself was cancelled.
    public static func enrich(_ dev: AxisDevice, httpsOnly: Bool = false, httpsPort: Int = 443,
                              timeout: Duration = .seconds(6)) async -> AxisDevice? {
        let result = await withTaskGroup(of: Outcome.self, returning: AxisDevice?.self) { group in
            group.addTask { .done(await query(dev, httpsOnly: httpsOnly, httpsPort: httpsPort)) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timeout
            }
            // When the time is up, cancel the query – it then returns what it has.
            for await outcome in group {
                group.cancelAll()
                if case let .done(upd) = outcome { return upd }
            }
            return nil
        }
        return Task.isCancelled ? nil : result
    }

    private enum Outcome: Sendable {
        case done(AxisDevice)
        case timeout
    }

    private static func query(_ dev: AxisDevice, httpsOnly: Bool, httpsPort: Int) async -> AxisDevice {
        let c = dev.client(httpsOnly: httpsOnly, defaultHTTPSPort: httpsPort)
        var upd = AxisDevice(serial: dev.serial, ip: dev.ip, port: dev.port, enriched: true, source: dev.source,
                             scheme: dev.scheme, httpsPort: dev.httpsPort)
        upd.remoteIPv4 = dev.remoteIPv4 ?? (dev.ipv4.isEmpty ? nil : isRemoteIP(dev.ipv4))
        upd.remoteIPv6 = dev.remoteIPv6 ?? (dev.preferredIPv6.isEmpty ? nil : isRemoteIP(dev.preferredIPv6))
        // In parallel and first: a slow device can use up the whole query time
        let certName = dev.certificateHostname
        async let certValid: Bool? = certName.isEmpty ? false : CertificateCheck.valid(
            address: dev.ip, port: dev.httpsPort != 0 ? dev.httpsPort : httpsPort, hostname: certName)
        var infoError: VapixError?
        do {
            let info = try await c.basicInfo()
            upd.model = info.model
            upd.firmware = info.firmware
            if !info.serial.isEmpty { upd.serial = info.serial }
        } catch {
            infoError = error as? VapixError ?? .failed(error.localizedDescription)
        }
        // Locked = device information requires a login (newer firmware after setup)
        let locked = infoError?.isAuth == true
        if infoError == nil || locked { upd.locked = locked }
        var reachable = infoError == nil || locked
        if let needs = try? await c.needsInitialUser() {
            upd.needsSetup = needs
            reachable = true
        }
        // Only report the protocol if the device answered and the probe could run.
        // Otherwise leave it unknown instead of wrongly showing “HTTP”.
        let secure = await c.isSecure()
        let fixed = !dev.scheme.isEmpty
        let known = fixed || !Task.isCancelled
        if fixed {
            upd.https = secure
        } else if known && secure {
            upd.https = true
            reachable = true
        } else if known && reachable {
            upd.https = secure
        } else if known && infoError == .noHTTPS {
            upd.https = false
        }
        // Green lock: is the certificate valid for the host name? (display only, ADR 0015)
        if upd.https == true {
            upd.certValid = await certValid
        } else if upd.https == false {
            upd.certValid = false
        }
        if reachable {
            upd.online = true
            upd.lastSeen = Date()
        }
        // Discovered via multicast but no answer: is the address outside every local network?
        // (“HTTPS only” refused the device – that says nothing about the route)
        upd.noRouteIPv4 = infoError == .noHTTPS ? nil : noRoute(dev, reachable: reachable)
        return upd
    }

    /// Is an unanswered device unreachable because its address is in a subnet this Mac has no
    /// address in? Only mDNS/SSDP results are certainly on-link: multicast does not cross
    /// routers, while a manually entered address may be routed (ADR 0010).
    static func noRoute(_ dev: AxisDevice, reachable: Bool) -> Bool? {
        guard dev.source == DeviceSource.mdns || dev.source == DeviceSource.ssdp,
              let foreign = foreignIPv4(dev.ipv4) else { return nil }
        return !reachable && foreign
    }
}

/// Throttles enrichment: at most once per `interval` per address (address:port).
public struct EnrichThrottle: Sendable {
    public var interval: TimeInterval
    private var last: [String: Date] = [:]

    public init(interval: TimeInterval = 10) { self.interval = interval }

    /// `true` if the device should be queried now (then remembers the time).
    public mutating func due(_ dev: AxisDevice, now: Date = Date()) -> Bool {
        let ep = dev.endpoint
        guard !ep.isEmpty else { return false }
        if let t = last[ep], now.timeIntervalSince(t) < interval { return false }
        last[ep] = now
        return true
    }
}
