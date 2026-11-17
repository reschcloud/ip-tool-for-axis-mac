// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Network
import os

// VAPIX-Zugriff auf ein einzelnes Gerät. Vorlage: axis_ip_tool_linux/internal/axis/vapix.go
// (gleiche Endpunkte, gleiche Rückfälle für alte Firmware, gleiche Fehlerbedeutungen).

/// Fehler beim Zugriff auf ein Gerät.
public enum VapixError: Error, LocalizedError, Equatable, Sendable {
    /// Zugangsdaten fehlen oder sind falsch
    case auth
    /// angemeldet, aber ohne Administratorrechte
    case forbidden
    /// Anmeldung unmöglich: Gerät ist im Werkszustand (zählt auch als Anmeldefehler)
    case noUser
    /// Erstpasswort unmöglich: Gerät hat schon einen Benutzer
    case hasUser
    /// Firmware kennt die (neue) API nicht
    case notSupported
    /// „Nur HTTPS“ ist eingeschaltet, das Gerät spricht aber kein HTTPS
    case noHTTPS
    /// JSON-API meldet einen Fehler
    case api(method: String, message: String, code: Int)
    case http(status: Int, path: String)
    case invalidResponse(String)
    case failed(String)

    /// Anmeldung fehlt, ist falsch oder reicht nicht – „neu anmelden“ anbieten.
    public var isAuth: Bool { self == .auth || self == .forbidden || self == .noUser }

    public var errorDescription: String? {
        switch self {
        case .auth: "Benutzername oder Passwort falsch"
        case .forbidden: "Benutzername oder Passwort falsch (keine Admin-Rechte)"
        case .noUser: "Benutzername oder Passwort falsch: Gerät hat noch keinen Benutzer – zuerst ein Passwort setzen"
        case .hasUser: "Gerät hat bereits einen Benutzer – Passwort nur mit Anmeldung (Weboberfläche) änderbar"
        case .notSupported: "von der Firmware nicht unterstützt"
        case .noHTTPS: "Gerät ist nicht per HTTPS erreichbar (Einstellung „Nur HTTPS“)"
        case let .api(method, message, code): "\(method): \(message) (Code \(code))"
        case let .http(status, path): "HTTP \(status) von \(path)"
        case let .invalidResponse(what): "\(what): ungültige Antwort"
        case let .failed(message): message
        }
    }
}

