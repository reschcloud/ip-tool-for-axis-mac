// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Enrichment of a discovered device: model/firmware/serial number, factory state, locked
// device information and protocol (HTTPS/HTTP). Without credentials.
// Reference: Linux internal/axis/discovery.go (enrich, emit)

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
        let c = VapixClient(host: dev.ip, port: dev.port, httpsOnly: httpsOnly, httpsPort: httpsPort)
        var upd = AxisDevice(serial: dev.serial, ip: dev.ip, port: dev.port, enriched: true,
                             online: true, source: dev.source)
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
        // Only report the protocol if the device answered at this address
        // (otherwise e.g. a dead link-local address would show up as “HTTP”).
        let secure = await c.isSecure()
        if reachable || secure {
            upd.https = secure
        } else if infoError == .noHTTPS {
            upd.https = false
        }
        return upd
    }
}

/// Throttles enrichment: at most once per `interval` per address (IP:port).
public struct EnrichThrottle: Sendable {
    public var interval: TimeInterval
    private var last: [String: Date] = [:]

    public init(interval: TimeInterval = 30) { self.interval = interval }

    /// `true` if the device should be queried now (then remembers the time).
    public mutating func due(_ dev: AxisDevice, now: Date = Date()) -> Bool {
        let ep = dev.endpoint
        guard !ep.isEmpty else { return false }
        if let t = last[ep], now.timeIntervalSince(t) < interval { return false }
        last[ep] = now
        return true
    }
}
