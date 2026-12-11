// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Testing
@testable import AxisCore

/// Device list model without discovery; devices are fed in with `apply`.
@MainActor private func makeList() -> DeviceList {
    var opts = DiscoveryOptions(bonjour: false, ssdp: false)
    opts.httpsPort = 1
    opts.monitor = false
    opts.neighbors = false
    return DeviceList(options: opts, preferences: testPreferences())
}

/// A camera as discovery reports it after enrichment.
private func found(_ serial: String, _ cam: FakeCamera, locked: Bool = true, needsSetup: Bool = false) -> AxisDevice {
    AxisDevice(serial: serial, ip: "127.0.0.1", port: cam.port, name: "Cam \(serial.suffix(2))",
               needsSetup: needsSetup, locked: locked, enriched: true, online: true, source: "mDNS")
}

@MainActor @Suite struct DeviceListTests {
    @Test func loginWrongThenRightAndForAll() async throws {
        let cam1 = try await FakeCamera.start()
        let cam2 = try await FakeCamera.start()
        defer { cam1.stop(); cam2.stop() }
        for cam in [cam1, cam2] { cam.with { $0.users["root"] = "geheim123"; $0.locked = true } }
        let list = makeList()
        list.apply(found("ACCC8E0000A1", cam1))
        list.apply(found("ACCC8E0000A2", cam2))
        let a = try #require(list.registry["ACCC8E0000A1"])
        #expect(list.status(a) == .notLoggedIn && list.canClickStatus(a) && !list.isBusy(a))

        list.statusClicked(a.key)
        var req = try #require(list.loginRequest)
        #expect(req.user == "root" && req.otherCandidates == 1 && req.error == nil)

        // Wrong password: the dialog comes back with the error, the status shows it
        await list.submitLogin(req, password: "wrong")
        req = try #require(list.loginRequest)
        #expect(req.error == VapixError.auth.localizedDescription)
        #expect(list.registry[a.key].map(list.status) == .wrongPassword)

        // Right password, also for all others
        req.forAll = true
        await list.submitLogin(req, password: "geheim123")
        #expect(list.loginRequest == nil && list.checkingLogin.isEmpty)
        for key in ["ACCC8E0000A1", "ACCC8E0000A2"] {
            let d = try #require(list.registry[key])
            #expect(list.status(d) == .loggedIn && d.firmware == "11.11.73" && d.hostname == "cam1" && d.hostnameSet)
        }
        #expect(list.notice?.text == tr(format: "Credentials valid on all %d other devices", 1))
    }

    @Test func forAllReportsPartialSuccess() async throws {
        let cam1 = try await FakeCamera.start()
        let cam2 = try await FakeCamera.start()
        defer { cam1.stop(); cam2.stop() }
        cam1.with { $0.users["root"] = "geheim123" }
        cam2.with { $0.users["root"] = "other-password" }
        let list = makeList()
        list.apply(found("ACCC8E0000B1", cam1))
        list.apply(found("ACCC8E0000B2", cam2))
        list.requestLogin("ACCC8E0000B1")
        var req = try #require(list.loginRequest)
        req.forAll = true
        await list.submitLogin(req, password: "geheim123")
        #expect(list.registry["ACCC8E0000B1"].map(list.status) == .loggedIn)
        // The other device keeps its status (other credentials are not an error there)
        #expect(list.registry["ACCC8E0000B2"].map(list.status) == .notLoggedIn)
        #expect(list.notice?.text == tr("Credentials not valid on any other device"))
    }

