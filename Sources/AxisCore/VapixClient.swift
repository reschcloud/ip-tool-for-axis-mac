// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Network
import os

// VAPIX access to a single device. Reference: Linux internal/axis/vapix.go
// (same endpoints, same fallbacks for old firmware, same error semantics).

/// Errors when accessing a device.
public enum VapixError: Error, LocalizedError, Equatable, Sendable {
    /// Credentials missing or wrong
    case auth
    /// Logged in, but without administrator rights
    case forbidden
    /// Login impossible: the device is in factory state (also counts as a login error)
    case noUser
    /// Initial password impossible: the device already has a user
    case hasUser
    /// The factory state cannot be determined (old heuristic answered 401)
    case setupUnknown
    /// The firmware does not know the (new) API
    case notSupported
    /// “HTTPS only” is on, but the device does not speak HTTPS
    case noHTTPS
    /// The JSON API reports an error
    case api(method: String, message: String, code: Int)
    case http(status: Int, path: String)
    case invalidResponse(String)
    case failed(String)

    /// Login missing, wrong or insufficient – offer “log in again”.
    public var isAuth: Bool { self == .auth || self == .forbidden || self == .noUser }

    public var errorDescription: String? {
        switch self {
        case .auth: tr("Wrong user name or password")
        case .forbidden: tr("Wrong user name or password (no administrator rights)")
        case .noUser: tr("Wrong user name or password: the device has no user yet – set a password first")
        case .hasUser: tr("The device already has a user – the password can only be changed after logging in (web interface)")
        case .setupUnknown: tr("The factory state cannot be determined")
        case .notSupported: tr("Not supported by the firmware")
        case .noHTTPS: tr("The device is not reachable via HTTPS (setting “HTTPS only”)")
        case let .api(method, message, code): tr(format: "%@: %@ (code %d)", method, message, code)
        case let .http(status, path): tr(format: "HTTP %d from %@", status, path)
        case let .invalidResponse(what): tr(format: "%@: invalid response", what)
        case let .failed(message): message
        }
    }
}

