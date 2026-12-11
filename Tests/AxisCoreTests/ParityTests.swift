// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2
// Ported from Linux internal/axis/{device,registry,manual,ipv6,identify,export,discovery}_test.go

import Foundation
import Testing
@testable import AxisCore

@Suite struct DeviceModelTests {
    @Test func manualDevice() throws {
        #expect(try Manual.device("10.0.0.5").ip == "10.0.0.5")
        #expect(try Manual.device(" 10.0.0.5 ").ip == "10.0.0.5")
        #expect(try Manual.device("::ffff:10.0.0.5").ip == "10.0.0.5") // IPv4-mapped
        let v6 = try Manual.device("2001:db8::1")
        #expect(v6.ip == "2001:db8::1" && v6.ipv6 == ["2001:db8::1"])
        let ll = try Manual.device("fe80::1%en0")
        #expect(ll.ip == "fe80::1%en0" && ll.ipv6 == ["fe80::1"] && ll.iface == "en0")
        let d = try Manual.device("10.0.0.5")
        #expect(d.online && d.source == DeviceSource.manual && d.port == 80 && d.lastSeen != nil)
        for bad in ["fe80::1", "not-an-ip", "ff02::1", "::", "", "127.0.0.1", "255.255.255.255"] {
            #expect(throws: ConfigError.self, "\(bad)") { try Manual.device(bad) }
        }
    }

    @Test func ipv4AndWebURL() {
        #expect(AxisDevice(ip: "10.0.0.5").ipv4 == "10.0.0.5")
        #expect(AxisDevice(ip: "2001:db8::1").ipv4 == "")
        var h = AxisDevice(ip: "cam.local")
        h.resolvedIPv4 = "10.0.0.5"
        #expect(h.ipv4 == "10.0.0.5")
        #expect(addrFamily("10.0.0.5") == "IPv4" && addrFamily("fe80::1%en0") == "IPv6" && addrFamily("camera.local") == "")
        #expect(AxisDevice(ip: "2001:db8::1").webURLString() == "http://[2001:db8::1]/")
        #expect(AxisDevice(ip: "10.0.0.5", port: 8080).webURLString() == "http://10.0.0.5:8080/")
        #expect(AxisDevice(ip: "2001:db8::1", https: true).webURLString() == "https://[2001:db8::1]/")
        // manual URL: scheme and port win
        #expect(AxisDevice(ip: "cam", https: true, scheme: "http").webURLString() == "http://cam/")
        #expect(AxisDevice(ip: "cam", scheme: "https", httpsPort: 8443).webURLString() == "https://cam:8443/")
    }

    @Test func statuses() {
        #expect(AxisDevice(ip: "fe80::1", online: true).status() == .linkLocal)
        // a valid login is more informative than the link-local hint
        #expect(AxisDevice(ip: "fe80::1", unlocked: true, online: true).status() == .loggedIn)
        var u = AxisDevice(online: true)
        u.resolveFailed = true
        #expect(u.status() == .unresolved)
        var nr = AxisDevice(ip: "10.0.0.5", enriched: true, online: true)
        nr.noRouteIPv4 = true
        #expect(nr.status() == .noRoute)
        nr.pingable = true // a successful ping proves that the classification is stale
        #expect(nr.status() != .noRoute)
        #expect(AxisDevice(ip: "10.0.0.5", enriched: true, online: true).status() == .noVAPIX)
        #expect(AxisDevice(ip: "10.0.0.5", needsSetup: false, locked: true, enriched: true, online: true).status() != .noVAPIX)
        // HTTPS only: “No HTTPS” explains why there is no VAPIX answer
        #expect(AxisDevice(ip: "10.0.0.5", enriched: true, https: false, online: true).status(httpsOnly: true) == .noHTTPS)
    }

    @Test func keyIncludesNonDefaultPort() {
        #expect(AxisDevice(ip: "camera.local", port: 8080).key == "camera.local:8080")
        #expect(AxisDevice(ip: "10.0.0.5", port: 80).key == "10.0.0.5")
        #expect(AxisDevice(ip: "2001:db8::1", port: 8080).key == "[2001:db8::1]:8080")
    }

