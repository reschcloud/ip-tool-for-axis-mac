// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Configuration via VAPIX: network, time, NTP, preview, restart, factory defaults.
// Reference: Linux internal/axis/vapix.go

extension VapixClient {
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
            // With DHCP the active value counts, otherwise the configured one; the other one
            // only as fallback (static fields may still hold old or empty entries)
            cfg.gateway = cfg.dhcp ? nonEmpty(v4?.defaultRouter) ?? v4?.staticDefaultRouter ?? ""
                : nonEmpty(v4?.staticDefaultRouter) ?? v4?.defaultRouter ?? ""
        }
        let h = d?.system?.hostname
        cfg.hostnameFromDHCP = h?.useDhcpHostname ?? false
        cfg.hostname = cfg.hostnameFromDHCP ? nonEmpty(h?.hostname) ?? h?.staticHostname ?? ""
            : nonEmpty(h?.staticHostname) ?? h?.hostname ?? ""
        let r = d?.system?.resolver
        cfg.dnsFromDHCP = r?.useDhcpResolverInfo ?? false
        let active = (r?.nameServers ?? []).filter { !$0.isEmpty }
        let configured = (r?.staticNameServers ?? []).filter { !$0.isEmpty }
        cfg.dns = cfg.dnsFromDHCP ? (active.isEmpty ? configured : active) : (configured.isEmpty ? active : configured)
        cfg.ipv6 = await ipv6Enabled()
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
        // Before the IPv4 address: the connection may not survive the change.
        if let on = cfg.ipv6 { try await setIPv6(on) }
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
    func setHostname(_ cfg: NetworkConfig) async throws {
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
    func hostnameApplied(_ cfg: NetworkConfig) async -> Bool {
        if cfg.hostnameFromDHCP { return true }
        guard let got = try? await network() else { return true }
        return got.hostname.caseInsensitiveCompare(cfg.hostname) == .orderedSame
    }

    func setHostnameParam(_ cfg: NetworkConfig) async throws {
        try await paramUpdate([("Network.HostName", cfg.hostname),
                               ("Network.VolatileHostName.ObtainFromDHCP", yesNo(cfg.hostnameFromDHCP))])
    }

    func networkLegacy() async throws -> NetworkConfig {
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
        cfg.ipv6 = await ipv6Enabled()
        return cfg
    }

    func setNetworkLegacy(_ cfg: NetworkConfig) async throws {
        // Host name first and separately so it can be checked before the IP changes
        do {
            try await setHostnameParam(cfg)
        } catch {
            throw VapixError.failed(tr(format: "Host name: %@", error.localizedDescription))
        }
        if !(await hostnameApplied(cfg)) {
            throw VapixError.failed(tr(format: "The device did not apply the host name “%@”", cfg.hostname))
        }
        if let on = cfg.ipv6 { try await setIPv6(on) }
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

    /// Reads the IPv6 switch from the Network.IPv6 group (`nil` = not available).
    func ipv6Enabled() async -> Bool? {
        guard let p = try? await params("Network.IPv6"), let key = ipv6EnableParam(p) else { return nil }
        let v = p[key]!.lowercased()
        return v == "yes" || v == "true" || v == "1"
    }

    /// Switches IPv6 on or off. The parameter name differs between firmware versions;
    /// devices without it report `notSupported`.
    func setIPv6(_ on: Bool) async throws {
        let p = try await params("Network.IPv6")
        guard let key = ipv6EnableParam(p) else {
            throw VapixError.failed(tr("This firmware cannot switch IPv6"))
        }
        do {
            try await paramUpdate([(key, yesNo(on))])
        } catch where !on && Self.isDisconnect(error) {} // disabling IPv6 can cut the connection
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

    func ntpLegacy() async throws -> NTPConfig {
        let p = try await params("Time")
        return NTPConfig(enabled: p["Time.SyncSource"]?.caseInsensitiveCompare("NTP") == .orderedSame,
                         fromDHCP: p["Time.ObtainFromDHCP"] == "yes",
                         servers: (p["Time.NTP.Server"] ?? "").split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init),
                         legacy: true)
    }

    func setNTPLegacy(_ cfg: NTPConfig) async throws {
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

}