/// Speaks VAPIX with one device – via HTTPS if the device offers it, otherwise (unless
/// “HTTPS only”) via HTTP. Self-signed certificates are accepted without verification and
/// not pinned: encrypted, but no protection against an active attacker.
///
/// With several candidate addresses (IPv6 first, see `AxisDevice.endpoints`) the first one
/// that answers is used and remembered; a candidate that cannot be connected to is skipped
/// (2 s per candidate). URLs then carry the candidate address – URLSession strips an IPv6
/// zone from the Host header, so digest auth and the device see no difference.
public actor VapixClient {
    /// The device's own address (identity, error messages)
    public nonisolated let host: String
    /// HTTP port
    public nonisolated let port: Int
    public nonisolated let user: String
    let password: String
    let httpsOnly: Bool
    let httpsPort: Int
    /// "" = detect, "http"/"https" = fixed by a manual URL
    let scheme: String
    let candidates: [String]

    private var base: String?
    private var secure = false
    private var picked: String?
    private var failedCandidates = Set<String>()
    var challenge: AuthChallenge?

    /// `user` may be empty (open endpoints only). `httpsPort` is the device's HTTPS port
    /// (only differs for manual URLs and in tests).
    public init(host: String, port: Int = 80, user: String = "", password: String = "",
                httpsOnly: Bool = false, httpsPort: Int = 443, scheme: String = "", candidates: [String] = []) {
        self.host = host
        self.port = port == 0 ? 80 : port
        self.user = user
        self.password = password
        self.httpsOnly = httpsOnly
        self.httpsPort = httpsPort
        self.scheme = scheme
        var seen = Set<String>()
        self.candidates = candidates.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The same device with other credentials.
    public nonisolated func with(user: String, password: String) -> VapixClient {
        VapixClient(host: host, port: port, user: user, password: password, httpsOnly: httpsOnly,
                    httpsPort: httpsPort, scheme: scheme, candidates: candidates)
    }

    /// Does the client talk to the device encrypted (HTTPS)?
    public func isSecure() async -> Bool {
        (try? await baseURL()) != nil && secure
    }

    /// The address that answered – the IPv6 address when the device is reached via IPv6.
    /// Empty while a device with several addresses has not answered yet.
    public func remoteHost() -> String {
        if let picked { return picked }
        return candidates.count > 1 ? "" : host
    }

    // MARK: - Info

    /// Reads model, serial number and firmware. Without credentials only the unrestricted
    /// properties; newer firmware locks these once a user exists – then they are read with
    /// a login (via param.cgi if necessary).
    public func basicInfo() async throws -> AxisDevice {
        struct Info: Decodable { var propertyList: [String: String]? }
        var info: Info?
        do {
            do {
                info = try await jsonCall("basicdeviceinfo.cgi", "getAllUnrestrictedProperties",
                                          auth: false, as: Info.self)
            } catch let e as VapixError where e.isAuth && !user.isEmpty {
                info = try await jsonCall("basicdeviceinfo.cgi", "getAllProperties", auth: true, as: Info.self)
            }
        } catch VapixError.notSupported where !user.isEmpty {
            return try await basicInfoLegacy()
        }
        let p = info?.propertyList ?? [:]
        return AxisDevice(serial: normMAC(p["SerialNumber"] ?? ""),
                          model: nonEmpty(p["ProdFullName"]) ?? p["ProdNbr"] ?? "",
                          firmware: p["Version"] ?? "", online: true)
    }

    private func basicInfoLegacy() async throws -> AxisDevice {
        let p = try await params("Brand,Properties.Firmware,Properties.System")
        return AxisDevice(serial: normMAC(p["Properties.System.SerialNumber"] ?? ""),
                          model: nonEmpty(p["Brand.ProdFullName"]) ?? p["Brand.ProdNbr"] ?? "",
                          firmware: p["Properties.Firmware.Version"] ?? "", online: true)
    }

    /// Product number (“P3225-VE Mk II” → “P3225-VE Mk II”), e.g. for the firmware catalog.
    public func productNumber() async throws -> String {
        struct Info: Decodable { var propertyList: [String: String]? }
        let info: Info?
        do {
            info = try await jsonCall("basicdeviceinfo.cgi", "getAllProperties", auth: !user.isEmpty, as: Info.self)
        } catch VapixError.notSupported {
            return try await params("Brand")["Brand.ProdNbr"] ?? ""
        }
        return info?.propertyList?["ProdNbr"] ?? ""
    }

    /// Is the device in factory state (no user created yet)?
    public func needsInitialUser() async throws -> Bool {
        // systemready.cgi reports the factory state explicitly and needs no login.
        // Important: AXIS OS 11 answers pwdgrp.cgi with 401 even in factory state.
        struct Ready: Decodable { var needsetup: String? }
        if let r = try? await jsonCall("systemready.cgi", "systemready", params: ["timeout": 5],
                                       auth: false, as: Ready.self),
           let ns = r.needsetup, ns == "yes" || ns == "no" {
            return ns == "yes"
        }
        try Task.checkCancellation()
        // Older firmware: heuristic as in AXIS IP Utility. Only an anonymous answer is
        // conclusive – newer firmware returns 401 in factory state too, so “unknown”.
        do {
            return try await request("GET", "/axis-cgi/pwdgrp.cgi?action=get", auth: false).status == 200
        } catch let e as VapixError where e.isAuth {
            throw VapixError.setupUnknown
        }
    }

    /// Checks the credentials (administrator). pwdgrp.cgi always requires an admin login –
    /// unlike param.cgi/basicdeviceinfo.cgi, which may answer anonymously even with a wrong password.
    public func checkLogin() async throws {
        guard !user.isEmpty else { throw VapixError.auth }
        let status: Int
        do {
            do {
                status = try await request("GET", "/axis-cgi/pwdgrp.cgi?action=get", auth: true).status
            } catch VapixError.notSupported {
                status = try await request("GET", "/axis-cgi/param.cgi?action=list&group=Brand", auth: true).status
            }
        } catch let e as VapixError where e.isAuth {
            // Rejected – because of the password or because of factory state?
            if (try? await with(user: "", password: "").needsInitialUser()) == true { throw VapixError.noUser }
            throw e
        }
        if challenge == nil && status == 200 {
            // Answered without login → factory state, credentials cannot be checked
            throw VapixError.noUser
        }
    }

    // MARK: - Users

    /// Creates the first administrator (factory state).
    public func createInitialUser(_ newUser: String, password newPassword: String) async throws {
        let form = formBody([("action", "add"), ("user", newUser), ("pwd", newPassword),
                               ("grp", newUser == "root" ? "root" : "users"),
                               ("sgrp", "admin:operator:viewer:ptz")])
        let data: Data
        do {
            data = try await request("POST", "/axis-cgi/pwdgrp.cgi", body: form, contentType: formType,
                                     auth: false).data
        } catch let e as VapixError where e.isAuth {
            throw VapixError.hasUser
        }
        guard containsError(data) else { return }
        // Older firmware: root already exists without a password → update
        let update = formBody([("action", "update"), ("user", newUser), ("pwd", newPassword)])
        let res = try await request("POST", "/axis-cgi/pwdgrp.cgi", body: update, contentType: formType,
                                    auth: false).data
        if containsError(res) { throw VapixError.failed(text(res)) }
    }

    /// Sets a new password for `account`. The client must be logged in as an administrator;
    /// the account may be the logged-in one or another one.
    public func changePassword(user account: String, password newPassword: String) async throws {
        let form = formBody([("action", "update"), ("user", account), ("pwd", newPassword)])
        let data = try await request("POST", "/axis-cgi/pwdgrp.cgi", body: form, contentType: formType, auth: true).data
        if containsError(data) { throw VapixError.failed(text(data)) }
    }

    // MARK: - HTTP

    /// Chooses address and protocol on the first call. A manual URL's scheme and HTTPS port
    /// take precedence; otherwise HTTPS is detected.
    func baseURL() async throws -> String {
        if let base { return base }
        let target = await pickTarget()
        let h = urlHost(target)
        let b: String
        var ok = false
        switch scheme {
        case "https":
            ok = true
            b = "https://\(h):\(httpsPort)"
        case "http":
            if httpsOnly { throw VapixError.noHTTPS }
            b = "http://\(h):\(port)"
        default:
            ok = await HTTPSProbe.probe(host: target, port: httpsPort)
            if ok {
                b = "https://\(h):\(httpsPort)"
            } else if httpsOnly {
                throw VapixError.noHTTPS
            } else {
                b = "http://\(h):\(port)"
            }
        }
        base = b
        secure = ok
        return b
    }

    /// The address to dial: the candidate that answered last, otherwise the first one whose
    /// port accepts a connection (2 s each, the last one gets the full time). Without
    /// candidates the device's own address.
    private func pickTarget() async -> String {
        guard candidates.count > 1 else { return candidates.first ?? host }
        if let picked, !failedCandidates.contains(picked) { return picked }
        var order = candidates.filter { !failedCandidates.contains($0) }
        if order.isEmpty {
            failedCandidates = []
            order = candidates
        }
        for (i, c) in order.enumerated() {
            let last = i == order.count - 1
            if last { picked = c; return c }
            let p = scheme == "http" ? port : (scheme == "https" ? httpsPort : nil)
            let reachable: Bool
            if let p {
                reachable = await HTTPSProbe.connect(host: c, port: p, tls: false, timeout: 2)
            } else {
                // Protocol still unknown: either port is fine
                async let s = HTTPSProbe.connect(host: c, port: httpsPort, tls: false, timeout: 2)
                async let h = HTTPSProbe.connect(host: c, port: port, tls: false, timeout: 2)
                let (a, b) = await (s, h)
                reachable = a || b
            }
            if reachable { picked = c; return c }
        }
        return host
    }

    /// Sends a request incl. digest/basic authentication. The status code is mapped to errors.
    func request(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil,
                 auth: Bool, timeout: TimeInterval = 8) async throws -> (status: Int, data: Data) {
        let (data, resp) = try await send(method, path, auth: auth, timeout: timeout) { req in
            req.httpBody = body
            if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        }
        try Self.check(resp.statusCode, path)
        return (resp.statusCode, data)
    }

    static func check(_ code: Int, _ path: String) throws {
        switch code {
        case 401: throw VapixError.auth
        case 403: throw VapixError.forbidden
        case 404: throw VapixError.notSupported
        case 400...: throw VapixError.http(status: code, path: path)
        default: break
        }
    }

    /// Performs the request with authentication and returns body and response without
    /// checking the status. `prepare` sets body and headers (called for every attempt).
    /// A candidate address that refuses the connection is skipped once.
    func send(_ method: String, _ path: String, auth: Bool, timeout: TimeInterval = 8,
              prepare: (inout URLRequest) -> Void) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await sendOnce(method, path, auth: auth, timeout: timeout, prepare: prepare)
        } catch let e as URLError where candidates.count > 1 && Self.isConnectFailure(e) {
            if let picked { failedCandidates.insert(picked) }
            picked = nil
            base = nil
            return try await sendOnce(method, path, auth: auth, timeout: timeout, prepare: prepare)
        }
    }

    private func sendOnce(_ method: String, _ path: String, auth: Bool, timeout: TimeInterval,
                          prepare: (inout URLRequest) -> Void) async throws -> (Data, HTTPURLResponse) {
        let base = try await baseURL()
        guard let url = URL(string: base + path) else { throw VapixError.failed(tr(format: "Invalid address %@", base + path)) }

        func once(_ authorization: String?) async throws -> (Data, HTTPURLResponse) {
            var req = URLRequest(url: url, timeoutInterval: timeout)
            req.httpMethod = method
            prepare(&req)
            if let authorization { req.setValue(authorization, forHTTPHeaderField: "Authorization") }
            let (data, resp) = try await VapixSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw VapixError.invalidResponse(path) }
            return (data, http)
        }

        let useAuth = auth && !user.isEmpty
        var authorization: String?
        if useAuth, var ch = challenge {
            authorization = ch.authorization(method: method, uri: path, user: user, password: password)
            challenge = ch
        }
        var (data, resp) = try await once(authorization)
        if resp.statusCode == 401 && useAuth {
            let headers = resp.value(forHTTPHeaderField: "WWW-Authenticate").map { [$0] } ?? []
            guard var ch = AuthChallenge.best(from: headers) else { throw VapixError.auth }
            authorization = ch.authorization(method: method, uri: path, user: user, password: password)
            challenge = ch
            (data, resp) = try await once(authorization)
        }
        return (data, resp)
    }

    /// Authorization header for a request built elsewhere (streams, uploads); primes the
    /// digest challenge with a cheap request if none is known yet.
    func authorizationHeader(method: String, path: String) async throws -> String? {
        guard !user.isEmpty else { return nil }
        if challenge == nil {
            _ = try? await request("GET", "/axis-cgi/pwdgrp.cgi?action=get", auth: true)
        }
        guard var ch = challenge else { return nil }
        let a = ch.authorization(method: method, uri: path, user: user, password: password)
        challenge = ch
        return a
    }

    @discardableResult
    func jsonCall<T: Decodable>(_ cgi: String, _ method: String, params: [String: Any]? = nil,
                                auth: Bool, version: String = "1.0", as: T.Type = Empty.self) async throws -> T? {
        // “context” is optional according to VAPIX, but some firmware (e.g. P3225-VE Mk II)
        // rejects systemready.cgi without it with “Invalid POST data”.
        var req: [String: Any] = ["apiVersion": version, "context": "ip-tool-for-axis", "method": method]
        if let params { req["params"] = params }
        let body = try JSONSerialization.data(withJSONObject: req)
        let data = try await request("POST", "/axis-cgi/" + cgi, body: body, contentType: "application/json",
                                     auth: auth).data
        let env: JSONEnvelope<T>
        do {
            env = try JSONDecoder().decode(JSONEnvelope<T>.self, from: data)
        } catch {
            throw VapixError.invalidResponse(method)
        }
        if let e = env.error {
            throw VapixError.api(method: method, message: e.message ?? "", code: e.code ?? 0)
        }
        return env.data
    }

    /// Reads param.cgi groups; keys without the “root.” prefix.
    func params(_ groups: String) async throws -> [String: String] {
        let data = try await request("GET", "/axis-cgi/param.cgi?action=list&group=" + percentEncode(groups),
                                     auth: true).data
        return parseParamList(text(data))
    }

    func paramUpdate(_ values: [(String, String)]) async throws {
        let data = try await request("GET", "/axis-cgi/param.cgi?" + formEncode([("action", "update")] + values),
                                     auth: true).data
        if containsError(data) { throw VapixError.failed(text(data)) }
    }

    /// Connection dropped during a restart/address change – counts as success. A refused
    /// connection does not: the request never arrived.
    static func isDisconnect(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost, .badServerResponse, .cannotParseResponse].contains(e.code)
    }

    /// The connection could not be established (the request was not sent).
    public static func isConnectFailure(_ e: URLError) -> Bool {
        [.cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .dnsLookupFailed].contains(e.code)
    }

    struct Empty: Decodable {}
}

