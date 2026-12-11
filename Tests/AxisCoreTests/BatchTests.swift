// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2
// Ported from Linux internal/axis/batch_test.go

import Foundation
import Testing
@testable import AxisCore

private func dev(_ serial: String, _ ip: String) -> AxisDevice { AxisDevice(serial: serial, ip: ip, online: true) }

@Suite struct BatchTests {
    @Test func planIPs() throws {
        let devs = [dev("ACCC8E000003", "169.254.1.3"), dev("ACCC8E000001", "169.254.1.1"), dev("ACCC8E000002", "169.254.1.2")]
        let other = dev("B8A44F000009", "10.0.0.11") // foreign device in the middle of the range
        var s = BatchSettings()
        s.setNetwork = true; s.startIP = "10.0.0.10"; s.prefix = 24; s.gateway = "10.0.0.12"
        s.hostnamePattern = "Kamera_##-@"; s.firstNumber = 1
        let a = try Batch.plan(devs, s, all: devs + [other])
        #expect(a.map(\.device.serial) == ["ACCC8E000001", "ACCC8E000002", "ACCC8E000003"])
        #expect(a.map(\.ip) == ["10.0.0.10", "10.0.0.13", "10.0.0.14"]) // .11 taken, .12 gateway
        #expect(a.map(\.hostname) == ["kamera-01-10", "kamera-02-13", "kamera-03-14"])
        #expect(a.allSatisfy { $0.ok })
        // range too small: /30 has only two usable addresses
        s.startIP = "10.0.0.1"; s.prefix = 30; s.gateway = ""
        let want = tr(format: "The address range from %@/%d is only enough for %d of %d devices", "10.0.0.1", 30, 2, 3)
        do {
            _ = try Batch.plan(devs, s, all: devs)
            Issue.record("overflow not detected")
        } catch {
            #expect(error.message == want)
        }
    }

    @Test func checkAssignments() {
        let a1 = dev("ACCC8E000001", "10.0.0.50")
        var a2 = dev("ACCC8E000002", "10.0.0.51")
        a2.needsSetup = true
        var other = dev("B8A44F000009", "10.0.0.60")
        other.name = "Hofkamera"
        var s = BatchSettings()
        s.setNetwork = true; s.startIP = "10.0.0.10"; s.prefix = 24
        var a = [Assignment(device: a1, ip: "10.0.0.60", hostname: "cam"), Assignment(device: a2, ip: "10.0.1.5", hostname: "Cam_1")]
        Batch.check(&a, s, all: [a1, a2, other])
        #expect(a[0].problems.joined().contains("Hofkamera"))
        #expect(a[1].problems.count == 3) // outside, invalid host name, factory state
        // keeping the own current IP is no conflict
        a = [Assignment(device: a1, ip: "10.0.0.50")]
        Batch.check(&a, s, all: [a1])
        #expect(a[0].ok)
    }

