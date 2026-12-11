// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2
// Ported from Linux internal/axis/vapix_test.go (fakeCamera)

import CryptoKit
import Foundation
import Network
@testable import AxisCore

/// Simulates the required VAPIX endpoints incl. digest auth as a local HTTP server.
final class FakeCamera: @unchecked Sendable {
    private let lock = NSLock()
    private var listener: NWListener?
    private(set) var port = 0

    // State – only change under `lock` (tests use `with { … }`)
    var users: [String: String] = [:]
    var calls: [String] = []
    var jsonBodies: [[String: Any]] = []
    /// basicdeviceinfo only with login (AXIS OS 12 after setup)
    var locked = false
    /// old firmware: no systemready.cgi, pwdgrp.cgi open in factory state
    var legacy = false
    var hostname = "cam1"
    /// like some AXIS OS 9: setHostnameConfiguration has no effect
    var ignoreJSONHostname = false
    var ntp: [String: Any] = [:]
    /// offer digest with SHA-256 instead of MD5
    var sha256 = false
    var timeZone = ""
    /// setDateTime was called
    var dateTimeSet = false
    /// accept connections but never answer (to test timeouts)
    var hang = false
    /// param.cgi values (without “root.”)
    var params: [String: String] = ["Brand.Brand": "AXIS", "Brand.ProdNbr": "M3045-V",
                                    "ImageSource.I0.CaptureFrequency": "60Hz",
                                    "ImageSource.I0.CameraTiltOrientation": "0",
                                    "Network.IPv6.Enabled": "yes"]
    /// findmydevice.cgi: nil = firmware without the API
    var findMyDevice: Bool? = true
    /// Last identify call ("find 30", "stop", "led status green 30")
    var identify = ""
    var restarted = false
    /// Head of the last firmware upload (multipart, without the file)
    var upload: String?
    private var hanging: [NWConnection] = []

    static let realm = "AXIS_TEST"
    static let nonce = "abc123"

    func with<R>(_ body: (FakeCamera) -> R) -> R {
        lock.lock(); defer { lock.unlock() }
        return body(self)
    }

