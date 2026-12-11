// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Testing
@testable import AxisCore

/// Counts how often the login closure is called.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func inc() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

@Suite struct CLISupportTests {
    @Test func arguments() throws {
        let a = try Arguments(["10.0.0.5", "-u", "admin", "-y", "-sync=false", "--t=10s"],
                              valueFlags: ["u", "t"], boolFlags: ["y", "sync"])
        #expect(a.positional == ["10.0.0.5"] && a["u"] == "admin" && a["t"] == "10s")
        #expect(a.bool("y") && !a.bool("sync", default: true) && a.bool("all", default: true))
        #expect(try a.single() == "10.0.0.5")

        #expect(throws: UsageError.self) { try Arguments(["-x"]) }
        #expect(throws: UsageError.self) { try Arguments(["-u"], valueFlags: ["u"]) }
        #expect(throws: UsageError.self) { try Arguments(["-y=maybe"], boolFlags: ["y"]) }
        #expect(throws: UsageError.self) { try Arguments(["a", "b"]).single() }
        #expect(throws: UsageError.self) { try Arguments([]).single() }
    }

    @Test func durations() {
        #expect(parseDuration("5") == .seconds(5))
        #expect(parseDuration("10s") == .seconds(10))
        #expect(parseDuration("1.5s") == .milliseconds(1500))
        #expect(parseDuration("500ms") == .milliseconds(500))
        #expect(parseDuration("1m") == .seconds(60))
        #expect(parseDuration("0") == nil && parseDuration("x") == nil && parseDuration("-3") == nil)
    }

    @Test func hostPort() throws {
        #expect(try parseHostPort("10.0.0.5") == ("10.0.0.5", 80))
        #expect(try parseHostPort("10.0.0.5:8080") == ("10.0.0.5", 8080))
        #expect(try parseHostPort("cam.local:81") == ("cam.local", 81))
        #expect(throws: UsageError.self) { try parseHostPort("10.0.0.5:99999") }
        #expect(throws: UsageError.self) { try parseHostPort(":80") }
        #expect(throws: UsageError.self) { try parseHostPort("a:b:c") }
    }

    @Test func tables() {
        #expect(formatTable(["A", "LONG", "C"], [["xx", "", "z"], ["y"]]) == """
            A   LONG  C
            xx        z
            y
            """)
        #expect(formatFields([("Model", "M3045"), ("Serial number", "ACCC8E")]) == """
            Model:          M3045
            Serial number:  ACCC8E
            """)
        let table = deviceTable([AxisDevice(serial: "ACCC8E000001", ip: "10.0.0.5", https: true, online: true)],
                                httpsOnly: false)
        #expect(table.split(separator: "\n").count == 2 && table.contains("HTTPS"))
    }

    @Test func ntpDescription() {
        #expect(describeNTP(NTPConfig(enabled: false)) == tr("off"))
        #expect(describeNTP(NTPConfig(enabled: true, servers: ["a", "b"])) == "a, b")
        let full = describeNTP(NTPConfig(enabled: true, fromDHCP: true, active: ["x"], synced: true))
        #expect(full == tr("via DHCP") + " (" + tr(format: "active: %@", "x") + "), " + tr("synchronized"))
    }

    @Test func errorMessages() {
        #expect(userMessage(for: URLError(.timedOut), host: "10.0.0.9").contains("10.0.0.9"))
        #expect(userMessage(for: VapixError.auth, host: "x") == VapixError.auth.localizedDescription)
    }

    // MARK: deviceInfo against the fake camera

    private func login(_ cam: FakeCamera, _ password: String, _ counter: Counter) -> @Sendable () async throws -> VapixClient {
        { [port = cam.port] in
            counter.inc()
            let c = VapixClient(host: "127.0.0.1", port: port, user: "root", password: password, httpsPort: 1)
            try await c.checkLogin()
            return c
        }
    }

    @Test func infoFactoryStateNeedsNoLogin() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        let n = Counter()
        let f = try await deviceInfo(host: "127.0.0.1", port: cam.port, httpsPort: 1, login: login(cam, "x", n))
        #expect(n.value == 0)
        #expect(f.map(\.1) == ["AXIS M3045-V Network Camera", "ACCC8E112233", "11.11.73", tr("HTTP (unencrypted)"),
                               tr("factory state, no password set yet (ip-tool-for-axis-cli init)")])
    }

    @Test func infoWithLogin() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let n = Counter()
        let f = try await deviceInfo(host: "127.0.0.1", port: cam.port, httpsPort: 1, login: login(cam, "geheim123", n))
        #expect(n.value == 1)
        let d = Dictionary(uniqueKeysWithValues: f)
        #expect(d["IPv4"] == tr(format: "%@/%d (%@), gateway %@", "10.0.0.50", 24, tr("static"), "10.0.0.1"))
        #expect(d[tr("Host name")] == "cam1" && d["DNS"] == "10.0.0.1 (DHCP)")
        #expect(d["NTP"]?.hasPrefix("pool.ntp.org") == true)
    }

    /// Locked device information: one login serves both device info and network.
    @Test func infoLockedDevice() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123"; $0.locked = true }
        let n = Counter()
        let f = try await deviceInfo(host: "127.0.0.1", port: cam.port, httpsPort: 1, login: login(cam, "geheim123", n))
        #expect(n.value == 1 && f.first?.1 == "AXIS M3045-V Network Camera" && f.count == 8)
        await #expect(throws: VapixError.auth) {
            try await deviceInfo(host: "127.0.0.1", port: cam.port, httpsPort: 1, login: login(cam, "wrong", n))
        }
    }
}