    @Test func factoryStateCannotLogIn() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        let list = makeList()
        list.apply(found("ACCC8E0000C1", cam, locked: false, needsSetup: true))
        let d = try #require(list.registry["ACCC8E0000C1"])
        #expect(list.status(d) == .noPassword && list.canClickStatus(d))
        list.statusClicked(d.key) // opens the initial password dialog instead
        #expect(list.loginRequest == nil && list.passwordRequest?.key == d.key)
        // Not offered as a candidate for “use for all” either
        list.apply(found("ACCC8E0000C2", cam))
        #expect(list.loginCandidates(except: "ACCC8E0000C2").isEmpty)
    }

    /// The list thought the device was set up, but it has no user (yet/again): factory state.
    @Test func loginFindsFactoryState() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        let list = makeList()
        list.apply(found("ACCC8E0000D1", cam, locked: false))
        list.requestLogin("ACCC8E0000D1")
        let req = try #require(list.loginRequest)
        await list.submitLogin(req, password: "whatever")
        #expect(list.loginRequest == nil)
        #expect(list.registry["ACCC8E0000D1"]?.needsSetup == true)
        #expect(list.registry["ACCC8E0000D1"].map(list.status) == .noPassword)
    }

    /// SSDP find without serial, then enrichment provides it: selection follows the new key.
    @Test func rekeyKeepsSelection() {
        let list = makeList()
        list.apply(AxisDevice(ip: "10.0.0.5", port: 80, online: true, source: "SSDP"))
        list.selection = ["10.0.0.5"]
        list.apply(AxisDevice(serial: "ACCC8E0000E1", ip: "10.0.0.5", port: 80, online: true))
        #expect(list.selection == ["ACCC8E0000E1"] && list.devices.count == 1)
    }

    @Test func busyUntilEnriched() {
        let list = makeList()
        list.apply(AxisDevice(serial: "ACCC8E0000F1", ip: "10.0.0.6", online: true))
        let d = list.registry["ACCC8E0000F1"]!
        #expect(list.isBusy(d) && !list.canClickStatus(d))
        list.apply(AxisDevice(serial: "ACCC8E0000F1", ip: "10.0.0.6", locked: true, enriched: true, online: true))
        #expect(!list.isBusy(list.registry["ACCC8E0000F1"]!))
    }

    @Test func rescanClears() {
        let list = makeList()
        list.apply(AxisDevice(serial: "ACCC8E0000F2", ip: "10.0.0.7", online: true))
        list.selection = ["ACCC8E0000F2"]
        list.rescan()
        #expect(list.devices.isEmpty && list.selection.isEmpty && list.running)
        list.stop()
        #expect(!list.running)
    }

    @Test func statusOrder() {
        #expect(DeviceStatus.offline < DeviceStatus.notLoggedIn)
        #expect(AxisDevice(ip: "10.0.0.9").ipSortKey < AxisDevice(ip: "10.0.0.10").ipSortKey)
        #expect(AxisDevice(ip: "10.0.0.10").ipSortKey < AxisDevice(ip: "2001:db8::1").ipSortKey)
        #expect(AxisDevice(ip: "2001:db8::1").ipSortKey < AxisDevice(ip: "camera.local").ipSortKey)
    }

    /// A device known only by address gets its serial number from the login: the check must
    /// end (no endless “Checking login …”) and the credentials belong to the new key.
    @Test func loginRekeysDevice() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.locked = true }
        let list = makeList()
        list.apply(AxisDevice(ip: "127.0.0.1", port: cam.port, locked: true, enriched: true, online: true, source: "Manual"))
        let old = try #require(list.devices.first).key
        list.requestLogin(old)
        await list.submitLogin(try #require(list.loginRequest), password: "geheim123")
        let d = try #require(list.registry["ACCC8E112233"])
        #expect(list.registry[old] == nil && list.status(d) == .loggedIn)
        #expect(list.checkingLogin.isEmpty && !list.isBusy(d))
        #expect(list.credentials["ACCC8E112233"]?.password == "geheim123")
    }

    /// With DHCP the active DNS servers are shown, not stale static entries.
    @Test func dnsFromDHCPShowsActiveServers() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let c = VapixClient(host: "127.0.0.1", port: cam.port, user: "root", password: "geheim123", httpsPort: 1)
        let n = try await c.network()
        #expect(n.dnsFromDHCP && n.dns == ["10.0.0.1"])
    }
}