    /// `tls`: HTTPS with a self-signed certificate, like the cameras.
    /// `bonjour`: listen on all interfaces and announce this service name as `_axis-video._tcp`.
    static func start(tls: Bool = false, bonjour: String? = nil) async throws -> FakeCamera {
        let cam = FakeCamera()
        let params: NWParameters
        if tls {
            guard #available(macOS 15, *) else { throw NoIdentity() }
            let opts = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(opts.securityProtocolOptions, try testIdentity())
            params = NWParameters(tls: opts)
        } else {
            params = .tcp
        }
        if bonjour == nil {
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        }
        let l = try NWListener(using: params)
        if let bonjour {
            // Like real devices: the TXT record carries the same MAC as the service name
            let mac = normMAC(bonjour).enumerated()
                .map { $0.offset > 0 && $0.offset % 2 == 0 ? ":\($0.element)" : "\($0.element)" }.joined()
            let txt = NWTXTRecord(["macaddress": mac])
            l.service = NWListener.Service(name: bonjour, type: "_axis-video._tcp", domain: nil, txtRecord: txt)
        }
        cam.listener = l
        l.newConnectionHandler = { conn in
            conn.start(queue: .global())
            cam.receive(conn, buffer: Data())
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
        cam.port = Int(l.port?.rawValue ?? 0)
        return cam
    }

    func stop() {
        listener?.cancel()
        with { $0.hanging.forEach { $0.cancel() } }
    }

    struct NoIdentity: Error {}

    /// Test certificate from Fixtures/fake-camera.p12, in memory only (not in the keychain).
    @available(macOS 15, *)
    private static func testIdentity() throws -> sec_identity_t {
        guard let url = Bundle.module.url(forResource: "fake-camera", withExtension: "p12", subdirectory: "Fixtures")
        else { throw NoIdentity() }
        let data = try Data(contentsOf: url)
        var items: CFArray?
        let opts = [kSecImportExportPassphrase: "test", kSecImportToMemoryOnly: true] as CFDictionary
        guard SecPKCS12Import(data as CFData, opts, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let any = first[kSecImportItemIdentity as String],
              let identity = sec_identity_create(any as! SecIdentity)
        else { throw NoIdentity() }
        return identity
    }
    deinit { listener?.cancel() }

    // MARK: HTTP

    struct Request {
        var method = ""
        var path = ""
        var query: [String: String] = [:]
        var headers: [String: String] = [:]
        var body = Data()
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
            var buf = buffer
            if let data { buf.append(data) }
            if let req = Self.parse(buf) {
                if self.with({ cam in cam.hang ? { cam.hanging.append(conn); return true }() : false }) { return }
                let (status, headers, body) = self.handleLocked(req)
                var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
                for (k, v) in headers { head += "\(k): \(v)\r\n" }
                conn.send(content: Data((head + "\r\n").utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
            } else if done || error != nil {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    /// Complete request, or `nil` if data is still missing.
    private static func parse(_ buf: Data) -> Request? {
        guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var r = Request(method: String(first[0]))
        let target = String(first[1])
        let comps = URLComponents(string: target)
        r.path = comps?.path ?? target
        for item in comps?.queryItems ?? [] { r.query[item.name] = item.value ?? "" }
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            r.headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let len = Int(r.headers["content-length"] ?? "0") ?? 0
        let body = buf[end.upperBound...]
        guard body.count >= len else { return nil }
        r.body = Data(body.prefix(len))
        return r
    }

    private static func reason(_ s: Int) -> String {
        [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found"][s] ?? "Status"
    }

    private func handleLocked(_ r: Request) -> (Int, [(String, String)], Data) {
        lock.lock(); defer { lock.unlock() }
        return handle(r)
    }

    // MARK: Digest

    private func hash(_ s: String) -> String {
        let d = Data(s.utf8)
        return sha256 ? SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
                      : Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    static func authParams(_ header: String) -> [String: String] {
        var p: [String: String] = [:]
        for m in header.matches(of: /(\w+)=(?:"([^"]*)"|([^,\s]*))/) {
            p[String(m.output.1)] = String(m.output.2 ?? m.output.3 ?? "")
        }
        return p
    }

    private func authorized(_ r: Request) -> Bool {
        guard let h = r.headers["authorization"], h.hasPrefix("Digest ") else { return false }
        let p = Self.authParams(String(h.dropFirst(7)))
        guard let user = p["username"], let pass = users[user] else { return false }
        let ha1 = hash("\(user):\(Self.realm):\(pass)")
        let ha2 = hash("\(r.method):\(p["uri"] ?? "")")
        let want = hash([ha1, p["nonce"] ?? "", p["nc"] ?? "", p["cnonce"] ?? "", p["qop"] ?? "", ha2]
            .joined(separator: ":"))
        return p["response"] == want && p["nonce"] == Self.nonce
    }

    // MARK: Endpoints

    private func text(_ s: String) -> (Int, [(String, String)], Data) { (200, [], Data(s.utf8)) }

    private func handle(_ r: Request) -> (Int, [(String, String)], Data) {
        calls.append("\(r.method) \(r.path)")
        if r.path == "/axis-cgi/systemready.cgi" && !legacy {
            let needs = users.isEmpty ? "yes" : "no"
            return text(#"{"apiVersion":"1.4","method":"systemready","data":{"systemready":"yes","needsetup":"\#(needs)"}}"#)
        }
        // AXIS OS 11: pwdgrp.cgi?action=get requires a login even in factory state,
        // creating a user via POST works without.
        let pwdgrpOpen = r.path == "/axis-cgi/pwdgrp.cgi" && users.isEmpty && (legacy || r.method == "POST")
        // The UPnP device description is always public
        let open = (r.path == "/axis-cgi/basicdeviceinfo.cgi" && !locked) || pwdgrpOpen || r.path == "/rootdesc1.xml"
        if !open && !authorized(r) {
            let alg = sha256 ? "SHA-256" : "MD5"
            return (401, [("WWW-Authenticate", #"Basic realm="\#(Self.realm)""#),
                          ("WWW-Authenticate", #"Digest realm="\#(Self.realm)", nonce="\#(Self.nonce)", algorithm=\#(alg), qop="auth""#)],
                    Data())
        }
        let json = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
        let method = json["method"] as? String
        let params = json["params"] as? [String: Any] ?? [:]
        switch r.path {
        case "/axis-cgi/basicdeviceinfo.cgi":
            return text(#"{"data":{"propertyList":{"ProdFullName":"AXIS M3045-V Network Camera","SerialNumber":"ACCC8E112233","Version":"11.11.73"}}}"#)
        case "/axis-cgi/pwdgrp.cgi":
            if r.method == "POST" {
                let form = Self.parseForm(r.body)
                if form["action"] == "update" && users[form["user"] ?? ""] == nil {
                    return text("Error: no such user")
                }
                users[form["user"] ?? ""] = form["pwd"] ?? ""
                return text("Created account \(form["user"] ?? "").")
            }
            return text("root\n")
        case "/axis-cgi/network_settings.cgi":
            jsonBodies.append(json)
            if method == "setHostnameConfiguration" && !ignoreJSONHostname {
                hostname = params["staticHostname"] as? String ?? ""
            }
            if method == "getNetworkInfo" {
                return text(#"""
                    {"data":{"system":{"hostname":{"useDhcpHostname":false,"staticHostname":"\#(hostname)"},
                      "resolver":{"useDhcpResolverInfo":true,"nameServers":["10.0.0.1"],"staticNameServers":["", "192.0.2.53"]}},
                      "devices":[{"name":"eth0","IPv4":{"configurationMode":"static","staticDefaultRouter":"10.0.0.1",
                      "staticAddressConfigurations":[{"address":"10.0.0.50","prefixLength":24}]}}]}}
                    """#)
            }
            return text(#"{"data":{}}"#)
        case "/axis-cgi/ntp.cgi":
            if method == "setNTPClientConfiguration" {
                ntp = params
                return text(#"{"data":{}}"#)
            }
            return text(#"""
                {"data":{"client":{"enabled":true,"serversSource":"static",
                  "staticServers":["pool.ntp.org"],"servers":["pool.ntp.org"],"synced":true}}}
                """#)
        case "/axis-cgi/jpg/image.cgi":
            if r.query["resolution"] != nil { return (400, [], Data()) }
            return (200, [], Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0]))
        case "/axis-cgi/factorydefault.cgi", "/axis-cgi/hardfactorydefault.cgi":
            users = [:]
            return text("OK")
        case "/axis-cgi/param.cgi":
            let q = r.method == "POST" ? Self.parseForm(r.body) : r.query
            if q["action"] == "update" {
                if let h = q["Network.HostName"], !h.isEmpty { hostname = h }
                for (k, v) in q where k != "action" { self.params[k] = v }
                return text("OK")
            }
            let groups = (q["group"] ?? "").split(separator: ",").map(String.init)
            let all = self.params
            let lines = all.keys.sorted().filter { k in groups.contains { k == $0 || k.hasPrefix($0 + ".") } }
                .map { "root.\($0)=\(all[$0]!)" }
            if lines.isEmpty { return text("# Error: Error -1 getting param in group '\(q["group"] ?? "")'\n") }
            return text(lines.joined(separator: "\n") + "\n")
        case "/axis-cgi/findmydevice.cgi":
            guard findMyDevice != nil else { return (404, [], Data()) }
            identify = method == "stop" ? "stop" : "find \(params["duration"] as? Int ?? 0)"
            return text(#"{"data":{}}"#)
        case "/axis-cgi/ledcontrol/getleds.cgi":
            return text(#"<GetLedsResponse><Led><LedName>network</LedName><Color><ColorName>red</ColorName></Color></Led><Led><LedName>status</LedName><Color><ColorName>green</ColorName></Color><Color><ColorName>red</ColorName></Color></Led></GetLedsResponse>"#)
        case "/axis-cgi/ledcontrol/set.cgi":
            identify = "led \(r.query["name"] ?? "") \(r.query["color"] ?? "") \(r.query["duration"] ?? "")"
            return text("<SetLedResponse><Success/></SetLedResponse>")
        case "/axis-cgi/mjpg/video.cgi":
            if r.query["resolution"] != nil { return (400, [], Data()) }
            // two frames, then the stream ends (the real one never does)
            var body = Data()
            for i in 0..<2 {
                let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, UInt8(i), 0xFF, 0xD9])
                body += Data("--myboundary\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8)
                body += jpeg + Data("\r\n".utf8)
            }
            body += Data("--myboundary--\r\n".utf8)
            return (200, [("Content-Type", "multipart/x-mixed-replace; boundary=myboundary")], body)
        case "/axis-cgi/com/ptz.cgi":
            calls.append("ptz \(r.query.filter { $0.key != "camera" }.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "&"))")
            if r.query["query"] == "position" { return text("pan=0\ntilt=0\nzoom=1\n") }
            if r.query["query"] == "presetposcam" { return text("presetposno2=Door\npresetposno1=Home\n") }
            return text("")
        case "/axis-cgi/firmwaremanagement.cgi":
            if r.method == "POST" && (r.headers["content-type"] ?? "").hasPrefix("multipart/") {
                upload = String(decoding: r.body.prefix(600), as: UTF8.self)
                return text(#"{"apiVersion":"1.0","data":{"firmwareVersion":"12.11.77"}}"#)
            }
            return text(#"{"apiVersion":"1.0","data":{"activeFirmwareVersion":"11.11.73"}}"#)
        case "/axis-cgi/restart.cgi":
            restarted = true
            return text("OK")
        case "/rootdesc1.xml":
            return text("""
                <?xml version="1.0"?>
                <root xmlns="urn:schemas-upnp-org:device-1-0">
                  <device><friendlyName>AXIS M3045-V - ACCC8E112233</friendlyName><modelName>AXIS M3045-V</modelName>
                    <serialNumber>ACCC8E112233</serialNumber><presentationURL>http://127.0.0.1:\(port)/</presentationURL>
                  </device>
                </root>
                """)
        case "/axis-cgi/time.cgi":
            if method == "setTimeZone" {
                let tz = params["timeZone"] as? String ?? ""
                guard TimeZone(identifier: tz) != nil else {
                    return text(#"{"error":{"code":2002,"message":"Invalid time zone"}}"#)
                }
                timeZone = tz
            } else if method == "setDateTime" {
                dateTimeSet = true
            }
            return text(#"{"data":{}}"#)
        default:
            return (404, [], Data())
        }
    }

    static func parseForm(_ body: Data) -> [String: String] {
        var out: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map {
                String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0)
            }
            out[kv[0]] = kv.count > 1 ? kv[1] : ""
        }
        return out
    }
}

/// Returns `true` exactly once.
final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

/// Preferences in a throwaway UserDefaults suite (tests must not touch the user's settings).
func testPreferences() -> Preferences {
    let name = "iptoolforaxis-test-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return Preferences(d)
}
