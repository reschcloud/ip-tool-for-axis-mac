// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2
// Ported from Linux internal/axis/registry_test.go

import Testing
@testable import AxisCore

@Suite struct DeviceRegistryTests {
    @Test func merging() throws {
        var r = DeviceRegistry()
        // SSDP first, no serial number yet
        var ch = r.update(AxisDevice(ip: "10.0.0.5", port: 80, name: "Cam", online: true))
        #expect(ch.added && ch.key == "10.0.0.5")
        // Enrichment provides the serial number -> re-key
        ch = r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", port: 80, model: "M3045", online: true))
        #expect(ch.key == "ACCC8E000001" && ch.removed == "10.0.0.5" && ch.added)
        // mDNS with the same serial number -> same device
        ch = r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", port: 80, needsSetup: true, online: true))
        #expect(!ch.added && ch.removed.isEmpty && r.count == 1)
        let d = try #require(r["ACCC8E000001"])
        #expect(d.name == "Cam" && d.model == "M3045" && d.status() == .noPassword)
        // Second device, same IP, different port
        #expect(r.update(AxisDevice(serial: "ACCC8E000002", ip: "10.0.0.5", port: 8080, online: true)).added)
        // Offline message for an unknown device is ignored
        #expect(r.update(AxisDevice(serial: "ACCC8E000009", online: false)).key.isEmpty)
        #expect(r.count == 2)
    }

    @Test func linkLocalDoesNotReplaceRoutableAddress() {
        var r = DeviceRegistry()
        r.update(AxisDevice(serial: "ACCC8EBD0790", ip: "100.64.19.186", port: 80, online: true))
        r.update(AxisDevice(serial: "ACCC8EBD0790", ip: "169.254.12.34", port: 80, online: true))
        #expect(r["ACCC8EBD0790"]?.ip == "100.64.19.186")
        // The other way round: first only link-local known, then the real address
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "169.254.1.1", online: true))
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", online: true))
        #expect(r["ACCC8E000001"]?.ip == "10.0.0.5")
    }

    @Test func lockedStatus() {
        var r = DeviceRegistry()
        r.update(AxisDevice(serial: "ACCC8E000002", ip: "10.0.0.6", locked: true, online: true))
        #expect(r["ACCC8E000002"]?.status() == .notLoggedIn)
        r.update(AxisDevice(serial: "ACCC8E000002", unlocked: true, online: true))
        r.update(AxisDevice(serial: "ACCC8E000002", ip: "10.0.0.6", locked: true, online: true)) // enriched again
        #expect(r["ACCC8E000002"]?.status() == .loggedIn)
    }

    @Test func stateOfLinkLocalAddressIgnored() throws {
        var r = DeviceRegistry()
        r.update(AxisDevice(serial: "ACCC8E000003", ip: "10.0.0.7", https: true, online: true))
        r.update(AxisDevice(serial: "ACCC8E000003", ip: "169.254.3.3", locked: true, https: false, online: true))
        let d = try #require(r["ACCC8E000003"])
        #expect(d.connection == "HTTPS" && !d.isLocked)
    }

    @Test func loginStatus() {
        var r = DeviceRegistry()
        let key = r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", needsSetup: false, locked: false, online: true)).key
        #expect(r[key]?.status() == .notLoggedIn)
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", authFailed: true, online: true))
        #expect(r[key]?.status() == .wrongPassword)
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", online: true)) // a new search changes nothing
        #expect(r[key]?.status() == .wrongPassword)
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", unlocked: true, online: true))
        #expect(r[key]?.status() == .loggedIn && r[key]?.authFailed == false)
    }

    /// The configured host name takes precedence over the mDNS name of older firmware.
    @Test func hostnamePrecedence() {
        var r = DeviceRegistry()
        let key = r.update(AxisDevice(serial: "ACCC8E000009", ip: "10.0.0.9", hostname: "axis-accc8e000009", online: true)).key
        r.update(AxisDevice(serial: "ACCC8E000009", ip: "10.0.0.9", hostname: "camera-09", hostnameSet: true, online: true))
        r.update(AxisDevice(serial: "ACCC8E000009", ip: "10.0.0.9", hostname: "axis-accc8e000009", online: true))
        #expect(r[key]?.hostname == "camera-09")
    }

    @Test func httpsOnlyStatus() {
        let d = AxisDevice(serial: "ACCC8E000004", ip: "10.0.0.8", https: false, online: true)
        #expect(d.status(httpsOnly: true) == .noHTTPS)
        #expect(d.status() == .notLoggedIn)
        #expect(AxisDevice(ip: "169.254.1.1", online: true).status() == .linkLocal)
        #expect(AxisDevice(ip: "10.0.0.1").status() == .offline)
    }

    @Test func helpers() {
        #expect(normMAC("AXIS M3045-V - ac:cc:8e:12:34:56") == "ACCC8E123456")
        #expect(normMAC("no mac") == "")
        #expect(isAxisOUI("ACCC8E123456") && !isAxisOUI("001122334455"))
        #expect(ipLess("10.0.0.9", "10.0.0.10"))
        #expect(!ipLess("10.0.1.1", "10.0.0.200"))
        #expect(ipv4Value("10.0.0.256") == nil)
    }
}
