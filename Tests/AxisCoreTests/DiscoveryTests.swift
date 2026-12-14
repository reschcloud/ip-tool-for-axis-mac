// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Network
import Testing
@testable import AxisCore

/// Answers M-SEARCH on loopback like an Axis device (and like a foreign UPnP device).
final class FakeSSDPResponder: @unchecked Sendable {
    private let listener: NWListener
    let port: UInt16

    init(cameraPort: Int) async throws {
        let params = NWParameters.udp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        listener = l
        let axis = """
            HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nLOCATION: http://127.0.0.1:\(cameraPort)/rootdesc1.xml\r\n\
            SERVER: Linux/4.14 UPnP/1.0 Axis/11.11\r\nST: upnp:rootdevice\r\n\
            USN: uuid:Upnp-BasicDevice-1_0-ACCC8E112233::upnp:rootdevice\r\n\r\n
            """
        let foreign = """
            HTTP/1.1 200 OK\r\nLOCATION: http://127.0.0.1:\(cameraPort)/foreign.xml\r\n\
            SERVER: FritzBox UPnP/1.0\r\nST: upnp:rootdevice\r\nUSN: uuid:12345678::upnp:rootdevice\r\n\r\n
            """
        l.newConnectionHandler = { conn in
            conn.start(queue: .global())
            @Sendable func next() {
                conn.receiveMessage { data, _, _, error in
                    guard error == nil, let data, String(decoding: data, as: UTF8.self).hasPrefix("M-SEARCH") else { return }
                    conn.send(content: Data(axis.utf8), completion: .idempotent)
                    conn.send(content: Data(foreign.utf8), completion: .idempotent)
                    next()
                }
            }
            next()
        }
        let ready = OneShot()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            l.stateUpdateHandler = { state in
                switch state {
                case .ready, .failed, .cancelled: if ready.fire() { cont.resume() }
                default: break
                }
            }
            l.start(queue: .global())
        }
        port = l.port?.rawValue ?? 0
    }

    func stop() { listener.cancel() }
}

/// Collects discovery events into a registry until `done` or the timeout.
private func discover(_ opts: DiscoveryOptions, timeout: Duration = .seconds(10),
                      until done: @escaping @Sendable (DeviceRegistry) -> Bool) async -> DeviceRegistry {
    let task = Task {
        var r = DeviceRegistry()
        for await event in Discovery.events(opts) {
            if case let .device(d) = event { r.update(d) }
            if done(r) { break } // ends the stream → discovery is cancelled
        }
        return r
    }
    let timer = Task {
        try await Task.sleep(for: timeout)
        task.cancel()
    }
    let r = await task.value
    timer.cancel()
    return r
}

@Suite struct DiscoveryTests {
    /// “No route to host” on the multicast send usually means local network access is denied:
    /// a short text with an explanation instead of the bare system message.
    @Test func ssdpNoRouteExplainsLocalNetworkAccess() {
        let w = SSDP.warning(POSIXError(.EHOSTUNREACH))
        #expect(!w.text.hasPrefix("SSDP: ") && w.detail != nil)
        let other = SSDP.warning(POSIXError(.ENETDOWN))
        #expect(other.text.hasPrefix("SSDP: ") && other.detail == nil)
    }

    @Test func ssdpFindsAndEnriches() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        let ssdp = try await FakeSSDPResponder(cameraPort: cam.port)
        defer { ssdp.stop() }

        var opts = DiscoveryOptions(bonjour: false)
        opts.ssdpHost = "127.0.0.1"
        opts.ssdpPort = ssdp.port
        opts.ssdpListen = .milliseconds(800)
        opts.httpsPort = 1
        let start = ContinuousClock.now
        let r = await discover(opts) { $0["ACCC8E112233"]?.enriched == true }