// MARK: - Helpers

let formType = "application/x-www-form-urlencoded"

/// Response of the JSON APIs: `{"data": …}` or `{"error": {"code": …, "message": …}}`
struct JSONEnvelope<T: Decodable>: Decodable {
    struct APIError: Decodable { var code: Int?; var message: String? }
    var data: T?
    var error: APIError?
}

func nonEmpty(_ s: String?) -> String? { s?.isEmpty == false ? s : nil }
func yesNo(_ b: Bool) -> String { b ? "yes" : "no" }
func text(_ d: Data) -> String { String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
func containsError(_ d: Data) -> Bool { text(d).lowercased().contains("error") }

func isJPEG(_ d: Data) -> Bool { d.count > 3 && d[d.startIndex] == 0xFF && d[d.startIndex + 1] == 0xD8 }

/// param.cgi list (“root.Brand.Brand=AXIS” per line) → keys without “root.”.
func parseParamList(_ s: String) -> [String: String] {
    var p: [String: String] = [:]
    for line in s.split(whereSeparator: \.isNewline) {
        let l = line.trimmingCharacters(in: .whitespaces)
        guard let eq = l.firstIndex(of: "=") else { continue }
        p[String(l[..<eq].trimmingPrefix("root."))] = String(l[l.index(after: eq)...])
    }
    return p
}

private let unreserved = CharacterSet(charactersIn:
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

func percentEncode(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
}

/// Form/query encoding in the given order.
func formEncode(_ pairs: [(String, String)]) -> String {
    pairs.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
}

func formBody(_ pairs: [(String, String)]) -> Data {
    Data(formEncode(pairs).utf8)
}

// MARK: - URLSession

/// Shared session for all devices: no proxy (cameras are local), no cookies, no cache,
/// no stored credentials. Certificates are accepted.
enum VapixSession {
    static let userAgent = "ip-tool-for-axis/\(AppVersion.string)"

    static let shared: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.urlCredentialStorage = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 8
        cfg.httpAdditionalHeaders = ["User-Agent": userAgent]
        return URLSession(configuration: cfg, delegate: TrustAllDelegate(), delegateQueue: nil)
    }()

    final class TrustAllDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let space = challenge.protectionSpace
            if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust {
                return (.useCredential, URLCredential(trust: trust))
            }
            // Do not answer 401 here – VapixClient does that with its own digest auth
            return (.performDefaultHandling, nil)
        }

        // Talk to the device itself only: redirects (e.g. to a login page) are not followed
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url?.host == task.originalRequest?.url?.host ? request : nil
        }
    }
}