    @Test func planCSV() throws {
        for input in ["\u{FEFF}Hostname;Seriennummer;IP-Adresse\r\nCam-Hof;ACCC8E000001;10.0.0.20/24\r\n;ac:cc:8e:00:00:02;10.0.0.21\r\n",
                      "ACCC8E000001,10.0.0.20,cam-hof\n# comment\nACCC8E000002,10.0.0.21,\n"] {
            let rows = try Batch.parsePlan(Data(input.utf8))
            #expect(rows.count == 2 && rows[0] == Batch.PlanRow(serial: "ACCC8E000001", ip: "10.0.0.20", hostname: "cam-hof")
                    && rows[1].serial == "ACCC8E000002" && rows[1].ip == "10.0.0.21", "\(input)")
        }
        #expect(throws: ConfigError.self) { try Batch.parsePlan(Data("IP;Hostname\n10.0.0.1;x\n".utf8)) }
        var a = [Assignment(device: dev("ACCC8E000001", ""))]
        let missing = Batch.apply([.init(serial: "ACCC8E000001", ip: "10.0.0.9", hostname: "a"),
                                   .init(serial: "ACCC8E0000FF", ip: "10.0.0.8", hostname: "")], to: &a)
        #expect(a[0].ip == "10.0.0.9" && a[0].hostname == "a" && missing == ["ACCC8E0000FF"])
    }

    @Test func run() async throws {
        let f1 = try await FakeCamera.start() // factory state
        let f2 = try await FakeCamera.start()
        defer { f1.stop(); f2.stop() }
        f2.with { $0.users["root"] = "other" } // wrong password → error, the rest continues
        let d1 = AxisDevice(serial: "ACCC8E000001", ip: "127.0.0.1", port: f1.port, online: true)
        let d2 = AxisDevice(serial: "ACCC8E000002", ip: "127.0.0.1", port: f2.port, needsSetup: false, online: true)
        var s = BatchSettings()
        s.user = "root"; s.password = "geheim123"; s.initPassword = true
        s.setNetwork = true; s.startIP = "10.0.0.20"; s.prefix = 24; s.gateway = "10.0.0.1"; s.dns = ["10.0.0.1"]
        s.hostnamePattern = "cam-#"; s.firstNumber = 1
        s.setNTP = true; s.ntp = NTPConfig(enabled: true, servers: ["pool.ntp.org"])
        s.setup = InitialSetup(powerFrequency: 50, mount: .ceiling)
        let a = try Batch.plan([d2, d1], s, all: [])
        let steps = Steps()
        let res = await Batch.run(a, s, defaultHTTPSPort: 1) { e in
            if !e.done { steps.add(String(a[e.index].device.serial.suffix(2)) + ":" + e.step) }
        }
        #expect(res[0].error == nil, "\(res[0].error ?? "")")
        #expect(res[1].error?.hasPrefix(String(tr("login: %@").prefix(5))) == true, "\(res[1].error ?? "")")
        #expect(steps.all.joined(separator: " ") == "01:\(tr("Initial password")) 01:\(tr("Login")) 01:\(tr("Power frequency/mounting")) 01:NTP 01:\(tr("Network")) 02:\(tr("Login"))")
        #expect(f1.with { $0.params["ImageSource.I0.CaptureFrequency"] } == "50Hz")
        #expect(f2.with { $0.params["ImageSource.I0.CaptureFrequency"] } == "60Hz") // only with the initial password
        #expect(f1.with { $0.users["root"] } == "geheim123" && f1.with { $0.ntp["serversSource"] as? String } == "static")
        let last = try #require(f1.with { $0.jsonBodies.last })
        let addr = ((last["params"] as? [String: Any])?["staticAddressConfigurations"] as? [[String: Any]])?.first
        #expect(last["method"] as? String == "setIPv4AddressConfiguration" && addr?["address"] as? String == "10.0.0.20")
        #expect(f1.with { $0.hostname } == "cam-1")
        #expect(Batch.resultsCSV(res).contains("ACCC8E000001;;127.0.0.1;10.0.0.20;cam-1;OK"))
    }

    /// Logged-in devices use their own credentials, without a shared password.
    @Test func ownCredentials() async throws {
        let f = try await FakeCamera.start()
        defer { f.stop() }
        f.with { $0.users["admin"] = "eigenes123" }
        let d = AxisDevice(serial: "ACCC8E112233", ip: "127.0.0.1", port: f.port, needsSetup: false, online: true)
        var s = BatchSettings()
        s.timeZone = "Europe/Vienna"
        var a = try Batch.plan([d], s, all: [d])
        a[0].credentials = Credentials(user: "admin", password: "eigenes123")
        let res = await Batch.run(a, s, defaultHTTPSPort: 1) { _ in }
        #expect(res[0].error == nil && f.with { $0.timeZone } == "Europe/Vienna")
    }

    @Test func hostnames() {
        #expect(Batch.expandHostname("Lager Süd ###", number: 7, ip: "") == "lager-sued-007")
        #expect(Batch.validHostname("cam-01") && !Batch.validHostname("-cam") && !Batch.validHostname("cam_1"))
    }
}

final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var s: [String] = []
    func add(_ x: String) { lock.withLock { s.append(x) } }
    var all: [String] { lock.withLock { s } }
}