/// Spricht VAPIX mit einem Gerät – per HTTPS, wenn das Gerät es anbietet, sonst (außer bei
/// „Nur HTTPS“) per HTTP. Selbst ausgestellte Zertifikate werden ohne Prüfung akzeptiert
/// und nicht gemerkt: verschlüsselt, aber kein Schutz gegen einen aktiven Angreifer.
public actor VapixClient {
    public nonisolated let host: String
    /// HTTP-Port
    public nonisolated let port: Int
    public nonisolated let user: String
    private let password: String
    private let httpsOnly: Bool
    private let httpsPort: Int

    private var base: String?
    private var secure = false
    private var challenge: AuthChallenge?

    /// `user` darf leer sein (nur offene Endpunkte). `httpsPort` nur für Tests ändern.
    public init(host: String, port: Int = 80, user: String = "", password: String = "",
                httpsOnly: Bool = false, httpsPort: Int = 443) {
        self.host = host
        self.port = port == 0 ? 80 : port
        self.user = user
        self.password = password
        self.httpsOnly = httpsOnly
        self.httpsPort = httpsPort
    }

    /// Spricht der Client verschlüsselt (HTTPS) mit dem Gerät?
    public func isSecure() async -> Bool {
        (try? await baseURL()) != nil && secure
    }

    // MARK: - Info

    /// Liest Modell, Seriennummer und Firmware. Ohne Zugangsdaten nur die frei lesbaren
    /// Eigenschaften; neuere Firmware sperrt diese, sobald ein Benutzer angelegt ist – dann
    /// wird mit Anmeldung gelesen (ggf. über param.cgi).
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

    /// Gerät im Werkszustand (noch kein Benutzer angelegt)?
    public func needsInitialUser() async throws -> Bool {
        // systemready.cgi meldet den Werkszustand ausdrücklich und braucht keine Anmeldung.
        // Wichtig: AXIS OS 11 beantwortet pwdgrp.cgi auch im Werkszustand mit 401.
        struct Ready: Decodable { var needsetup: String? }
        if let r = try? await jsonCall("systemready.cgi", "systemready", params: ["timeout": 5],
                                       auth: false, as: Ready.self),
           let ns = r.needsetup, ns == "yes" || ns == "no" {
            return ns == "yes"
        }
        try Task.checkCancellation()
        // Ältere Firmware: Heuristik wie in der AXIS IP Utility (pwdgrp.cgi ohne Anmeldung offen)
        do {
            return try await request("GET", "/axis-cgi/pwdgrp.cgi?action=get", auth: false).status == 200
        } catch let e as VapixError where e.isAuth {
            return false
        }
    }

    /// Prüft die Zugangsdaten (Administrator). pwdgrp.cgi verlangt immer eine Admin-Anmeldung –
    /// anders als param.cgi/basicdeviceinfo.cgi, die anonym auch mit falschem Passwort antworten.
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
            // Abgelehnt – liegt es am Passwort oder am Werkszustand?
            let anon = VapixClient(host: host, port: port, httpsOnly: httpsOnly, httpsPort: httpsPort)
            if (try? await anon.needsInitialUser()) == true { throw VapixError.noUser }
            throw e
        }
        if challenge == nil && status == 200 {
            // Ohne Anmeldung beantwortet → Werkszustand, Zugangsdaten nicht prüfbar
            throw VapixError.noUser
        }
    }

    // MARK: - Benutzer

    /// Legt den ersten Administrator an (Werkszustand).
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
        // Ältere Firmware: root existiert schon ohne Passwort → update
        let update = formBody([("action", "update"), ("user", newUser), ("pwd", newPassword)])
        let res = try await request("POST", "/axis-cgi/pwdgrp.cgi", body: update, contentType: formType,
                                    auth: false).data
        if containsError(res) { throw VapixError.failed(text(res)) }
    }

    // MARK: - Netzwerk

    /// Liest die aktuelle Netzwerkkonfiguration.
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

    /// Schreibt die Konfiguration. Die IP kommt zuletzt, weil das Gerät danach unter der
    /// alten Adresse evtl. nicht mehr antwortet.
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

    /// Setzt den Hostnamen und prüft, ob das Gerät ihn übernommen hat. Einige AXIS-OS-9-
    /// Versionen kennen setHostnameConfiguration nicht oder ignorieren es → param.cgi.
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
            throw VapixError.failed("Hostname: \((jsonError ?? error).localizedDescription)")
        }
        if !(await hostnameApplied(cfg)) {
            throw VapixError.failed("Gerät hat den Hostnamen „\(cfg.hostname)“ nicht übernommen")
        }
    }

    /// Liest den Hostnamen zurück (nicht lesbar = als übernommen werten).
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
        // Hostname zuerst und einzeln, damit er geprüft werden kann, bevor sich die IP ändert
        do {
            try await setHostnameParam(cfg)
        } catch {
            throw VapixError.failed("Hostname: \(error.localizedDescription)")
        }
        if !(await hostnameApplied(cfg)) {
            throw VapixError.failed("Gerät hat den Hostnamen „\(cfg.hostname)“ nicht übernommen")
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

    // MARK: - Zeit

    /// Setzt Zeitzone (IANA, z. B. „Europe/Vienna“) und/oder die aktuelle Uhrzeit.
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
        } catch VapixError.notSupported { // ältere Firmware
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "UTC")!
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
            let q = "action=set&year=\(c.year!)&month=\(c.month!)&day=\(c.day!)&hour=\(c.hour!)&minute=\(c.minute!)&second=\(c.second!)"
            _ = try await request("GET", "/axis-cgi/date.cgi?" + q, auth: true)
        }
    }

    // MARK: - NTP

    /// Liest die NTP-Konfiguration.
    public func ntp() async throws -> NTPConfig {
        struct Client: Decodable {
            var enabled: Bool?
            var serversSource: String?
            var staticServers: [String]?
            var servers: [String]?
            var synced: Bool?
        }
        // Je nach Firmware liegen die Felder direkt in „data“ oder unter „client“.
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

    /// Schreibt die NTP-Konfiguration.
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
        if let s = cfg.servers.first { q.append(("Time.NTP.Server", s)) } // alte Firmware kennt nur einen Server
        try await paramUpdate(q)
    }

    // MARK: - Vorschau

    /// Holt ein JPEG-Standbild. `width > 0` fordert eine passende Auflösung an; lehnt das Gerät
    /// sie ab, kommt die Standardauflösung.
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
            throw VapixError.failed("Gerät lieferte kein Bild (Kamera deaktiviert oder kein Videokanal?)")
        }
        return d
    }

    // MARK: - Sonstiges

    /// Startet das Gerät neu.
    public func restart() async throws {
        do {
            _ = try await request("GET", "/axis-cgi/restart.cgi", auth: true)
        } catch where Self.isDisconnect(error) {}
    }

    /// Werkseinstellungen (Benutzer, Passwörter, alle Einstellungen) und Neustart.
    /// `keepNetwork` behält die IP-Einstellungen (factorydefault.cgi); sonst wird alles
    /// zurückgesetzt (hardfactorydefault.cgi) – danach DHCP bzw. 192.168.0.90.
    public func factoryReset(keepNetwork: Bool) async throws {
        let path = keepNetwork ? "/axis-cgi/factorydefault.cgi" : "/axis-cgi/hardfactorydefault.cgi"
        do {
            _ = try await request("GET", path, auth: true)
        } catch where Self.isDisconnect(error) {}
    }

    // MARK: - HTTP

    /// Wählt beim ersten Aufruf das Protokoll.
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
        guard let url = URL(string: base + path) else { throw VapixError.failed("ungültige Adresse \(base + path)") }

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

    /// Liest param.cgi-Gruppen; Schlüssel ohne „root.“-Präfix.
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

    /// Verbindung während eines Neustarts/Adresswechsels abgerissen – gilt als Erfolg.
    static func isDisconnect(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost].contains(e.code)
    }

    struct Empty: Decodable {}
}