// MARK: - HTTPS detection

/// Checks via TLS handshake whether a device speaks HTTPS; the result is cached for
/// `Monitoring.checkInterval` like on Linux.
enum HTTPSProbe {
    private static let ttl: TimeInterval = 10
    private static let cache = OSAllocatedUnfairLock(initialState: [String: (https: Bool, at: Date)]())

    static func probe(host: String, port: Int) async -> Bool {
        let key = "\(host):\(port)"
        if let e = cache.withLock({ $0[key] }), Date().timeIntervalSince(e.at) < ttl {
            return e.https
        }
        let ok = await connect(host: host, port: port, tls: true, timeout: 3)
        if Task.isCancelled { return false } // cancelled – do not cache
        cache.withLock { $0[key] = (ok, Date()) }
        return ok
    }

    static func clearCache() { cache.withLock { $0.removeAll() } }

    /// TCP connect (optionally with TLS handshake, certificate not checked) within `timeout`.
    static func connect(host: String, port: Int, tls: Bool, timeout: TimeInterval) async -> Bool {
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = max(1, Int(timeout.rounded(.up)))
        let params: NWParameters
        if tls {
            let t = NWProtocolTLS.Options()
            sec_protocol_options_set_min_tls_protocol_version(t.securityProtocolOptions, .TLSv12)
            sec_protocol_options_set_verify_block(t.securityProtocolOptions, { _, _, done in done(true) }, .global())
            params = NWParameters(tls: t, tcp: tcp)
        } else {
            params = NWParameters(tls: nil, tcp: tcp)
        }
        params.preferNoProxies = true
        let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: params)
        let done = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                let finish: @Sendable (Bool) -> Void = { ok in
                    let first = done.withLock { d in defer { d = true }; return !d }
                    guard first else { return }
                    conn.cancel()
                    cont.resume(returning: ok)
                }
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready: finish(true)
                    // .waiting = e.g. connection refused; do not wait for a retry
                    case .failed, .cancelled, .waiting: finish(false)
                    default: break
                    }
                }
                conn.start(queue: .global())
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
            }
        } onCancel: {
            conn.cancel()
        }
    }
}
