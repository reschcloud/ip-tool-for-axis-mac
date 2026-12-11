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
public actor VapixClient {
    public nonisolated let host: String
    /// HTTP port
    public nonisolated let port: Int
    public nonisolated let user: String
    private let password: String
    private let httpsOnly: Bool
    private let httpsPort: Int

    private var base: String?
    private var secure = false
    private var challenge: AuthChallenge?

    /// `user` may be empty (open endpoints only). Change `httpsPort` only in tests.
    public init(host: String, port: Int = 80, user: String = "", password: String = "",
                httpsOnly: Bool = false, httpsPort: Int = 443) {
        self.host = host
        self.port = port == 0 ? 80 : port
        self.user = user
        self.password = password
        self.httpsOnly = httpsOnly
        self.httpsPort = httpsPort
    }

    /// Does the client talk to the device encrypted (HTTPS)?
    public func isSecure() async -> Bool {
        (try? await baseURL()) != nil && secure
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
        // Older firmware: heuristic as in AXIS IP Utility (pwdgrp.cgi open without login)
        do {
            return try await request("GET", "/axis-cgi/pwdgrp.cgi?action=get", auth: false).status == 200
        } catch let e as VapixError where e.isAuth {
            return false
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
            let anon = VapixClient(host: host, port: port, httpsOnly: httpsOnly, httpsPort: httpsPort)
            if (try? await anon.needsInitialUser()) == true { throw VapixError.noUser }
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

    // MARK: - Network

    /// Reads the current network configuration.
    public func network() async throws -> NetworkConfig {
        struct Addr: Decodable { var address: String?; var prefixLength: Int? }
        struct IPv4: Decodable {
            var configurationMode: String?
            var staticDefaultRouter: String?
            var defaultRouter: String?
            var staticAddressConfigurations: [Addr]?
            var addresses: [Addr]?
        }
        struct Dev: Decodable { var name: String?; var IPv4: IPv4? }
        struct Hostname: Decodable { var useDhcpHostname: Bool?; var staticHostname: String?; var hostname: String? }
        struct Resolver: Decodable {
            var useDhcpResolverInfo: Bool?
            var staticNameServers: [String]?
            var nameServers: [String]?
        }
        struct System: Decodable { var hostname: Hostname?; var resolver: Resolver? }
        struct Info: Decodable { var system: System?; var devices: [Dev]? }

        let d: Info?
        do {
            d = try await jsonCall("network_settings.cgi", "getNetworkInfo", auth: true, as: Info.self)
        } catch VapixError.notSupported {
            return try await networkLegacy()
        }
        var cfg = NetworkConfig()
        if let dev = d?.devices?.first {
            if let n = nonEmpty(dev.name) { cfg.deviceName = n }
            let v4 = dev.IPv4
            cfg.dhcp = v4?.configurationMode != "static"
            if !cfg.dhcp, let a = v4?.staticAddressConfigurations?.first {
                cfg.address = a.address ?? ""
                cfg.prefix = a.prefixLength ?? 24
            } else if let a = v4?.addresses?.first(where: { !isLinkLocal($0.address ?? "") }) {
                cfg.address = a.address ?? ""
                cfg.prefix = a.prefixLength ?? 24
            }
            cfg.gateway = nonEmpty(v4?.staticDefaultRouter) ?? v4?.defaultRouter ?? ""
        }
        let h = d?.system?.hostname
        cfg.hostnameFromDHCP = h?.useDhcpHostname ?? false
        cfg.hostname = nonEmpty(h?.staticHostname) ?? h?.hostname ?? ""
        let r = d?.system?.resolver
        cfg.dnsFromDHCP = r?.useDhcpResolverInfo ?? false
        cfg.dns = r?.staticNameServers.flatMap { $0.isEmpty ? nil : $0 } ?? r?.nameServers ?? []
        return cfg
    }

    /// Writes the configuration. The IP comes last because the device may no longer answer
    /// at the old address afterwards.
    public func setNetwork(_ cfg: NetworkConfig) async throws {
        try cfg.validate()
        if cfg.legacy { return try await setNetworkLegacy(cfg) }
        try await setHostname(cfg)
        var res: [String: Any] = ["useDhcpResolverInfo": cfg.dnsFromDHCP]
        if !cfg.dnsFromDHCP { res["staticNameServers"] = cfg.dns }
        try await jsonCall("network_settings.cgi", "setResolverConfiguration", params: res, auth: true)
        var p: [String: Any] = ["deviceName": cfg.deviceName, "configurationMode": "dhcp"]
        if !cfg.dhcp {
            p["configurationMode"] = "static"
            p["staticDefaultRouter"] = cfg.gateway
            p["staticAddressConfigurations"] = [["address": cfg.address, "prefixLength": cfg.prefix]]
        }
        do {
            try await jsonCall("network_settings.cgi", "setIPv4AddressConfiguration", params: p, auth: true)
        } catch where Self.isDisconnect(error) {}
    }

    /// Sets the host name and checks that the device applied it. Some AXIS OS 9 versions
    /// do not know setHostnameConfiguration or ignore it → param.cgi.
    private func setHostname(_ cfg: NetworkConfig) async throws {
        var jsonError: Error?
        do {
            try await jsonCall("network_settings.cgi", "setHostnameConfiguration",
                               params: ["useDhcpHostname": cfg.hostnameFromDHCP, "staticHostname": cfg.hostname],
                               auth: true)
            if await hostnameApplied(cfg) { return }
        } catch let e as VapixError where e.isAuth {
            throw e
        } catch {
            jsonError = error
        }
        do {
            try await setHostnameParam(cfg)
        } catch {
            throw VapixError.failed(tr(format: "Host name: %@", (jsonError ?? error).localizedDescription))
        }
        if !(await hostnameApplied(cfg)) {
            throw VapixError.failed(tr(format: "The device did not apply the host name “%@”", cfg.hostname))
        }
    }

    /// Reads the host name back (not readable = treat as applied).
    private func hostnameApplied(_ cfg: NetworkConfig) async -> Bool {
        if cfg.hostnameFromDHCP { return true }
        guard let got = try? await network() else { return true }
        return got.hostname.caseInsensitiveCompare(cfg.hostname) == .orderedSame
    }

    private func setHostnameParam(_ cfg: NetworkConfig) async throws {
        try await paramUpdate([("Network.HostName", cfg.hostname),
                               ("Network.VolatileHostName.ObtainFromDHCP", yesNo(cfg.hostnameFromDHCP))])
    }

    private func networkLegacy() async throws -> NetworkConfig {
        let p = try await params("Network").reduce(into: [String: String]()) {
            $0[String($1.key.trimmingPrefix("Network."))] = $1.value
        }
        var cfg = NetworkConfig(legacy: true)
        cfg.dhcp = p["BootProto"] != "none"
        cfg.address = p["IPAddress"] ?? ""
        cfg.prefix = (try? parsePrefix(p["SubnetMask"] ?? "")) ?? 0
        cfg.gateway = p["DefaultRouter"] ?? ""
        cfg.hostname = p["HostName"] ?? ""
        cfg.hostnameFromDHCP = p["VolatileHostName.ObtainFromDHCP"] != "no"
        cfg.dnsFromDHCP = p["Resolver.ObtainFromDHCP"] != "no"
        cfg.dns = ["Resolver.NameServer1", "Resolver.NameServer2"].compactMap { nonEmpty(p[$0]) }
        return cfg
    }

    private func setNetworkLegacy(_ cfg: NetworkConfig) async throws {
        // Host name first and separately so it can be checked before the IP changes
        do {
            try await setHostnameParam(cfg)
        } catch {
            throw VapixError.failed(tr(format: "Host name: %@", error.localizedDescription))
        }
        if !(await hostnameApplied(cfg)) {
            throw VapixError.failed(tr(format: "The device did not apply the host name “%@”", cfg.hostname))
        }
        var q = [("Network.Resolver.ObtainFromDHCP", yesNo(cfg.dnsFromDHCP)),
                 ("Network.BootProto", cfg.dhcp ? "dhcp" : "none"),
                 ("Network.Resolver.NameServer1", cfg.dns.first ?? ""),
                 ("Network.Resolver.NameServer2", cfg.dns.dropFirst().first ?? "")]
        if !cfg.dhcp {
            q += [("Network.IPAddress", cfg.address),
                  ("Network.SubnetMask", prefixToMask(cfg.prefix)),
                  ("Network.DefaultRouter", cfg.gateway)]
        }
        do {
            try await paramUpdate(q)
        } catch where Self.isDisconnect(error) {}
    }

    // MARK: - Time

    /// Sets the time zone (IANA, e.g. “Europe/Vienna”) and/or the current time.
    public func setTime(timeZone: String? = nil, syncNow: Bool = false) async throws {
        if let tz = timeZone, !tz.isEmpty {
            try await jsonCall("time.cgi", "setTimeZone", params: ["timeZone": tz], auth: true)
        }
        guard syncNow else { return }
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.timeZone = TimeZone(identifier: "UTC")
        do {
            try await jsonCall("time.cgi", "setDateTime", params: ["dateTime": iso.string(from: now)], auth: true)
        } catch VapixError.notSupported { // older firmware
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "UTC")!
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
            let q = "action=set&year=\(c.year!)&month=\(c.month!)&day=\(c.day!)&hour=\(c.hour!)&minute=\(c.minute!)&second=\(c.second!)"
            _ = try await request("GET", "/axis-cgi/date.cgi?" + q, auth: true)
        }
    }

    // MARK: - NTP

    /// Reads the NTP configuration.
    public func ntp() async throws -> NTPConfig {
        struct Client: Decodable {
            var enabled: Bool?
            var serversSource: String?
            var staticServers: [String]?
            var servers: [String]?
            var synced: Bool?
        }
        // Depending on the firmware the fields are directly in “data” or under “client”.
        struct Info: Decodable {
            var flat: Client
            var client: Client?
            enum K: CodingKey { case client }
            init(from d: Decoder) throws {
                flat = try Client(from: d)
                client = try d.container(keyedBy: K.self).decodeIfPresent(Client.self, forKey: .client)
            }
        }
        let d: Info?
        do {
            d = try await jsonCall("ntp.cgi", "getNTPInfo", auth: true, as: Info.self)
        } catch VapixError.notSupported {
            return try await ntpLegacy()
        }
        let c = d?.client ?? d?.flat
        return NTPConfig(enabled: c?.enabled ?? true,
                         fromDHCP: c?.serversSource?.caseInsensitiveCompare("DHCP") == .orderedSame,
                         servers: c?.staticServers ?? [], active: c?.servers ?? [],
                         synced: c?.synced ?? d?.flat.synced)
    }

    /// Writes the NTP configuration.
    public func setNTP(_ cfg: NTPConfig) async throws {
        try cfg.validate()
        if cfg.legacy { return try await setNTPLegacy(cfg) }
        let p: [String: Any] = ["enabled": cfg.enabled, "serversSource": cfg.fromDHCP ? "DHCP" : "static",
                                "staticServers": cfg.servers]
        do {
            try await jsonCall("ntp.cgi", "setNTPClientConfiguration", params: p, auth: true)
        } catch VapixError.notSupported {
            try await setNTPLegacy(cfg)
        }
    }

    private func ntpLegacy() async throws -> NTPConfig {
        let p = try await params("Time")
        return NTPConfig(enabled: p["Time.SyncSource"]?.caseInsensitiveCompare("NTP") == .orderedSame,
                         fromDHCP: p["Time.ObtainFromDHCP"] == "yes",
                         servers: (p["Time.NTP.Server"] ?? "").split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init),
                         legacy: true)
    }

    private func setNTPLegacy(_ cfg: NTPConfig) async throws {
        var q = [("Time.SyncSource", cfg.enabled ? "NTP" : "None"), ("Time.ObtainFromDHCP", yesNo(cfg.fromDHCP))]
        if let s = cfg.servers.first { q.append(("Time.NTP.Server", s)) } // old firmware knows only one server
        try await paramUpdate(q)
    }

    // MARK: - Preview

    /// Fetches a JPEG still image. `width > 0` requests a matching resolution; if the device
    /// rejects it, the default resolution is used.
    public func snapshot(width: Int = 0) async throws -> Data {
        let path = "/axis-cgi/jpg/image.cgi"
        if width > 0 {
            do {
                let d = try await request("GET", "\(path)?resolution=\(width)x\(width * 9 / 16)", auth: true).data
                if isJPEG(d) { return d }
            } catch let e as VapixError where e.isAuth {
                throw e
            } catch {}
        }
        let d = try await request("GET", path, auth: true).data
        guard isJPEG(d) else {
            throw VapixError.failed(tr("The device returned no image (camera disabled or no video channel?)"))
        }
        return d
    }

    // MARK: - Other

    /// Restarts the device.
    public func restart() async throws {
        do {
            _ = try await request("GET", "/axis-cgi/restart.cgi", auth: true)
        } catch where Self.isDisconnect(error) {}
    }

    /// Factory defaults (users, passwords, all settings) and restart. `keepNetwork` keeps
    /// the IP settings (factorydefault.cgi); otherwise everything is reset
    /// (hardfactorydefault.cgi) – afterwards DHCP or 192.168.0.90.
    public func factoryReset(keepNetwork: Bool) async throws {
        let path = keepNetwork ? "/axis-cgi/factorydefault.cgi" : "/axis-cgi/hardfactorydefault.cgi"
        do {
            _ = try await request("GET", path, auth: true)
        } catch where Self.isDisconnect(error) {}
    }

    // MARK: - HTTP

    /// Chooses the protocol on the first call.
    private func baseURL() async throws -> String {
        if let base { return base }
        let h = host.contains(":") ? "[\(host)]" : host
        let b: String
        let ok = await HTTPSProbe.probe(host: host, port: httpsPort)
        if ok {
            b = "https://\(h):\(httpsPort)"
        } else if httpsOnly {
            throw VapixError.noHTTPS
        } else {
            b = "http://\(h):\(port)"
        }
        base = b
        secure = ok
        return b
    }

    private func request(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil,
                         auth: Bool) async throws -> (status: Int, data: Data) {
        let base = try await baseURL()
        guard let url = URL(string: base + path) else { throw VapixError.failed(tr(format: "Invalid address %@", base + path)) }

        func send(_ authorization: String?) async throws -> (Data, HTTPURLResponse) {
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.httpMethod = method
            req.httpBody = body
            if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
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
        var (data, resp) = try await send(authorization)
        if resp.statusCode == 401 && useAuth {
            let headers = resp.value(forHTTPHeaderField: "WWW-Authenticate").map { [$0] } ?? []
            guard var ch = AuthChallenge.best(from: headers) else { throw VapixError.auth }
            authorization = ch.authorization(method: method, uri: path, user: user, password: password)
            challenge = ch
            (data, resp) = try await send(authorization)
        }
        switch resp.statusCode {
        case 401: throw VapixError.auth
        case 403: throw VapixError.forbidden
        case 404: throw VapixError.notSupported
        case 400...: throw VapixError.http(status: resp.statusCode, path: path)
        default: return (resp.statusCode, data)
        }
    }

    @discardableResult
    private func jsonCall<T: Decodable>(_ cgi: String, _ method: String, params: [String: Any]? = nil,
                                        auth: Bool, as: T.Type = Empty.self) async throws -> T? {
        var req: [String: Any] = ["apiVersion": "1.0", "method": method]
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
    private func params(_ groups: String) async throws -> [String: String] {
        let data = try await request("GET", "/axis-cgi/param.cgi?action=list&group=" + percentEncode(groups),
                                     auth: true).data
        return parseParamList(text(data))
    }

    private func paramUpdate(_ values: [(String, String)]) async throws {
        let data = try await request("GET", "/axis-cgi/param.cgi?" + formEncode([("action", "update")] + values),
                                     auth: true).data
        if containsError(data) { throw VapixError.failed(text(data)) }
    }

    /// Connection dropped during a restart/address change – counts as success.
    static func isDisconnect(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost].contains(e.code)
    }

    struct Empty: Decodable {}
}

// MARK: - Helpers

private let formType = "application/x-www-form-urlencoded"

/// Response of the JSON APIs: `{"data": …}` or `{"error": {"code": …, "message": …}}`
private struct JSONEnvelope<T: Decodable>: Decodable {
    struct APIError: Decodable { var code: Int?; var message: String? }
    var data: T?
    var error: APIError?
}

private func nonEmpty(_ s: String?) -> String? { s?.isEmpty == false ? s : nil }
private func yesNo(_ b: Bool) -> String { b ? "yes" : "no" }
private func text(_ d: Data) -> String { String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
private func containsError(_ d: Data) -> Bool { text(d).lowercased().contains("error") }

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

private func formBody(_ pairs: [(String, String)]) -> Data {
    Data(formEncode(pairs).utf8)
}

// MARK: - URLSession

/// Shared session for all devices: no proxy (cameras are local), no cookies, no cache,
/// no stored credentials. Certificates are accepted.
enum VapixSession {
    static let shared: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.urlCredentialStorage = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 8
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
    }
}

// MARK: - HTTPS detection

/// Checks via TLS handshake whether a device speaks HTTPS; the result is cached for 2 minutes.
enum HTTPSProbe {
    private static let ttl: TimeInterval = 120
    private static let cache = OSAllocatedUnfairLock(initialState: [String: (https: Bool, at: Date)]())

    static func probe(host: String, port: Int) async -> Bool {
        let key = "\(host):\(port)"
        if let e = cache.withLock({ $0[key] }), Date().timeIntervalSince(e.at) < ttl {
            return e.https
        }
        let ok = await handshake(host: host, port: port, timeout: 3)
        if Task.isCancelled { return false } // cancelled – do not cache
        cache.withLock { $0[key] = (ok, Date()) }
        return ok
    }

    static func clearCache() { cache.withLock { $0.removeAll() } }

    private static func handshake(host: String, port: Int, timeout: TimeInterval) async -> Bool {
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) },
                                              .global())
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout)
        let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: NWParameters(tls: tls, tcp: tcp))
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