// MARK: - Hilfsfunktionen

private let formType = "application/x-www-form-urlencoded"

/// Antwort der JSON-APIs: `{"data": …}` oder `{"error": {"code": …, "message": …}}`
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

/// param.cgi-Liste („root.Brand.Brand=AXIS“ je Zeile) → Schlüssel ohne „root.“.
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

/// Formular-/Query-Kodierung in der angegebenen Reihenfolge.
func formEncode(_ pairs: [(String, String)]) -> String {
    pairs.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
}

private func formBody(_ pairs: [(String, String)]) -> Data {
    Data(formEncode(pairs).utf8)
}

// MARK: - URLSession

/// Gemeinsame Sitzung für alle Geräte: kein Proxy (Kameras sind lokal), keine Cookies,
/// kein Zwischenspeicher, keine gespeicherten Zugangsdaten. Zertifikate werden akzeptiert.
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
            // 401 nicht selbst beantworten – das erledigt VapixClient mit eigener Digest-Auth
            return (.performDefaultHandling, nil)
        }
    }
}

// MARK: - HTTPS-Erkennung

/// Prüft per TLS-Handshake, ob ein Gerät HTTPS spricht; Ergebnis 2 Minuten gemerkt.
enum HTTPSProbe {
    private static let ttl: TimeInterval = 120
    private static let cache = OSAllocatedUnfairLock(initialState: [String: (https: Bool, at: Date)]())

    static func probe(host: String, port: Int) async -> Bool {
        let key = "\(host):\(port)"
        if let e = cache.withLock({ $0[key] }), Date().timeIntervalSince(e.at) < ttl {
            return e.https
        }
        let ok = await handshake(host: host, port: port, timeout: 3)
        if Task.isCancelled { return false } // abgebrochen – nichts merken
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
                    // .waiting = z. B. Verbindung abgelehnt; nicht auf Wiederholung warten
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
