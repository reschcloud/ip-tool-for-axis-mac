// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Testing
@testable import AxisCore

/// Port 1 is closed on localhost → no HTTPS or device unreachable.
private let closed = 1

private func found(_ cam: FakeCamera, serial: String = "") -> AxisDevice {
    AxisDevice(serial: serial, ip: "127.0.0.1", port: cam.port, online: true, source: "mDNS")
}

@Suite struct EnrichmentTests {
    @Test func factoryState() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        // found via SSDP, no serial number yet
        let u = try #require(await Enrichment.enrich(found(cam), httpsPort: closed))
        #expect(u.serial == "ACCC8E112233" && u.model == "AXIS M3045-V Network Camera" && u.firmware == "11.11.73")
        #expect(u.needsSetup == true && u.locked == false && u.https == false && u.enriched && u.online)
        #expect(u.source == "mDNS" && u.connection == "HTTP")

        var r = DeviceRegistry()
        r.update(found(cam))
        let ch = r.update(u)
        #expect(ch.key == "ACCC8E112233" && r[ch.key]?.status() == .noPassword)
    }

    /// Newer firmware after setup: device information only with login.
    @Test func locked() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.locked = true }
        let u = try #require(await Enrichment.enrich(found(cam, serial: "ACCC8E112233"), httpsPort: closed))
        #expect(u.locked == true && u.needsSetup == false && u.https == false)
        #expect(u.model.isEmpty && u.serial == "ACCC8E112233")
        #expect(u.isLocked && u.status() == .notLoggedIn)
    }

    /// Set up, but device information still open (older firmware).
    @Test func setUpButOpen() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let u = try #require(await Enrichment.enrich(found(cam), httpsPort: closed))
        #expect(u.locked == false && u.needsSetup == false && !u.model.isEmpty)
    }

    /// Dead address (e.g. link-local): no state, not even “HTTP”.
    @Test func unreachable() async throws {
        let dev = AxisDevice(serial: "ACCC8E000001", ip: "127.0.0.1", port: closed, online: true)
        let u = try #require(await Enrichment.enrich(dev, httpsPort: closed))
        #expect(u.enriched && u.locked == nil && u.needsSetup == nil && u.https == nil && u.model.isEmpty)
    }

    @Test func httpsOnly() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        let u = try #require(await Enrichment.enrich(found(cam), httpsOnly: true, httpsPort: closed))
        #expect(u.https == false && u.needsSetup == nil && u.locked == nil)
        // Not reachable via HTTPS: the enrichment doesn't count as a sign of life; merged into
        // the discovered (online) device the status names the reason
        var d = found(cam)
        d.merge(u)
        #expect(d.status(httpsOnly: true) == .noHTTPS)
    }

    @available(macOS 15, *)
    @Test func https() async throws {
        let cam = try await FakeCamera.start(tls: true)
        defer { cam.stop() }
        let dev = AxisDevice(ip: "127.0.0.1", port: closed, online: true)
        let u = try #require(await Enrichment.enrich(dev, httpsOnly: true, httpsPort: cam.port))
        #expect(u.https == true && u.needsSetup == true && u.serial == "ACCC8E112233" && u.connection == "HTTPS")
        // No host name known: the lock stays grey
        #expect(u.certValid == false)

        // Self-signed certificate (like the cameras' default): not valid for the host name
        let named = AxisDevice(ip: "localhost", port: closed, online: true)
        let v = try #require(await Enrichment.enrich(named, httpsOnly: true, httpsPort: cam.port))
        #expect(v.https == true && v.certValid == false)
    }

    /// Hanging device: after the time limit there is an empty result rather than none.
    @Test func timeout() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.hang = true }
        let start = ContinuousClock.now
        let u = try #require(await Enrichment.enrich(found(cam, serial: "ACCC8E000002"), httpsPort: closed,
                                                     timeout: .milliseconds(500)))
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(u.enriched && u.serial == "ACCC8E000002" && u.needsSetup == nil && u.locked == nil && u.https == nil)
    }

    /// A cancelled discovery returns nothing.
    @Test func cancellation() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.hang = true }
        let dev = found(cam)
        let task = Task { await Enrichment.enrich(dev, httpsPort: closed) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(await task.value == nil)
    }

    @Test func throttling() {
        var t = EnrichThrottle(interval: 30)
        let d = AxisDevice(ip: "10.0.0.5", port: 80)
        let t0 = Date(timeIntervalSince1970: 1000)
        let results = [
            t.due(d, now: t0),
            t.due(d, now: t0.addingTimeInterval(10)),
            t.due(AxisDevice(ip: "10.0.0.5"), now: t0.addingTimeInterval(10)), // port 0 = 80
            t.due(AxisDevice(ip: "10.0.0.5", port: 8080), now: t0.addingTimeInterval(10)),
            t.due(d, now: t0.addingTimeInterval(31)),
            t.due(AxisDevice(serial: "ACCC8E000001"), now: t0), // never without an address
        ]
        #expect(results == [true, false, false, true, true, false])
    }
}
