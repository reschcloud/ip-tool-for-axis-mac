// SPDX-License-Identifier: GPL-3.0-or-later
// Portiert aus axis_ip_tool_linux/internal/axis/vapix_test.go

import Foundation
import Testing
@testable import AxisCore

/// Port 1 ist auf localhost geschlossen → HTTPS-Erkennung schlägt fehl, Rückfall auf HTTP.
private let noHTTPS = 1

private func client(_ cam: FakeCamera, _ user: String = "", _ password: String = "",
                    httpsOnly: Bool = false) -> VapixClient {
    VapixClient(host: "127.0.0.1", port: cam.port, user: user, password: password,
                httpsOnly: httpsOnly, httpsPort: noHTTPS)
}

@Suite struct VapixClientTests {
    @Test func ablauf() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }

        let anon = client(cam)
        let info = try await anon.basicInfo()
        #expect(info.serial == "ACCC8E112233" && info.firmware == "11.11.73"
            && info.model == "AXIS M3045-V Network Camera")
        #expect(try await anon.needsInitialUser())
        try await anon.createInitialUser("root", password: "geheim123")
        #expect(try await !anon.needsInitialUser())

        await #expect(throws: VapixError.auth) { try await client(cam, "root", "falsch").checkLogin() }

        let c = client(cam, "root", "geheim123")
        try await c.checkLogin()
        var cfg = try await c.network()
        #expect(!cfg.dhcp && cfg.address == "10.0.0.50" && cfg.prefix == 24 && cfg.gateway == "10.0.0.1"
            && cfg.hostname == "cam1" && cfg.dnsFromDHCP)
        cfg.address = "10.0.0.60"
        try await c.setNetwork(cfg)
        let last = try #require(cam.with { $0.jsonBodies.last })
        #expect(last["method"] as? String == "setIPv4AddressConfiguration")
        let p = try #require(last["params"] as? [String: Any])
        let addrs = try #require(p["staticAddressConfigurations"] as? [[String: Any]])
        #expect(addrs.first?["address"] as? String == "10.0.0.60")

        await #expect(throws: VapixError.api(method: "setTimeZone", message: "Invalid time zone", code: 2002)) {
            try await c.setTime(timeZone: "Mars/Olympus")
        }
        #expect(await !c.isSecure())
    }

    @Test func gesperrteInfosNTPVorschau() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.locked = true }

        await #expect(throws: VapixError.auth) { try await client(cam).basicInfo() }
        let c = client(cam, "root", "geheim123")
        #expect(try await c.basicInfo().firmware == "11.11.73")

        let n = try await c.ntp()
        #expect(n.enabled && !n.fromDHCP && n.servers == ["pool.ntp.org"] && n.synced == true)
        await #expect(throws: ConfigError.self) { try await c.setNTP(NTPConfig(enabled: true)) }
        try await c.setNTP(NTPConfig(enabled: true, servers: ["0.at.pool.ntp.org", "10.0.0.1"]))
        #expect(cam.with { $0.ntp["serversSource"] as? String } == "static")
        #expect(cam.with { ($0.ntp["staticServers"] as? [String])?.count } == 2)
        try await c.setNTP(NTPConfig(enabled: true, fromDHCP: true))
        #expect(cam.with { $0.ntp["serversSource"] as? String } == "DHCP")

        let img = try await c.snapshot(width: 640)
        #expect(isJPEG(img))
        await #expect(throws: VapixError.auth) { try await client(cam, "root", "falsch").snapshot(width: 640) }
    }

    /// Digest mit SHA-256 (neuere AXIS OS bieten es an).
    @Test func digestSHA256() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.sha256 = true }
        try await client(cam, "root", "geheim123").checkLogin()
        await #expect(throws: VapixError.auth) { try await client(cam, "root", "falsch").checkLogin() }
    }

    /// Nach der ersten Aufforderung wird die Anmeldung gleich mitgeschickt (nc zählt hoch).
    @Test func challengeWirdWiederverwendet() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let c = client(cam, "root", "geheim123")
        _ = try await c.network()
        let before = cam.with { $0.calls.count }
        _ = try await c.network()
        #expect(cam.with { $0.calls.count } - before == 1)
    }

    /// HTTPS wird bevorzugt; der HTTP-Port zeigt ins Leere, es darf nur HTTPS verwendet werden.
    @available(macOS 15, *) // Testzertifikat nur im Speicher importierbar ab macOS 15
    @Test func httpsBevorzugt() async throws {
        let cam = try await FakeCamera.start(tls: true)
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let c = VapixClient(host: "127.0.0.1", port: noHTTPS, user: "root", password: "geheim123",
                            httpsPort: cam.port)
        #expect(try await c.basicInfo().firmware == "11.11.73")
        try await c.checkLogin() // Digest auch über HTTPS
        #expect(await c.isSecure())
        #expect(AxisDevice(ip: "127.0.0.1", https: true).webURL()?.scheme == "https")
    }

    @Test func nurHTTPS() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        _ = try await client(cam).basicInfo() // Rückfall auf HTTP
        await #expect(throws: VapixError.noHTTPS) { try await client(cam, httpsOnly: true).basicInfo() }
    }

    /// Werkszustand bei AXIS OS 11 (systemready) und alter Firmware (pwdgrp-Heuristik).
    @Test(arguments: [false, true]) func werkszustand(legacy: Bool) async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.legacy = legacy }
        let anon = client(cam)
        #expect(try await anon.needsInitialUser())
        await #expect(throws: VapixError.noUser) { try await client(cam, "root", "egal1234").checkLogin() }
        try await anon.createInitialUser("admin", password: "geheim123")
        #expect(try await !anon.needsInitialUser())
        await #expect(throws: VapixError.hasUser) { try await anon.createInitialUser("admin2", password: "geheim123") }
        await #expect(throws: VapixError.auth) { try await client(cam, "admin", "falsch").checkLogin() }
        try await client(cam, "admin", "geheim123").checkLogin()
    }

    @Test func werksreset() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        let anon = client(cam)
        try await anon.createInitialUser("root", password: "geheim123")
        await #expect(throws: VapixError.auth) {
            try await client(cam, "root", "falsch").factoryReset(keepNetwork: true)
        }
        try await client(cam, "root", "geheim123").factoryReset(keepNetwork: true)
        #expect(try await anon.needsInitialUser())
    }

    /// AXIS OS 9: Hostname über network_settings.cgi ohne Wirkung → Rückfall auf param.cgi.
    @Test func hostnameRueckfall() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.ignoreJSONHostname = true }
        let c = client(cam, "root", "geheim123")
        var cfg = try await c.network()
        cfg.hostname = "kamera-09"
        try await c.setNetwork(cfg)
        #expect(cam.with { $0.hostname } == "kamera-09")
    }
}