        let d = try #require(r["ACCC8E112233"])
        #expect(d.ip == "127.0.0.1" && d.port == cam.port && d.source == "SSDP")
        #expect(d.name == "AXIS M3045-V - ACCC8E112233" && d.firmware == "11.11.73")
        #expect(d.needsSetup == true && d.https == false && d.status() == .noPassword)
        #expect(r.count == 1)
        #expect(ContinuousClock.now - start < .seconds(8))
        // The foreign UPnP device was not even asked for its description
        #expect(!cam.with { $0.calls.contains("GET /foreign.xml") })
    }

    @Test func cancellationEndsDiscovery() async throws {
        var opts = DiscoveryOptions()
        opts.ssdpHost = "127.0.0.1"
        opts.ssdpPort = 1
        let start = ContinuousClock.now
        _ = await discover(opts, timeout: .milliseconds(300)) { _ in false }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    /// Real Bonjour on the local network: needs local network access and a network interface,
    /// so it only runs with AXIS_NETWORK_TESTS=1. Checks browsing and resolution only – with the
    /// macOS firewall on, the fake camera is not reachable via the LAN address (loopback is
    /// exempt); enrichment is covered by the SSDP test.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AXIS_NETWORK_TESTS"] != nil))
    func bonjourFindsAndResolves() async throws {
        let cam = try await FakeCamera.start(bonjour: "AXIS M3045-V - ACCC8E112233")
        defer { cam.stop() }
        let opts = DiscoveryOptions(ssdp: false, enrich: false)
        let r = await discover(opts, timeout: .seconds(15)) { $0["ACCC8E112233"]?.port == cam.port }
        let d = try #require(r["ACCC8E112233"])
        #expect(d.port == cam.port && d.name == "AXIS M3045-V" && d.source == "mDNS" && d.online)
        #expect(!d.hostname.isEmpty && !d.hostname.hasSuffix(".local") && !d.ip.hasPrefix("127."), "\(d)")
    }

    /// When the service disappears, the device is reported offline.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AXIS_NETWORK_TESTS"] != nil))
    func bonjourRemovalMarksOffline() async throws {
        let cam = try await FakeCamera.start(bonjour: "AXIS M3045-V - ACCC8E445566")
        let opts = DiscoveryOptions(ssdp: false, enrich: false)
        let stopped = OneShot()
        let r = await discover(opts, timeout: .seconds(20)) { r in
            guard let d = r["ACCC8E445566"] else { return false }
            if d.online, stopped.fire() { cam.stop() } // found → withdraw the service
            return !d.online
        }
        #expect(r["ACCC8E445566"]?.online == false)
    }

    @Test func parsers() throws {
        #expect(splitServiceName("AXIS P1448-LE - ACCC8E123456") == ("AXIS P1448-LE", "ACCC8E123456"))
        #expect(splitServiceName("Cam - Hall - ACCC8E123456") == ("Cam - Hall", "ACCC8E123456"))
        #expect(splitServiceName("plain") == ("plain", ""))

        let h = parseSSDP("HTTP/1.1 200 OK\r\nLOCATION: http://1.2.3.4:45895/rootdesc1.xml\r\nST: upnp:rootdevice\r\nServer: X\r\n\r\n")
        #expect(h["location"] == "http://1.2.3.4:45895/rootdesc1.xml" && h["server"] == "X" && h["st"] == "upnp:rootdevice")
        #expect(normMAC("uuid:Upnp-BasicDevice-1_0-ac:cc:8e:11:22:33") == "ACCC8E112233")

        let xml = """
            <?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0">
              <device><friendlyName>AXIS M3045-V - ACCC8E112233</friendlyName><modelName>AXIS M3045-V</modelName>
              <serialNumber>ACCC8E112233</serialNumber><presentationURL>http://1.2.3.4:80/</presentationURL>
              <deviceList><device><friendlyName>embedded</friendlyName><serialNumber>X</serialNumber></device></deviceList>
              </device></root>
            """
        let r = try #require(parseRootDesc(Data(xml.utf8)))
        #expect(r == RootDesc(friendlyName: "AXIS M3045-V - ACCC8E112233", modelName: "AXIS M3045-V",
                              serialNumber: "ACCC8E112233", presentationURL: "http://1.2.3.4:80/"))
        #expect(parseRootDesc(Data("<root><device>".utf8)) == nil)
        #expect(cString([65, 66, 0, 67]) == "AB")
    }
}
