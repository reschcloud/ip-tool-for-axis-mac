// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Testing
@testable import AxisCore

@MainActor private func makeList() -> DeviceList {
    var opts = DiscoveryOptions(bonjour: false, ssdp: false)
    opts.httpsPort = 1
    opts.monitor = false
    opts.neighbors = false
    return DeviceList(options: opts, preferences: testPreferences())
}

private func found(_ serial: String, _ cam: FakeCamera, needsSetup: Bool = false) -> AxisDevice {
    AxisDevice(serial: serial, ip: "127.0.0.1", port: cam.port, name: "Cam", needsSetup: needsSetup,
               locked: false, enriched: true, https: false, online: true)
}

/// Waits until `condition` holds (for state changed by background tasks).
@MainActor private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<100 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// Logs in via the dialog the model opened and returns once the follow-up action ran.
@MainActor private func logIn(_ list: DeviceList, _ password: String) async throws {
    let req = try #require(list.loginRequest)
    await list.submitLogin(req, password: password)
}

@MainActor @Suite struct DeviceActionsTests {
    @Test func initialPassword() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        let list = makeList()
        list.apply(found("ACCC8E0001A1", cam, needsSetup: true))
        list.statusClicked("ACCC8E0001A1")
        let req = try #require(list.passwordRequest)
        #expect(req.unencrypted && req.setup == InitialSetup(powerFrequency: 50, mount: .ceiling, ipv6: true))