@Suite struct NetzwerkKonfigurationTests {
    @Test func pruefen() {
        let bad = [
            NetworkConfig(dhcp: false, address: "10.0.0.300", prefix: 24, hostnameFromDHCP: true),
            NetworkConfig(dhcp: false, address: "10.0.0.5", prefix: 24, gateway: "10.0.1.1", hostnameFromDHCP: true),
            NetworkConfig(dhcp: true, hostnameFromDHCP: false),
        ]
        for c in bad {
            #expect(throws: ConfigError.self) { try c.validate() }
        }
        let ok = NetworkConfig(dhcp: false, address: "10.0.0.5", prefix: 24, gateway: "10.0.0.1", hostnameFromDHCP: true)
        #expect(throws: Never.self) { try ok.validate() }
    }

    @Test func masken() throws {
        for (input, want) in ["24": 24, "/16": 16, "255.255.255.0": 24, "255.255.0.0": 16, "255.255.255.255": 32] {
            #expect(try parsePrefix(input) == want, "\(input)")
        }
        #expect(throws: ConfigError.self) { try parsePrefix("255.0.255.0") }
        #expect(prefixToMask(20) == "255.255.240.0")
        #expect(prefixToMask(32) == "255.255.255.255")
        #expect(prefixToMask(0) == "0.0.0.0")
    }

    @Test func paramListe() {
        let p = parseParamList("root.Brand.Brand=AXIS\nroot.Network.HostName=cam=1\n\n")
        #expect(p == ["Brand.Brand": "AXIS", "Network.HostName": "cam=1"])
        #expect(formEncode([("pwd", "a b+c&d"), ("x", "ä")]) == "pwd=a%20b%2Bc%26d&x=%C3%A4")
    }
}
