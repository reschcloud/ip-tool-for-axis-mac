// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2
// Ported from Linux internal/axis/vapix_test.go

import Foundation
import Testing
@testable import AxisCore

/// Port 1 is closed on localhost → HTTPS detection fails, fallback to HTTP.
private let noHTTPS = 1

private func client(_ cam: FakeCamera, _ user: String = "", _ password: String = "",
                    httpsOnly: Bool = false) -> VapixClient {
    VapixClient(host: "127.0.0.1", port: cam.port, user: user, password: password,
                httpsOnly: httpsOnly, httpsPort: noHTTPS)
}

@Suite struct VapixClientTests {
    @Test func workflow() async throws {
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

    @Test func lockedInfoNTPSnapshot() async throws {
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

    /// Digest with SHA-256 (offered by newer AXIS OS).
    @Test func digestSHA256() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.sha256 = true }
        try await client(cam, "root", "geheim123").checkLogin()
        await #expect(throws: VapixError.auth) { try await client(cam, "root", "falsch").checkLogin() }
    }

    /// After the first challenge the login is sent right away (nc counts up).
    @Test func challengeIsReused() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let c = client(cam, "root", "geheim123")
        _ = try await c.ntp()
        let before = cam.with { $0.calls.count }
        _ = try await c.ntp()
        #expect(cam.with { $0.calls.count } - before == 1)
    }

    /// HTTPS is preferred; the HTTP port leads nowhere, so only HTTPS may be used.
    @available(macOS 15, *) // in-memory import of the test certificate needs macOS 15
    @Test func httpsPreferred() async throws {
        let cam = try await FakeCamera.start(tls: true)
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let c = VapixClient(host: "127.0.0.1", port: noHTTPS, user: "root", password: "geheim123",
                            httpsPort: cam.port)
        #expect(try await c.basicInfo().firmware == "11.11.73")
        try await c.checkLogin() // digest over HTTPS as well
        #expect(await c.isSecure())
        #expect(AxisDevice(ip: "127.0.0.1", https: true).webURL()?.scheme == "https")
    }

    @Test func httpsOnly() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        _ = try await client(cam).basicInfo() // fallback to HTTP
        await #expect(throws: VapixError.noHTTPS) { try await client(cam, httpsOnly: true).basicInfo() }
    }

    /// Factory state on AXIS OS 11 (systemready) and old firmware (pwdgrp heuristic).
    @Test(arguments: [false, true]) func factoryState(legacy: Bool) async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.legacy = legacy }
        let anon = client(cam)
        #expect(try await anon.needsInitialUser())
        await #expect(throws: VapixError.noUser) { try await client(cam, "root", "egal1234").checkLogin() }
        try await anon.createInitialUser("admin", password: "geheim123")
        if legacy {
            // Old firmware: once a user exists the heuristic only sees a 401 – that is not
            // proof of a configured device (AXIS OS 11 answers 401 in factory state too)
            await #expect(throws: VapixError.setupUnknown) { try await anon.needsInitialUser() }
        } else {
            #expect(try await !anon.needsInitialUser())
        }
        await #expect(throws: VapixError.hasUser) { try await anon.createInitialUser("admin2", password: "geheim123") }
        await #expect(throws: VapixError.auth) { try await client(cam, "admin", "falsch").checkLogin() }
        try await client(cam, "admin", "geheim123").checkLogin()
    }

    @Test func factoryReset() async throws {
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

    /// AXIS OS 9: host name via network_settings.cgi has no effect → fallback to param.cgi.
    @Test func hostnameFallback() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.ignoreJSONHostname = true }
        let c = client(cam, "root", "geheim123")
        var cfg = try await c.network()
        cfg.hostname = "camera-09"
        try await c.setNetwork(cfg)
        #expect(cam.with { $0.hostname } == "camera-09")
    }
}

@Suite struct NetworkConfigTests {
    @Test func validation() {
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

    @Test func masks() throws {
        for (input, want) in ["24": 24, "/16": 16, "255.255.255.0": 24, "255.255.0.0": 16, "255.255.255.255": 32] {
            #expect(try parsePrefix(input) == want, "\(input)")
        }
        #expect(throws: ConfigError.self) { try parsePrefix("255.0.255.0") }
        #expect(prefixToMask(20) == "255.255.240.0")
        #expect(prefixToMask(32) == "255.255.255.255")
        #expect(prefixToMask(0) == "0.0.0.0")
    }

    @Test func paramList() {
        let p = parseParamList("root.Brand.Brand=AXIS\nroot.Network.HostName=cam=1\n\n")
        #expect(p == ["Brand.Brand": "AXIS", "Network.HostName": "cam=1"])
        #expect(formEncode([("pwd", "a b+c&d"), ("x", "ä")]) == "pwd=a%20b%2Bc%26d&x=%C3%A4")
    }
}