        await #expect(throws: ConfigError.self) {
            try await list.setInitialPassword(req, user: "root", password: "geheim123", repeated: "geheim124", setup: req.setup)
        }
        await #expect(throws: ConfigError.self) {
            try await list.setInitialPassword(req, user: "root", password: "kurz", repeated: "kurz", setup: req.setup)
        }
        try await list.setInitialPassword(req, user: "admin", password: "geheim123", repeated: "geheim123",
                                          setup: InitialSetup(powerFrequency: 50, mount: .ceiling, ipv6: false))
        #expect(list.passwordRequest == nil && cam.with { $0.users["admin"] } == "geheim123")
        // Commissioning: power line frequency, mounting position, IPv6
        #expect(cam.with { $0.params["ImageSource.I0.CaptureFrequency"] } == "50Hz")
        #expect(cam.with { $0.params["ImageSource.I0.CameraTiltOrientation"] } == "-90")
        #expect(cam.with { $0.params["Network.IPv6.Enabled"] } == "no")
        #expect(cam.with { $0.params["System.CaptureFrequencySet"] } == "yes")
        #expect(list.prefs.setup.ipv6 == false) // the choice is remembered
        // The new credentials unlock the device right away
        #expect(await eventually { list.registry["ACCC8E0001A1"].map(list.status) == .loggedIn })
        #expect(await eventually { list.registry["ACCC8E0001A1"]?.firmware == "11.11.73" })

        // Logged in now: the password action changes the password
        list.passwordAction("ACCC8E0001A1")
        let change = try #require(list.changePasswordRequest)
        #expect(change.user == "admin" && list.passwordRequest == nil)
        try await list.changePassword(change, user: "admin", password: "neuesPasswort", repeated: "neuesPasswort")
        #expect(cam.with { $0.users["admin"] } == "neuesPasswort" && list.credentials["ACCC8E0001A1"]?.password == "neuesPasswort")
    }

    @Test func networkAsksForLoginFirst() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let list = makeList()
        list.apply(found("ACCC8E0001B1", cam))

        await list.open(.network, "ACCC8E0001B1")
        #expect(list.loginRequest?.then == .network && list.networkRequest == nil)
        // Wrong password: the dialog comes back, still followed by the network dialog
        try await logIn(list, "wrong")
        #expect(list.loginRequest?.then == .network && list.loginRequest?.error != nil)
        try await logIn(list, "geheim123")
        let req = try #require(list.networkRequest)
        #expect(req.config.address == "10.0.0.50" && req.config.prefix == 24 && req.title == "Cam")

        var cfg = req.config
        cfg.hostname = "bad_name"
        await #expect(throws: ConfigError.self) { try await list.applyNetwork(req, cfg) }
        cfg.hostname = "Camera-07"
        try await list.applyNetwork(req, cfg)
        #expect(list.networkRequest == nil && cam.with { $0.hostname } == "Camera-07")
        #expect(list.registry["ACCC8E0001B1"]?.hostname == "camera-07")
        #expect(list.notice?.text == tr("Network settings saved"))
    }

    @Test func newAddressIsAnnounced() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let list = makeList()
        list.apply(found("ACCC8E0001C1", cam))
        await list.open(.network, "ACCC8E0001C1")
        try await logIn(list, "geheim123")
        let req = try #require(list.networkRequest)
        var cfg = req.config
        cfg.address = "10.0.0.61"
        try await list.applyNetwork(req, cfg)
        #expect(list.notice?.text == tr(format: "New address %@ set – the list will be refreshed", "10.0.0.61"))
        let last = try #require(cam.with { $0.jsonBodies.last })
        #expect(last["method"] as? String == "setIPv4AddressConfiguration")
    }

    @Test func dateAndTime() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let list = makeList()
        list.apply(found("ACCC8E0001D1", cam))
        await list.open(.dateTime, "ACCC8E0001D1")
        try await logIn(list, "geheim123")
        var req = try #require(list.timeRequest)
        #expect(req.ntp.enabled && req.ntp.servers == ["pool.ntp.org"] && req.ntpError == nil)
        #expect(req.timeZone == TimeZone.current.identifier)

        // Unknown time zone: the device's error reaches the dialog
        await #expect(throws: DialogError.self) {
            try await list.applyTime(req, timeZone: "Mars/Olympus", ntp: req.ntp, syncNow: false)
        }
        // NTP on: the Mac's clock is not set even if asked
        try await list.applyTime(req, timeZone: "Europe/Vienna", ntp: req.ntp, syncNow: true)
        #expect(cam.with { $0.timeZone } == "Europe/Vienna" && !cam.with { $0.dateTimeSet })
        #expect(list.timeRequest == nil && list.notice?.text == tr("Date & time saved"))

        // NTP off: now the clock is taken from the Mac
        await list.open(.dateTime, "ACCC8E0001D1") // credentials are known now – no login dialog
        req = try #require(list.timeRequest)
        var ntp = req.ntp
        ntp.enabled = false
        try await list.applyTime(req, timeZone: "Europe/Vienna", ntp: ntp, syncNow: true)
        #expect(cam.with { $0.dateTimeSet } && cam.with { $0.ntp["enabled"] as? Bool } == false)
    }

    @Test func factoryStateGoesToPassword() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        let list = makeList()
        list.apply(found("ACCC8E0001E1", cam, needsSetup: true))
        await list.open(.network, "ACCC8E0001E1")
        #expect(list.networkRequest == nil && list.loginRequest == nil && list.passwordRequest != nil)
    }

    // MARK: - Validation and CLI helpers

    @Test func hostnames() {
        for ok in ["cam1", "Camera-07", "cam.example.com", "a", String(repeating: "a", count: 63)] {
            #expect(isValidHostname(ok), "\(ok)")
        }
        for bad in ["", "-cam", "cam-", "cam_1", "käse", "a..b", String(repeating: "a", count: 64), "cam 1"] {
            #expect(!isValidHostname(bad), "\(bad)")
        }
    }

    @Test func networkArguments() throws {
        let cur = NetworkConfig(dhcp: true, address: "10.0.0.50", prefix: 24, gateway: "10.0.0.1",
                                hostname: "cam1", dns: ["10.0.0.1"])
        var a = try Arguments(["-ip", "192.168.1.20/16", "-gw", "192.168.1.1", "-hostname", "dhcp", "-dns", "1.1.1.1, 8.8.8.8"],
                              valueFlags: ["ip", "gw", "hostname", "dns"], boolFlags: ["dhcp"])
        var n = try applyNetworkArguments(a, to: cur)
        #expect(!n.dhcp && n.address == "192.168.1.20" && n.prefix == 16 && n.gateway == "192.168.1.1")
        #expect(n.hostnameFromDHCP && n.hostname == "cam1" && !n.dnsFromDHCP && n.dns == ["1.1.1.1", "8.8.8.8"])

        a = try Arguments(["-ip", "10.0.0.60"], valueFlags: ["ip"])
        n = try applyNetworkArguments(a, to: cur)
        #expect(n.address == "10.0.0.60" && n.prefix == 24 && n.gateway == "10.0.0.1") // prefix/gateway kept

        a = try Arguments(["-dhcp", "-hostname", "cam-2", "-dns", "dhcp"], valueFlags: ["hostname", "dns"], boolFlags: ["dhcp"])
        n = try applyNetworkArguments(a, to: NetworkConfig(dhcp: false, address: "10.0.0.5"))
        #expect(n.dhcp && n.hostname == "cam-2" && !n.hostnameFromDHCP && n.dnsFromDHCP)

        a = try Arguments(["-ip", "10.0.0.5/255.0.255.0"], valueFlags: ["ip"])
        #expect(throws: ConfigError.self) { try applyNetworkArguments(a, to: cur) }
    }

    @Test func ntpArgument() {
        let old = NTPConfig(enabled: true, fromDHCP: false, servers: ["a"], legacy: true)
        #expect(ntpFromArgument("dhcp", old: nil) == NTPConfig(enabled: true, fromDHCP: true))
        #expect(ntpFromArgument("x, y", old: nil).servers == ["x", "y"])
        let off = ntpFromArgument("off", old: old)
        #expect(!off.enabled && off.servers == ["a"] && off.legacy)
    }

    @Test func passwordRules() {
        #expect(throws: ConfigError.self) { try validateInitialPassword(user: " ", password: "geheim123", repeated: "geheim123") }
        #expect(throws: ConfigError.self) { try validateInitialPassword(user: "root", password: "a", repeated: "a") }
        #expect(throws: ConfigError.self) { try validateInitialPassword(user: "root", password: "geheim123", repeated: "x") }
        #expect(throws: Never.self) { try validateInitialPassword(user: "root", password: "geheim123", repeated: "geheim123") }
    }

    /// Click on an address in the table: the web interface via that address; a link-local IPv6
    /// URL keeps its zone and goes to the clipboard.
    @Test func openWebViaAddress() throws {
        let list = makeList()
        var opened: [String] = [], copied: [String] = []
        list.urlOpener = { opened.append($0.absoluteString) }
        list.clipboardWriter = { copied.append($0) }
        list.apply(AxisDevice(serial: "ACCC8E000001", ip: "192.168.1.20", hostname: "axis-accc8e000001",
                              enriched: true, https: true, online: true, iface: "en0",
                              ipv6: ["fe80::2c4:ccff:fe00:1"]))
        list.openWeb("ACCC8E000001", via: .hostname)
        list.openWeb("ACCC8E000001", via: .ipv4)
        #expect(opened == ["https://axis-accc8e000001.local:1/", "https://192.168.1.20:1/"])
        list.openWeb("ACCC8E000001", via: .ipv6)
        #expect(opened.count == 2 && copied == ["https://[fe80::2c4:ccff:fe00:1%25en0]:1/"])
        #expect(list.notice?.text.contains("%25en0") == true)

        list.apply(AxisDevice(serial: "ACCC8E000002", ip: "2001:db8::5", port: 8080, enriched: true,
                              online: true, ipv6: ["2001:db8::5"]))
        list.openWeb("ACCC8E000002", via: .ipv6)
        list.openWeb("ACCC8E000002", via: .hostname) // no host name: nothing happens
        #expect(opened.last == "http://[2001:db8::5]:8080/" && opened.count == 3)
    }
}