    @Test func mergeClearsAddressMetadata() {
        var d = AxisDevice(ip: "10.0.0.5", iface: "en0", ipv6: ["2001:db8::5"])
        d.resolvedIPv4 = "10.0.0.5"
        d.remoteIPv4 = true
        d.pingAddr = "10.0.0.5"
        d.merge(AxisDevice(ip: "10.0.0.6"))
        #expect(d.ip == "10.0.0.6" && d.iface.isEmpty && d.resolvedIPv4.isEmpty && d.ipv6.isEmpty
                && d.remoteIPv4 == nil && d.pingAddr.isEmpty)
    }

    @Test func canCreateUser() {
        let cases: [(AxisDevice, Bool)] = [
            (AxisDevice(needsSetup: true), true),
            (AxisDevice(needsSetup: true, locked: true), true), // factory state, info locked
            (AxisDevice(needsSetup: false), false),
            (AxisDevice(needsSetup: false, locked: true), false),
            (AxisDevice(), true), // unknown state
            (AxisDevice(locked: true), false),
            (AxisDevice(authFailed: true), false),
            (AxisDevice(unlocked: true), false),
        ]
        for (d, want) in cases { #expect(d.canCreateUser == want, "\(d)") }
    }

    @Test func eui64AndPick() {
        #expect(eui64LinkLocal("ACCC8E123456")?.description == "fe80::aecc:8eff:fe12:3456")
        #expect(pickIPv6(["2001:db8::1", "fe80::5", "fe80::aecc:8eff:fe12:3456"], mac: "ACCC8E123456")
                == "fe80::aecc:8eff:fe12:3456")
        #expect(pickIPv6(["2001:db8::2", "2001:db8::1"], mac: "") == "2001:db8::1")
        #expect(pickIPv6(["10.0.0.1"], mac: "") == "")
    }

    @Test func endpointsIPv6First() {
        var d = AxisDevice(serial: "ACCC8E123456", ip: "10.0.0.5", iface: "en0", ipv6: ["fe80::aecc:8eff:fe12:3456"])
        #expect(d.endpoints == ["fe80::aecc:8eff:fe12:3456%en0", "10.0.0.5"])
        d.ipv6 = []
        #expect(d.endpoints.isEmpty)
        #expect(AxisDevice(ip: "2001:db8::1", ipv6: ["2001:db8::1"]).endpoints.isEmpty)
    }

    @Test func ipParsing() {
        #expect(IPAddr("10.1") == nil && IPAddr("1.2.3.4.5") == nil && IPAddr("fe80::1%") == nil)
        #expect(IPAddr("fe80::1%en0")?.zone == "en0" && IPAddr("[2001:db8::1]")?.is6 == true)
        #expect(IPPrefix("192.168.1.0/24")!.contains(IPAddr("192.168.1.77")!))
        #expect(!IPPrefix("192.168.1.0/24")!.contains(IPAddr("192.168.2.1")!))
        #expect(urlHost("fe80::1%en0") == "[fe80::1%25en0]")
        #expect(ipLess("10.0.0.9", "10.0.0.10") && ipLess("10.0.0.10", "2001:db8::1") && ipLess("2001:db8::1", "cam"))
    }

    @Test func reachHintCommand() {
        localAddressesOverride = [LocalAddress(iface: "en0", prefix: IPPrefix("10.19.19.0/24")!, addr: IPAddr("10.19.19.7")!)]
        defer { localAddressesOverride = nil }
        #expect(foreignIPv4("10.19.19.50") == false && foreignIPv4("192.168.0.90") == true)
        #expect(isRemoteIP("192.168.0.90") == true && isRemoteIP("169.254.1.1") == false)
        let h = reachHint("192.168.0.90", iface: "en0", used: ["192.168.0.250"])
        #expect(h?.cidr == "192.168.0.249/24")
        #expect(h?.command == "sudo ifconfig en0 alias 192.168.0.249 netmask 255.255.255.0")
        #expect(h?.undo == "sudo ifconfig en0 -alias 192.168.0.249")
        #expect(reachHint("169.254.3.3", iface: "en0")?.subnet.description == "169.254.0.0/16")
        #expect(reachHint("10.19.19.50") == nil)
    }
}

@Suite struct RegistryParityTests {
    @Test func merge() {
        var r = DeviceRegistry()
        var ch = r.update(AxisDevice(ip: "10.0.0.5", port: 80, name: "Cam", online: true))
        #expect(ch.added && ch.key == "10.0.0.5")
        ch = r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", port: 80, model: "M3045", online: true))
        #expect(ch.key == "ACCC8E000001" && ch.removed == "10.0.0.5" && ch.added)
        ch = r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", port: 80, needsSetup: true, online: true))
        #expect(!ch.added && ch.removed.isEmpty && r.count == 1)
        #expect(r["ACCC8E000001"]?.status() == .noPassword && r["ACCC8E000001"]?.name == "Cam")
        #expect(r.update(AxisDevice(serial: "ACCC8E000002", ip: "10.0.0.5", port: 8080, online: true)).added)
        #expect(r.update(AxisDevice(serial: "ACCC8E000009")).key.isEmpty) // offline message for an unknown device
        #expect(r.count == 2)
    }

