// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2
// Ported from Linux internal/axis/firmware_test.go

import CryptoKit
import Foundation
import Network
import Testing
@testable import AxisCore

/// A tiny HTTP server: `handler` gets method, path and headers and returns status, headers, body.
final class FakeHTTP: @unchecked Sendable {
    private var listener: NWListener!
    private(set) var port = 0
    let handler: @Sendable (String, String, [String: String]) -> (Int, [(String, String)], Data)

    init(_ handler: @escaping @Sendable (String, String, [String: String]) -> (Int, [(String, String)], Data)) async throws {
        self.handler = handler
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let once = OneShot()
            listener.stateUpdateHandler = { if case .ready = $0, once.fire() { cont.resume() } }
            listener.start(queue: .global())
        }
        port = Int(listener.port!.rawValue)
    }

    func stop() { listener.cancel() }

    private func serve(_ c: NWConnection) {
        c.start(queue: .global())
        func read(_ buf: Data) {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, done, err in
                var b = buf
                if let d { b.append(d) }
                guard let end = b.range(of: Data("\r\n\r\n".utf8)) else {
                    if done || err != nil { c.cancel() } else { read(b) }
                    return
                }
                let head = String(decoding: b[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let first = head[0].split(separator: " ")
                var h: [String: String] = [:]
                for l in head.dropFirst() {
                    if let i = l.firstIndex(of: ":") { h[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) }
                }
                let (status, headers, body) = self.handler(String(first[0]), String(first[1]), h)
                var resp = "HTTP/1.1 \(status) X\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
                for (k, v) in headers { resp += "\(k): \(v)\r\n" }
                var out = Data((resp + "\r\n").utf8)
                if first[0] != "HEAD" { out += body }
                c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
            }
        }
        read(Data())
    }
}

private func row(_ href: String, _ name: String, _ size: String, _ sha: String) -> String {
    #"<tr><td class="icon"><img alt="[X]"></td><td><a href="\#(href)">\#(name)</a></td><td class="modified">2026-01-12 12:43</td><td class="size">\#(size)</td><td class="sha256">\#(sha)</td></tr>"#
}

private func listing(_ rows: String...) -> String {
    "<html><body><table><tbody>" + row("../", "Parent Directory", "-", "") + rows.joined(separator: "\n") + "</tbody></table></body></html>"
}

@Suite(.serialized) struct FirmwareTests {
    @Test func versions() throws {
        let v = try #require(FWVersion("11.11.73"))
        #expect(v.isLTS && v.trackName.hasPrefix("LTS 2024") && FWVersion("v12_9_57")! > v && FWVersion("x.1") == nil)
        #expect(FWVersion("12.9")!.trackName == tr(format: "AXIS OS %d (active)", 12))
        let vs = ["11.11.73", "11.11.238", "12.9.57", "12.11.77"].compactMap(FWVersion.init)
        let ch = firmwareChoices(current: v, versions: vs)
        #expect(ch.map(\.version.description) == ["11.11.238", "12.11.77"])
        #expect(ch.map(\.labels) == [["Current track"], ["Latest LTS", "Latest"]])
        #expect(firmwareChoices(current: FWVersion("12.11.77"), versions: vs).isEmpty)
        // active track: newest of the same major version
        #expect(firmwareChoices(current: FWVersion("12.5.1"), versions: vs).first?.version.description == "12.11.77")
        #expect(normModel("AXIS P3225-VE Mk II") == "p3225vemkii" && parseSize("55.6M") == Int64(55.6 * 1048576))
    }

