// SPDX-License-Identifier: GPL-3.0-or-later
// Portiert aus axis_ip_tool_linux/internal/axis/registry_test.go

import Testing
@testable import AxisCore

@Suite struct DeviceRegistryTests {
    @Test func zusammenfuehren() throws {
        var r = DeviceRegistry()
        // SSDP zuerst, noch ohne Seriennummer
        var ch = r.update(AxisDevice(ip: "10.0.0.5", port: 80, name: "Cam", online: true))
        #expect(ch.added && ch.key == "10.0.0.5")
        // Anreicherung liefert Seriennummer -> umschlüsseln
        ch = r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", port: 80, model: "M3045", online: true))
        #expect(ch.key == "ACCC8E000001" && ch.removed == "10.0.0.5" && ch.added)
        // mDNS mit derselben Seriennummer -> gleiches Gerät
        ch = r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", port: 80, needsSetup: true, online: true))
        #expect(!ch.added && ch.removed.isEmpty && r.count == 1)
        let d = try #require(r["ACCC8E000001"])
        #expect(d.name == "Cam" && d.model == "M3045" && d.status() == "Kein Passwort gesetzt")
        // Zweites Gerät, gleiche IP, anderer Port
        #expect(r.update(AxisDevice(serial: "ACCC8E000002", ip: "10.0.0.5", port: 8080, online: true)).added)
        // Offline-Meldung für unbekanntes Gerät wird ignoriert
        #expect(r.update(AxisDevice(serial: "ACCC8E000009", online: false)).key.isEmpty)
        #expect(r.count == 2)
    }

    @Test func linkLocalVerdraengtKeineRoutbareAdresse() {
        var r = DeviceRegistry()
        r.update(AxisDevice(serial: "ACCC8EBD0790", ip: "100.64.19.186", port: 80, online: true))
        r.update(AxisDevice(serial: "ACCC8EBD0790", ip: "169.254.12.34", port: 80, online: true))
        #expect(r["ACCC8EBD0790"]?.ip == "100.64.19.186")
        // Umgekehrt: zuerst nur Link-Local bekannt, dann die echte Adresse
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "169.254.1.1", online: true))
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", online: true))
        #expect(r["ACCC8E000001"]?.ip == "10.0.0.5")
    }

    @Test func gesperrtStatus() {
        var r = DeviceRegistry()
        r.update(AxisDevice(serial: "ACCC8E000002", ip: "10.0.0.6", locked: true, online: true))
        #expect(r["ACCC8E000002"]?.status() == "Nicht angemeldet")
        r.update(AxisDevice(serial: "ACCC8E000002", unlocked: true, online: true))
        r.update(AxisDevice(serial: "ACCC8E000002", ip: "10.0.0.6", locked: true, online: true)) // erneute Anreicherung
        #expect(r["ACCC8E000002"]?.status() == "Angemeldet")
    }

    @Test func zustandDerLinkLocalAdresseIgnoriert() throws {
        var r = DeviceRegistry()
        r.update(AxisDevice(serial: "ACCC8E000003", ip: "10.0.0.7", https: true, online: true))
        r.update(AxisDevice(serial: "ACCC8E000003", ip: "169.254.3.3", locked: true, https: false, online: true))
        let d = try #require(r["ACCC8E000003"])
        #expect(d.connection == "HTTPS" && !d.isLocked)
    }

    @Test func anmeldeStatus() {
        var r = DeviceRegistry()
        let key = r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", needsSetup: false, locked: false, online: true)).key
        #expect(r[key]?.status() == "Nicht angemeldet")
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", authFailed: true, online: true))
        #expect(r[key]?.status() == "Passwort falsch")
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", online: true)) // erneute Suche ändert nichts
        #expect(r[key]?.status() == "Passwort falsch")
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", unlocked: true, online: true))
        #expect(r[key]?.status() == "Angemeldet" && r[key]?.authFailed == false)
    }

    /// Konfigurierter Hostname hat Vorrang vor dem mDNS-Namen älterer Firmware.
    @Test func hostnameVorrang() {
        var r = DeviceRegistry()
        let key = r.update(AxisDevice(serial: "ACCC8E000009", ip: "10.0.0.9", hostname: "axis-accc8e000009", online: true)).key
        r.update(AxisDevice(serial: "ACCC8E000009", ip: "10.0.0.9", hostname: "kamera-09", hostnameSet: true, online: true))
        r.update(AxisDevice(serial: "ACCC8E000009", ip: "10.0.0.9", hostname: "axis-accc8e000009", online: true))
        #expect(r[key]?.hostname == "kamera-09")
    }

    @Test func nurHTTPSStatus() {
        let d = AxisDevice(serial: "ACCC8E000004", ip: "10.0.0.8", https: false, online: true)
        #expect(d.status(httpsOnly: true) == "Kein HTTPS")
        #expect(d.status() == "Nicht angemeldet")
    }

    @Test func hilfsfunktionen() {
        #expect(normMAC("AXIS M3045-V - ac:cc:8e:12:34:56") == "ACCC8E123456")
        #expect(normMAC("kein mac") == "")
        #expect(isAxisOUI("ACCC8E123456") && !isAxisOUI("001122334455"))
        #expect(ipLess("10.0.0.9", "10.0.0.10"))
        #expect(!ipLess("10.0.1.1", "10.0.0.200"))
        #expect(ipv4Value("10.0.0.256") == nil)
    }
}