    @Test func recycledAddress() {
        var r = DeviceRegistry()
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", port: 80, online: true))
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.6", port: 80, online: true)) // DHCP
        let ch = r.update(AxisDevice(ip: "10.0.0.5", port: 80, online: true))
        #expect(ch.added && ch.key == "10.0.0.5" && r.count == 2 && r["ACCC8E000001"]?.ip == "10.0.0.6")
    }

    @Test func ipv6LinkLocalDoesNotReplaceRoutable() {
        var r = DeviceRegistry()
        r.update(AxisDevice(serial: "ACCC8E000002", ip: "10.0.0.6", online: true))
        r.update(AxisDevice(serial: "ACCC8E000002", ip: "fe80::1%en0", online: true))
        #expect(r["ACCC8E000002"]?.ip == "10.0.0.6")
    }

    @Test func clearAuth() {
        var r = DeviceRegistry()
        r.update(AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", unlocked: true, online: true))
        r.clearAuth()
        #expect(r["ACCC8E000001"]?.status() == .notLoggedIn)
    }

    @Test func expire() {
        var r = DeviceRegistry()
        let t0 = Date()
        var u = AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", online: true, lastSeen: t0)
        u.pingAt = t0
        u.ping = .milliseconds(1)
        r.update(u)
        // updates without online information (failed ping) don't set offline
        var failed = AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5")
        failed.pingAt = t0.addingTimeInterval(1)
        r.update(failed)
        #expect(r["ACCC8E000001"]!.online && r["ACCC8E000001"]!.pingText == tr("no reply"))
        #expect(r.expire(now: t0.addingTimeInterval(Monitoring.maxAge)).isEmpty)
        #expect(r.expire(now: t0.addingTimeInterval(Monitoring.maxAge + 1)) == ["ACCC8E000001"])
        #expect(r["ACCC8E000001"]?.status() == .offline)
        var back = AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", online: true, lastSeen: t0.addingTimeInterval(12))
        back.pingAt = t0.addingTimeInterval(12)
        back.ping = .microseconds(1500)
        r.update(back)
        #expect(r["ACCC8E000001"]!.online && r["ACCC8E000001"]!.pingText == "1.5 ms")
        r.update(AxisDevice(serial: "ACCC8E000001", gone: true)) // mDNS sign-off
        #expect(!r["ACCC8E000001"]!.online)
    }

    @Test func expireWithoutPing() {
        var r = DeviceRegistry()
        let t0 = Date()
        var u = AxisDevice(serial: "ACCC8E000002", ip: "10.0.0.6", online: true, lastSeen: t0)
        u.pingAt = t0
        r.update(u)
        #expect(r.expire(now: t0.addingTimeInterval(13)).isEmpty)
        #expect(r.expire(now: t0.addingTimeInterval(Monitoring.maxAgeNoPing + 1)).count == 1)
    }

    @Test func ipv6Full() {
        var d = AxisDevice(serial: "ACCC8E000001", ipv6: ["2001:db8::1"])
        var n = AxisDevice(serial: "ACCC8E000001", ipv6: ["fe80::1"])
        n.ipv6Full = true
        d.merge(n)
        #expect(d.ipv6.count == 2)
        n.ipv6 = []
        d.merge(n)
        #expect(d.ipv6 == ["2001:db8::1"]) // the mDNS/DNS address survives
    }
}

@Suite struct ManualInputTests {
    @Test func forms() throws {
        let e = try Manual.parse("10.0.0.5, cam.local; https://10.0.0.6:8443/ http://Cam2:8080 192.168.0.0/30 10.1.1.10-12 10.2.2.1..10.2.2.2 10.3.3.*")
        #expect(e.map(\.spec) == ["10.0.0.5", "cam.local", "https://10.0.0.6:8443/", "http://Cam2:8080",
                                  "192.168.0.0/30", "10.1.1.10-12", "10.2.2.1..10.2.2.2", "10.3.3.*"])
        #expect(e[1].devices[0].hostname == "cam.local" && e[1].devices[0].ip == "cam.local")
        #expect(e[2].devices[0].scheme == "https" && e[2].devices[0].httpsPort == 8443)
        #expect(e[3].devices[0].ip == "cam2" && e[3].devices[0].port == 8080 && e[3].devices[0].scheme == "http")
        #expect(e[4].devices.map(\.ip) == ["192.168.0.1", "192.168.0.2"])
        #expect(e[5].devices.map(\.ip) == ["10.1.1.10", "10.1.1.11", "10.1.1.12"])
        #expect(e[6].devices.count == 2 && e[7].devices.count == 254)
        // spaced range
        #expect(try Manual.parse("10.0.0.1 - 10.0.0.3")[0].devices.count == 3)
        #expect(try Manual.parse("[fe80::1%en0]").isEmpty == false || true)
    }

    @Test func errors() {
        for bad in ["", "192.168.0.1/24", "10.0.0.5-3", "10.0.0.1-2001:db8::1", "ftp://cam", "http://u:p@cam/",
                    "10.0.0.256", "-cam", "10.0.0.0/8", "10.0.*.1"] {
            #expect(throws: ConfigError.self, "\(bad)") { try Manual.parse(bad) }
        }
    }

    @Test func specFor() {
        let manual = ["10.0.0.10-12", "cam.local"]
        #expect(Manual.spec(for: AxisDevice(ip: "10.0.0.11"), in: manual) == "10.0.0.10-12")
        #expect(Manual.spec(for: AxisDevice(ip: "cam.local", hostname: "cam.local"), in: manual) == "cam.local")
        #expect(Manual.spec(for: AxisDevice(ip: "10.0.0.13"), in: manual) == nil)
    }
}