    @Test func catalogDownloadAndSession() async throws {
        let bin = Data(repeating: 0x41, count: 2 << 20)
        let sha = SHA256.hash(data: bin).hex
        let downloads = Steps()
        let pages = [
            "/ftp/pub_soft/MPQT/": listing(row("/ftp/pub_soft/MPQT/P3225-VE_Mk_II/", "P3225-VE_Mk_II/", "-", ""),
                                           row("/ftp/pub_soft/MPQT/Q2101-TE/", "Q2101-TE/", "-", "")),
            "/ftp/pub_soft/PACS/": listing(row("/ftp/pub_soft/PACS/C1310-E/", "C1310-E/", "-", "")),
            "/ftp/pub_soft/MPQT/Q2101-TE/": listing(row("x", "11_11_73/", "-", ""), row("x", "11_11_238/", "-", ""),
                                                    row("x", "12_9_57/", "-", ""), row("x", "12_11_77/", "-", ""),
                                                    row("x", "10_12_212_TTA/", "-", ""), row("x", "latest/", "-", "")),
            "/ftp/pub_soft/MPQT/Q2101-TE/12_11_77/": listing(
                row("/ftp/pub_soft/MPQT/Q2101-TE/12_11_77/Q2101-TE_12_11_77.bin", "Q2101-TE_12_11_77.bin", "2.0M", sha),
                row("x", "Q2101-TE_12_11_77_licenses.txt", "999.8K", sha)),
        ]
        let srv = try await FakeHTTP { method, path, h in
            if path.hasSuffix(".bin") {
                guard h["cookie"]?.contains("\(MyAxis.cookie)=good") == true else { return (302, [("Location", "/my-axis/login")], Data()) }
                if method == "GET" { downloads.add(path) }
                return (200, [], bin)
            }
            if let p = pages[path] { return (200, [], Data(p.utf8)) }
            return (307, [("Location", "/page-not-found")], Data())
        }
        defer { srv.stop() }
        let oldSite = MyAxis.site
        MyAxis.site = "http://127.0.0.1:\(srv.port)"
        firmwareCacheOverride = FileManager.default.temporaryDirectory.appending(path: "fw-test-\(UUID().uuidString)")
        defer { MyAxis.site = oldSite; firmwareCacheOverride = nil }

        let cat = FirmwareCatalog()
        let p = try #require(try await cat.findProduct(["", "AXIS Q2101-TE Thermal Camera"]))
        #expect(p == FirmwareProduct(source: "MPQT", folder: "Q2101-TE"))
        #expect(try await cat.findProduct(["C1310-E"])?.source == "PACS")
        #expect(try await cat.findProduct(["M1065-L"]) == nil)
        let vs = try await cat.versions(p)
        #expect(vs.map(\.description) == ["12.11.77", "12.9.57", "11.11.238", "11.11.73"])
        let f = try await cat.file(p, vs[0])
        #expect(f.name == "Q2101-TE_12_11_77.bin" && f.size == 2 << 20)
        await #expect(throws: FirmwareError.myAxisLogin) { try await cat.download(f, session: "bad") { _, _ in } }
        await #expect(throws: FirmwareError.myAxisLogin) { try await cat.checkSession("bad") }
        try await cat.checkSession("good")
        let last = Steps()
        let path = try await cat.download(f, session: "good") { done, _ in last.add(String(done)) }
        #expect(last.all.last == String(bin.count))
        #expect(try await cat.download(f, session: "") { _, _ in } == path && downloads.all.count == 1) // cache
        var bad = f
        bad.sha256 = String(repeating: "0", count: 64)
        await #expect(throws: VapixError.self) { try await cat.download(bad, session: "good") { _, _ in } }
    }

    @Test func listingParser() {
        let e = parseListing(listing(row("a/", "12_11_77/", "-", ""), row("b", "x.bin", "1.5K", String(repeating: "A", count: 64))))
        #expect(e.count == 2 && e[0].dir && e[0].name == "12_11_77" && e[1].size == 1536 && e[1].sha256 == String(repeating: "a", count: 64))
    }

    @Test func appUpdate() async throws {
        #expect(AppUpdate.isRelease("1.2.3") && AppUpdate.isRelease("v1.2.3") && !AppUpdate.isRelease("dev") && !AppUpdate.isRelease("1.2.3.4.gabc"))
        #expect(AppUpdate.due(last: nil) && !AppUpdate.due(last: Date()) && AppUpdate.due(last: Date().addingTimeInterval(-86401)))
        let srv = try await FakeHTTP { _, _, _ in (200, [], Data(#"{"tag_name":"v0.10.0","draft":false,"prerelease":false}"#.utf8)) }
        defer { srv.stop() }
        let url = URL(string: "http://127.0.0.1:\(srv.port)/latest")!
        #expect(try await AppUpdate.check(installed: "0.9.2", endpoint: url) == "v0.10.0")
        #expect(try await AppUpdate.check(installed: "0.10.0", endpoint: url) == "")
        #expect(try await AppUpdate.check(installed: "dev", endpoint: url) == "")
    }

    @Test func upgradeUpload() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let file = FileManager.default.temporaryDirectory.appending(path: "fw-\(UUID().uuidString).bin")
        try Data(repeating: 7, count: 1 << 20).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let c = VapixClient(host: "127.0.0.1", port: cam.port, user: "root", password: "geheim123", httpsPort: 1)
        let v = try await c.upgradeFirmware(file, factoryDefault: .soft) { _, _ in }
        #expect(v == "12.11.77")
        let up = try #require(cam.with { $0.upload })
        #expect(up.contains("\"factoryDefaultMode\":\"soft\"") && up.contains("filename=\"\(file.lastPathComponent)\""))
    }
}
