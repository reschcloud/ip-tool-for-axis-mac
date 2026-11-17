// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import AxisCore

/// Port 1 ist auf localhost geschlossen → kein HTTPS bzw. Gerät nicht erreichbar.
private let closed = 1

private func found(_ cam: FakeCamera, serial: String = "") -> AxisDevice {
    AxisDevice(serial: serial, ip: "127.0.0.1", port: cam.port, online: true, source: "mDNS")
}

@Suite struct EnrichmentTests {
    @Test func werkszustand() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        // Fund per SSDP noch ohne Seriennummer
        let u = try #require(await Enrichment.enrich(found(cam), httpsPort: closed))
        #expect(u.serial == "ACCC8E112233" && u.model == "AXIS M3045-V Network Camera" && u.firmware == "11.11.73")
        #expect(u.needsSetup == true && u.locked == false && u.https == false && u.enriched && u.online)
        #expect(u.source == "mDNS" && u.connection == "HTTP")

        var r = DeviceRegistry()
        r.update(found(cam))
        let ch = r.update(u)
        #expect(ch.key == "ACCC8E112233" && r[ch.key]?.status() == "Kein Passwort gesetzt")
    }

    /// Neuere Firmware nach der Einrichtung: Geräteinfos nur mit Anmeldung.
    @Test func gesperrt() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.locked = true }
        let u = try #require(await Enrichment.enrich(found(cam, serial: "ACCC8E112233"), httpsPort: closed))
        #expect(u.locked == true && u.needsSetup == false && u.https == false)
        #expect(u.model.isEmpty && u.serial == "ACCC8E112233")
        #expect(u.isLocked && u.status() == "Nicht angemeldet")
    }

    /// Eingerichtet, Geräteinfos aber weiter offen (ältere Firmware).
    @Test func eingerichtetOffen() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let u = try #require(await Enrichment.enrich(found(cam), httpsPort: closed))
        #expect(u.locked == false && u.needsSetup == false && !u.model.isEmpty)
    }

    /// Tote Adresse (z. B. Link-Local): keine Zustandsangaben, auch kein „HTTP“.
    @Test func unerreichbar() async throws {
        let dev = AxisDevice(serial: "ACCC8E000001", ip: "127.0.0.1", port: closed, online: true)
        let u = try #require(await Enrichment.enrich(dev, httpsPort: closed))
        #expect(u.enriched && u.locked == nil && u.needsSetup == nil && u.https == nil && u.model.isEmpty)
    }

    @Test func nurHTTPS() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        let u = try #require(await Enrichment.enrich(found(cam), httpsOnly: true, httpsPort: closed))
        #expect(u.https == false && u.needsSetup == nil && u.locked == nil)
        #expect(u.status(httpsOnly: true) == "Kein HTTPS")
    }

    @available(macOS 15, *)
    @Test func https() async throws {
        let cam = try await FakeCamera.start(tls: true)
        defer { cam.stop() }
        let dev = AxisDevice(ip: "127.0.0.1", port: closed, online: true)
        let u = try #require(await Enrichment.enrich(dev, httpsOnly: true, httpsPort: cam.port))
        #expect(u.https == true && u.needsSetup == true && u.serial == "ACCC8E112233" && u.connection == "HTTPS")
    }

    /// Hängendes Gerät: nach der Zeitgrenze kommt ein leeres Ergebnis statt gar keinem.
    @Test func zeitueberschreitung() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.hang = true }
        let start = ContinuousClock.now
        let u = try #require(await Enrichment.enrich(found(cam, serial: "ACCC8E000002"), httpsPort: closed,
                                                     timeout: .milliseconds(500)))
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(u.enriched && u.serial == "ACCC8E000002" && u.needsSetup == nil && u.locked == nil && u.https == nil)
    }

    /// Abgebrochene Suche liefert nichts mehr.
    @Test func abbruch() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.hang = true }
        let dev = found(cam)
        let task = Task { await Enrichment.enrich(dev, httpsPort: closed) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(await task.value == nil)
    }

    @Test func drosselung() {
        var t = EnrichThrottle(interval: 30)
        let d = AxisDevice(ip: "10.0.0.5", port: 80)
        let t0 = Date(timeIntervalSince1970: 1000)
        let results = [
            t.due(d, now: t0),
            t.due(d, now: t0.addingTimeInterval(10)),
            t.due(AxisDevice(ip: "10.0.0.5"), now: t0.addingTimeInterval(10)), // Port 0 = 80
            t.due(AxisDevice(ip: "10.0.0.5", port: 8080), now: t0.addingTimeInterval(10)),
            t.due(d, now: t0.addingTimeInterval(31)),
            t.due(AxisDevice(serial: "ACCC8E000001"), now: t0), // ohne Adresse nie
        ]
        #expect(results == [true, false, false, true, true, false])
    }
}