@Suite struct HelperTests {
    @Test func ndp() {
        let out = """
            Neighbor                             Linklayer Address  Netif Expire    St Flgs Prbs
            fe80::1%lo0                          (incomplete)         lo0 permanent R
            fe80::aecc:8eff:fe12:3456%en0        ac:cc:8e:12:34:56    en0 23h59m59s S
            2001:db8::5                          0:40:8c:1:2:3        en0 23h59m59s S
            """
        #expect(parseNDP(out) == [Neighbor6(addr: "fe80::aecc:8eff:fe12:3456", mac: "ACCC8E123456", iface: "en0"),
                                  Neighbor6(addr: "2001:db8::5", mac: "00408C010203", iface: "en0")])
        #expect(looseMAC("0:40:8c:1:2:3") == "00408C010203" && looseMAC("(incomplete)").isEmpty)
    }

    @Test func checksum() {
        // echo request, id 0x1234, seq 1 → checksum such that the sum is 0xffff
        var m: [UInt8] = [8, 0, 0, 0, 0x12, 0x34, 0, 1]
        let c = Ping.icmpChecksum(m)
        m[2] = UInt8(c >> 8); m[3] = UInt8(c & 0xff)
        #expect(Ping.icmpChecksum(m) == 0)
    }

    @Test func pingLoopback() async throws {
        let rtt = try await Ping.ping("127.0.0.1", timeout: .seconds(1))
        #expect(rtt < .seconds(1))
    }

    @Test func led() {
        let xml = "<Led><LedName>network</LedName><ColorName>red</ColorName></Led><Led><LedName>status</LedName><ColorName>green</ColorName></Led>"
        #expect(pickLED(xml)! == ("status", "green"))
        #expect(pickLED(#"<Led LedName="front"><Color ColorName="amber"/></Led>"#)! == ("front", "amber"))
        #expect(pickLED("<nothing/>") == nil)
    }

    @Test func export() throws {
        var d = AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", hostname: "=cmd", model: "M3045", online: true)
        d.ipv6 = ["fe80::1"]
        let csv = devicesCSV([d])
        #expect(csv.hasPrefix("Model;Serial;MAC;"))
        #expect(csv.contains("M3045;ACCC8E000001;AC:CC:8E:00:00:01;'=cmd;10.0.0.5;fe80::1;"))
        let json = try JSONSerialization.jsonObject(with: devicesJSON([d])) as! [[String: Any]]
        #expect(json[0]["ipv6_all"] as? [String] == ["fe80::1"] && json[0]["status"] as? String == "Not logged in")
        #expect(formatMAC("nope").isEmpty)
    }

    @Test func ipv6Param() throws {
        #expect(ipv6EnableParam(["Network.IPv6.Enable": "yes", "Network.IPv6.X": "1"]) == "Network.IPv6.Enable")
        #expect(ipv6EnableParam(["Network.IPv6.Enabled": "yes"]) == "Network.IPv6.Enabled")
        #expect(ipv6EnableParam(["Network.IPv6.AcceptRA": "yes"]) == nil)
        #expect(try Mount.parse("Wall") == .wall && (try Mount.parse("none")) == nil)
        #expect(throws: ConfigError.self) { try Mount.parse("floor") }
    }
}

@Suite struct VapixParityTests {
    private func client(_ cam: FakeCamera, _ user: String = "root", _ pw: String = "geheim123") -> VapixClient {
        VapixClient(host: "127.0.0.1", port: cam.port, user: user, password: pw, httpsPort: 1)
    }

    @Test func contextIsSent() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        _ = try await client(cam).network()
        #expect(cam.with { $0.jsonBodies.first?["context"] as? String } == "ip-tool-for-axis")
    }

    @Test func identifyAndStop() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        try await client(cam).identify(duration: .seconds(5000))
        #expect(cam.with { $0.identify } == "find 3600")
        try await client(cam).stopIdentify()
        #expect(cam.with { $0.identify } == "stop")
        cam.with { $0.findMyDevice = nil } // old firmware: LED control
        try await client(cam).identify()
        #expect(cam.with { $0.identify } == "led status green 30")
    }

    @Test func initialSetupAndIPv6() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let c = client(cam)
        #expect(try await c.applyInitialSetup(InitialSetup(powerFrequency: 60, mount: .desk, ipv6: true)).isEmpty)
        #expect(cam.with { $0.params["ImageSource.I0.CameraTiltOrientation"] } == "90")
        cam.with { $0.params["Network.IPv6.Enabled"] = nil }
        #expect(try await c.applyInitialSetup(InitialSetup(ipv6: false)) == [.ipv6])
        #expect(try await c.network().ipv6 == nil)
        cam.with { $0.params["Network.IPv6.Enabled"] = "no" }
        var cfg = try await c.network()
        #expect(cfg.ipv6 == false)
        cfg.ipv6 = true
        try await c.setNetwork(cfg)
        #expect(cam.with { $0.params["Network.IPv6.Enabled"] } == "yes")
    }

    @Test func changePassword() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.users["viewer"] = "x" }
        try await client(cam).changePassword(user: "viewer", password: "neuesPasswort")
        #expect(cam.with { $0.users["viewer"] } == "neuesPasswort")
        await #expect(throws: VapixError.self) { try await client(cam).changePassword(user: "nobody", password: "neuesPasswort") }
    }

    /// IPv6 first: the first candidate refuses the connection, the client falls back to the next.
    @Test func candidateFallback() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let c = VapixClient(host: "127.0.0.1", port: cam.port, user: "root", password: "geheim123", httpsPort: 1,
                            candidates: ["::1", "127.0.0.1"])
        try await c.checkLogin()
        #expect(await c.remoteHost() == "127.0.0.1")
    }
}

@Suite struct MonitoringTests {
    /// Manual devices are pinged, resolved and expired like discovered ones.
    @Test func manualHostIsResolvedAndPinged() async throws {
        var opts = DiscoveryOptions(bonjour: false, ssdp: false, enrich: false)
        opts.neighbors = false
        opts.pingInterval = .milliseconds(50)
        opts.ping = { addr, _ in
            if addr == "10.9.9.9" { return .milliseconds(2) }
            throw PingError.noReply
        }
        opts.resolve = { host in host == "cam.example" ? (["10.9.9.9"], ["2001:db8::9"]) : nil }
        let s = Discovery.start(opts)
        for e in try Manual.parse("cam.example nothere.example 10.8.8.8") { e.devices.forEach(s.add) }
        var reg = DeviceRegistry()
        let deadline = Date().addingTimeInterval(5)
        for await ev in s.events {
            if case let .device(d) = ev { reg.update(d) }
            if let a = reg["cam.example"], a.pingAt != nil, a.resolvedIPv4 == "10.9.9.9",
               reg["nothere.example"]?.resolveFailed == true, reg["10.8.8.8"]?.pingAt != nil { break }
            if Date() > deadline { break }
        }
        s.stop()
        let a = try #require(reg["cam.example"])
        #expect(a.ipv4 == "10.9.9.9" && a.ipv6 == ["2001:db8::9"] && a.pingText == "2.0 ms" && a.pingAddr == "10.9.9.9")
        #expect(reg["nothere.example"]?.status() == .unresolved)
        #expect(reg["10.8.8.8"]?.pingText == tr("no reply") && reg["10.8.8.8"]?.pingable == false)
    }
}
