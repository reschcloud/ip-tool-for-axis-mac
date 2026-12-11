// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Batch configuration: plan addresses and host names, check conflicts, CSV plan, run one
// device after another. Reference: Linux internal/axis/batch.go

/// The shared settings of a batch configuration. Empty fields or false mean “don't change”.
public struct BatchSettings: Sendable, Equatable {
    public var user = ""
    public var password = ""
    /// Create the first administrator on devices in factory state
    public var initPassword = false
    /// Image settings, only for devices on which the initial password was just set
    public var setup = InitialSetup()

    public var setNetwork = false
    public var dhcp = false
    /// First address of the range (static)
    public var startIP = ""
    public var prefix = 24
    public var gateway = ""
    /// Empty = don't change the DNS setting (with DHCP: via DHCP)
    public var dns: [String] = []

    /// E.g. “camera-##” (# number, @ last IP octet); empty = don't change
    public var hostnamePattern = ""
    public var firstNumber = 1

    /// Empty = don't change
    public var timeZone = ""
    public var setNTP = false
    public var ntp = NTPConfig()

    /// Order of the IP assignment
    public var order: BatchOrder = .serial

    public init() {}
}

public enum BatchOrder: String, Sendable, CaseIterable {
    case serial, ip, name
}

/// The planned target state of a device.
public struct Assignment: Sendable, Equatable, Identifiable {
    public var device: AxisDevice
    /// New static IPv4 ("" with DHCP or without network change)
    public var ip = ""
    /// New host name ("" = unchanged)
    public var hostname = ""
    /// This device's own, already verified credentials (nil = those from the settings)
    public var credentials: Credentials?
    public var problems: [String] = []

    public init(device: AxisDevice, ip: String = "", hostname: String = "", credentials: Credentials? = nil) {
        self.device = device; self.ip = ip; self.hostname = hostname; self.credentials = credentials
    }

    public var id: String { device.key }
    public var ok: Bool { problems.isEmpty }
}

public enum Batch {
    /// Puts the devices in the order of the IP assignment.
    public static func sort(_ devs: [AxisDevice], by order: BatchOrder) -> [AxisDevice] {
        switch order {
        case .serial: devs.sorted { $0.serial < $1.serial }
        case .ip: devs.sorted { ipLess($0.ip, $1.ip) }
        case .name: devs.sorted { $0.name.lowercased() < $1.name.lowercased() }
        }
    }

    /// Distributes IP addresses and host names to `devs`. `all` are all known devices on the
    /// network (for conflict checks); `devs` may be contained in it.
    public static func plan(_ devs: [AxisDevice], _ s: BatchSettings, all: [AxisDevice]) throws(ConfigError) -> [Assignment] {
        var a = sort(devs, by: s.order).map { Assignment(device: $0) }
        if s.setNetwork && !s.dhcp {
            guard let start = IPAddr(s.startIP.trimmingCharacters(in: .whitespaces)), start.is4 else {
                throw ConfigError(tr(format: "Invalid start IP “%@”", s.startIP))
            }
            guard (1...30).contains(s.prefix) else { throw ConfigError(tr(format: "Invalid prefix /%d", s.prefix)) }
            let pfx = IPPrefix(start, s.prefix)
            let mine = Set(devs.map(\.key))
            var taken = Set(all.filter { !$0.ip.isEmpty && !mine.contains($0.key) }.map(\.ip))
            if !s.gateway.isEmpty { taken.insert(s.gateway) }
            var ip: IPAddr? = start
            for i in a.indices {
                while let cur = ip, pfx.contains(cur), taken.contains(cur.description) || isNetOrBroadcast(cur, pfx) {
                    ip = Manual.next(cur)
                }
                guard let cur = ip, pfx.contains(cur) else {
                    throw ConfigError(tr(format: "The address range from %@/%d is only enough for %d of %d devices",
                                         start.description, s.prefix, i, a.count))
                }
                a[i].ip = cur.description
                ip = Manual.next(cur)
            }
        }
        if !s.hostnamePattern.isEmpty {
            for i in a.indices {
                // no new static address → @ from the current one
                a[i].hostname = expandHostname(s.hostnamePattern, number: s.firstNumber + i,
                                               ip: a[i].ip.isEmpty ? a[i].device.ip : a[i].ip)
            }
        }
        check(&a, s, all: all)
        return a
    }

    static func isNetOrBroadcast(_ ip: IPAddr, _ pfx: IPPrefix) -> Bool {
        guard pfx.bits < 31 else { return false }
        return ip == pfx.addr || ip == Manual.lastAddr(pfx)
    }

    /// Builds a host name from the pattern: `#` sequential number (several # = minimum
    /// digits: ## → 01, 02 …), `@` last octet of the IPv4 address. The rest is fixed text;
    /// upper case, spaces, “_” and umlauts are adjusted.
    public static func expandHostname(_ pattern: String, number: Int, ip: String) -> String {
        var s = pattern.replacing(/#+/) { m in String(format: "%0\(m.output.count)d", number) }
        let octet = IPAddr(ip).flatMap { $0.is4 ? String($0.bytes[3]) : nil } ?? ""
        s = s.replacing("@", with: octet).trimmingCharacters(in: .whitespaces).lowercased()
        for (a, b) in [(" ", "-"), ("_", "-"), ("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")] {
            s = s.replacing(a, with: b)
        }
        return s
    }

    /// A single host name (without domain) per RFC 1123.
    public static func validHostname(_ h: String) -> Bool {
        h.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?/) != nil
    }

    /// Checks the (possibly edited) assignments and sets their problems.
    public static func check(_ a: inout [Assignment], _ s: BatchSettings, all: [AxisDevice]) {
        let pfx = IPAddr(s.startIP.trimmingCharacters(in: .whitespaces)).flatMap { $0.is4 && s.prefix > 0 ? IPPrefix($0, s.prefix) : nil }
        var owner: [String: AxisDevice] = [:]
        for d in all where !d.ip.isEmpty { owner[d.ip] = d }
        let ips = Dictionary(a.map(\.ip).filter { !$0.isEmpty }.map { ($0, 1) }, uniquingKeysWith: +)
        let hosts = Dictionary(a.map(\.hostname).filter { !$0.isEmpty }.map { ($0, 1) }, uniquingKeysWith: +)
        for i in a.indices {
            var p: [String] = []
            if s.setNetwork && !s.dhcp {
                if a[i].ip.isEmpty {
                    p.append(tr("no IP address"))
                } else if let ip = IPAddr(a[i].ip), ip.is4, !a[i].ip.contains(":") {
                    if let pfx, !pfx.contains(ip) {
                        p.append(tr(format: "outside of %@", pfx.description))
                    } else if let pfx, isNetOrBroadcast(ip, pfx) {
                        p.append(tr("network or broadcast address"))
                    }
                    if ip.description == s.gateway { p.append(tr("is the gateway")) }
                    if ips[a[i].ip, default: 0] > 1 { p.append(tr("IP assigned more than once")) }
                    if let o = owner[a[i].ip], o.key != a[i].device.key {
                        p.append(tr(format: "IP currently belongs to %@", deviceLabel(o)))
                    }
                } else {
                    p.append(tr("invalid IP address"))
                }
            }
            if !a[i].hostname.isEmpty {
                if !validHostname(a[i].hostname) {
                    p.append(tr("invalid host name (a–z, 0–9, “-”, max. 63 characters)"))
                } else if hosts[a[i].hostname, default: 0] > 1 {
                    p.append(tr("host name assigned more than once"))
                }
            }
            if a[i].device.needsSetup == true && !s.initPassword {
                p.append(tr("factory state – enable “set initial password”"))
            }
            a[i].problems = p
        }
    }

    static func deviceLabel(_ d: AxisDevice) -> String {
        !d.name.isEmpty ? d.name : !d.serial.isEmpty ? d.serial : d.ip
    }

    /// Does a device already answer at `ip` (TCP 80/443 reachable or actively refused)?
    /// Without an answer the address is considered free.
    public static func addressInUse(_ ip: String) async -> Bool {
        async let a = probe(ip, 80)
        async let b = probe(ip, 443)
        let (x, y) = await (a, b)
        return x || y
    }

    /// Connection accepted or refused (= a host answers), within 0.8 s.
    private static func probe(_ ip: String, _ port: UInt16) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                guard let a = IPAddr(ip) else { return cont.resume(returning: false) }
                let fd = socket(a.is4 ? AF_INET : AF_INET6, SOCK_STREAM, IPPROTO_TCP)
                guard fd >= 0 else { return cont.resume(returning: false) }
                defer { close(fd) }
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                var ss = sockaddrStorage(a, port: port)
                let len = socklen_t(ss.ss_len)
                let r = withUnsafePointer(to: &ss) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) } }
                if r == 0 { return cont.resume(returning: true) }
                if errno == ECONNREFUSED { return cont.resume(returning: true) }
                guard errno == EINPROGRESS else { return cont.resume(returning: false) }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&pfd, 1, 800) > 0 else { return cont.resume(returning: false) }
                var err: Int32 = 0
                var elen = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &elen)
                cont.resume(returning: err == 0 || err == ECONNREFUSED)
            }
        }
    }

    // MARK: - CSV plan

    /// A row of a CSV plan: serial number → IP and/or host name.
    public struct PlanRow: Sendable, Equatable {
        public var serial, ip, hostname: String
    }

    /// Reads a plan with the columns serial number, IP, host name. Separator “;”, “,” or tab;
    /// a header row is optional and may name the columns in any order (English or German).
    public static func parsePlan(_ data: Data) throws(ConfigError) -> [PlanRow] {
        guard data.count <= 1 << 20 else { throw ConfigError(tr("CSV file too large")) }
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() } // BOM from Excel
        let first = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        var sep: Character = ";"
        if first.filter({ $0 == "\t" }).count > first.filter({ $0 == ";" }).count { sep = "\t" }
        else if first.filter({ $0 == "," }).count > first.filter({ $0 == ";" }).count { sep = "," }
        var recs = parseCSV(text, separator: sep).filter { !($0.first?.hasPrefix("#") ?? false) }
        var col = ["serial": 0, "ip": 1, "hostname": 2]
        if let h = recs.first, normMAC(h.joined(separator: " ")).isEmpty {
            col = ["serial": -1, "ip": -1, "hostname": -1]
            for (i, name) in h.enumerated() {
                switch name.trimmingCharacters(in: .whitespaces).lowercased() {
                case "seriennummer", "serial", "serialnumber", "serial number", "sn", "mac", "mac-adresse": col["serial"] = i
                case "ip", "ip-adresse", "ipadresse", "adresse", "address", "ipv4": col["ip"] = i
                case "hostname", "host", "name", "host name": col["hostname"] = i
                default: break
                }
            }
            if col["serial"]! < 0 { throw ConfigError(tr("CSV: column “serial” missing in the header row")) }
            recs.removeFirst()
        }
        func get(_ rec: [String], _ k: String) -> String {
            let i = col[k]!
            return i >= 0 && i < rec.count ? rec[i].trimmingCharacters(in: .whitespaces) : ""
        }
        var rows: [PlanRow] = []
        for (n, rec) in recs.enumerated() where !rec.joined().trimmingCharacters(in: .whitespaces).isEmpty {
            let serial = normMAC(get(rec, "serial"))
            if serial.isEmpty {
                throw ConfigError(tr(format: "CSV line %d: no valid serial number “%@”", n + 1, get(rec, "serial")))
            }
            let ip = String(get(rec, "ip").split(separator: "/").first ?? "")
            rows.append(PlanRow(serial: serial, ip: ip, hostname: get(rec, "hostname").lowercased()))
        }
        if rows.isEmpty { throw ConfigError(tr("The CSV file contains no devices")) }
        return rows
    }

    /// Takes IP and host name from the rows (by serial number) and returns the serial numbers
    /// that don't occur in `a`.
    @discardableResult
    public static func apply(_ rows: [PlanRow], to a: inout [Assignment]) -> [String] {
        var idx: [String: Int] = [:]
        for (i, x) in a.enumerated() { idx[x.device.serial] = i }
        var missing: [String] = []
        for r in rows {
            guard let i = idx[r.serial] else { missing.append(r.serial); continue }
            if !r.ip.isEmpty { a[i].ip = r.ip }
            if !r.hostname.isEmpty { a[i].hostname = r.hostname }
        }
        return missing
    }

    // MARK: - Execution

    /// Progress of one device: the current step, or done (error = nil: successful).
    public struct Event: Sendable, Equatable {
        public var index: Int
        public var step: String
        public var done = false
        public var error: String?
    }

    public struct Result: Sendable, Equatable {
        public var assignment: Assignment
        public var error: String?
    }

    /// Configures the devices one after another. An error on one device doesn't stop the others.
    public static func run(_ a: [Assignment], _ s: BatchSettings, httpsOnly: Bool = false, defaultHTTPSPort: Int = 443,
                           progress: @escaping @Sendable (Event) -> Void) async -> [Result] {
        var res: [Result] = []
        for (i, x) in a.enumerated() {
            if Task.isCancelled {
                res.append(Result(assignment: x, error: tr("Cancelled")))
                progress(Event(index: i, step: "", done: true, error: tr("Cancelled")))
                continue
            }
            var err: String?
            do {
                try await withTimeout(.seconds(60)) {
                    try await configureOne(x, s, httpsOnly: httpsOnly, defaultHTTPSPort: defaultHTTPSPort) { step in
                        progress(Event(index: i, step: step))
                    }
                }
            } catch {
                err = userMessage(for: error, host: x.device.ip)
            }
            res.append(Result(assignment: x, error: err))
            progress(Event(index: i, step: "", done: true, error: err))
        }
        return res
    }

    static func configureOne(_ a: Assignment, _ s: BatchSettings, httpsOnly: Bool, defaultHTTPSPort: Int,
                             step: @escaping @Sendable (String) -> Void) async throws {
        let d = a.device
        guard !d.ip.isEmpty else { throw VapixError.failed(tr("The device has no reachable address")) }
        let anon = d.client(httpsOnly: httpsOnly, defaultHTTPSPort: defaultHTTPSPort)
        let needs: Bool
        do {
            needs = try await anon.needsInitialUser()
        } catch VapixError.setupUnknown {
            needs = false // cannot be determined → log in; fails with noUser if necessary
        } catch {
            throw VapixError.failed(tr(format: "not reachable: %@", userMessage(for: error, host: d.ip)))
        }
        var creds = Credentials(user: s.user, password: s.password)
        if let own = a.credentials, !needs { creds = own }
        if needs {
            guard s.initPassword else { throw VapixError.failed(tr("factory state – no initial password requested")) }
            guard !s.user.isEmpty, !s.password.isEmpty else {
                throw VapixError.failed(tr("factory state – no user/password given for the initial password"))
            }
            step(tr("Initial password"))
            do { try await anon.createInitialUser(s.user, password: s.password) } catch {
                throw VapixError.failed(tr(format: "initial password: %@", error.localizedDescription))
            }
        }
        guard !creds.user.isEmpty, !creds.password.isEmpty else {
            throw VapixError.failed(tr("No credentials for this device"))
        }
        let c = anon.with(user: creds.user, password: creds.password)
        step(tr("Login"))
        do { try await c.checkLogin() } catch {
            throw VapixError.failed(tr(format: "login: %@", error.localizedDescription))
        }
        if needs && !s.setup.isEmpty {
            step(tr("Power frequency/mounting"))
            do { try await c.applyInitialSetup(s.setup) } catch {
                throw VapixError.failed(tr(format: "power line frequency/mounting position: %@", error.localizedDescription))
            }
        }
        if !s.timeZone.isEmpty {
            step(tr("Time zone"))
            do { try await c.setTime(timeZone: s.timeZone) } catch {
                throw VapixError.failed(tr(format: "time zone: %@", error.localizedDescription))
            }
        }
        if s.setNTP {
            step("NTP")
            var n = s.ntp
            if let cur = try? await c.ntp() { n.legacy = cur.legacy }
            do { try await c.setNTP(n) } catch {
                throw VapixError.failed("NTP: " + error.localizedDescription)
            }
        }
        if s.setNetwork || !a.hostname.isEmpty {
            step(tr("Network"))
            var cfg: NetworkConfig
            do { cfg = try await c.network() } catch {
                throw VapixError.failed(tr(format: "reading network: %@", error.localizedDescription))
            }
            if s.setNetwork {
                cfg.dhcp = s.dhcp
                if !s.dhcp {
                    guard !a.ip.isEmpty else { throw VapixError.failed(tr("No IP address planned")) }
                    cfg.address = a.ip
                    cfg.prefix = s.prefix
                    cfg.gateway = s.gateway
                }
                if !s.dns.isEmpty {
                    cfg.dnsFromDHCP = false
                    cfg.dns = s.dns
                } else if s.dhcp {
                    cfg.dnsFromDHCP = true
                }
            }
            if !a.hostname.isEmpty {
                cfg.hostnameFromDHCP = false
                cfg.hostname = a.hostname
            }
            cfg.ipv6 = nil // not part of the batch settings
            do { try await c.setNetwork(cfg) } catch {
                throw VapixError.failed(tr(format: "network: %@", error.localizedDescription))
            }
        }
    }

    /// The log (semicolon-separated, for spreadsheets).
    public static func resultsCSV(_ res: [Result]) -> String {
        var rows = [["Serial", "Model", "Old IP", "New IP", "Hostname", "Result"]]
        for r in res {
            let a = r.assignment
            rows.append([a.device.serial, a.device.model, a.device.ip, a.ip, a.hostname,
                         r.error.map { "Error: " + $0 } ?? "OK"].map(csvSafe))
        }
        return csvLines(rows, separator: ";")
    }
}

/// Runs `op` with a time limit.
func withTimeout<T: Sendable>(_ limit: Duration, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { g in
        g.addTask { try await op() }
        g.addTask {
            try await Task.sleep(for: limit)
            return nil
        }
        defer { g.cancelAll() }
        guard let first = try await g.next(), let v = first else { throw URLError(.timedOut) }
        return v
    }
}

/// Splits CSV text into records (RFC 4180 quoting).
func parseCSV(_ text: String, separator: Character) -> [[String]] {
    var recs: [[String]] = []
    var rec: [String] = []
    var field = ""
    var quoted = false
    var i = text.startIndex
    while i < text.endIndex {
        let c = text[i]
        if quoted {
            if c == "\"" {
                let n = text.index(after: i)
                if n < text.endIndex && text[n] == "\"" { field.append("\""); i = n } else { quoted = false }
            } else {
                field.append(c)
            }
        } else if c == "\"" && field.trimmingCharacters(in: .whitespaces).isEmpty {
            field = ""
            quoted = true
        } else if c == separator {
            rec.append(field); field = ""
        } else if c == "\n" || c == "\r\n" {
            rec.append(field); field = ""
            recs.append(rec); rec = []
        } else if c != "\r" {
            field.append(c)
        }
        i = text.index(after: i)
    }
    if !field.isEmpty || !rec.isEmpty { rec.append(field); recs.append(rec) }
    return recs
}

extension Batch {
    /// Checks the new addresses: does a device already answer there?
    public static func markUsedAddresses(_ a: inout [Assignment]) async {
        let targets = a.indices.filter { !a[$0].ip.isEmpty && a[$0].ip != a[$0].device.ip && a[$0].ok }
        let used = await withTaskGroup(of: (Int, Bool).self) { g in
            for i in targets { let ip = a[i].ip; g.addTask { (i, await addressInUse(ip)) } }
            var out: [Int] = []
            for await (i, u) in g where u { out.append(i) }
            return out
        }
        for i in used { a[i].problems.append(tr("the address already answers (in use?)")) }
    }

    /// Selects devices by serial number or current IP; `nil` entries name what wasn't found.
    public static func pick(_ all: [AxisDevice], _ wanted: [String]) -> (devices: [AxisDevice], missing: [String]) {
        var out: [AxisDevice] = [], missing: [String] = [], seen = Set<String>()
        for w in wanted {
            let serial = normMAC(w)
            guard let d = all.first(where: { (!serial.isEmpty && $0.serial == serial) || $0.ip == w }) else {
                missing.append(w)
                continue
            }
            if seen.insert(d.key).inserted { out.append(d) }
        }
        return (out, missing)
    }

    /// The plan as a table (CLI).
    public static func planTable(_ a: [Assignment]) -> String {
        func dash(_ s: String) -> String { s.isEmpty ? "–" : s }
        let rows = a.enumerated().map { i, x in
            [String(i + 1), x.device.serial, x.device.model, dash(x.device.ip), dash(x.ip), dash(x.hostname),
             x.ok ? "ok" : tr("PROBLEM") + ": " + x.problems.joined(separator: "; ")]
        }
        return formatTable(["#", tr("Serial number").uppercased(), tr("Model").uppercased(), tr("Old IP").uppercased(),
                            tr("New IP").uppercased(), tr("Host name").uppercased(), tr("Note").uppercased()], rows)
    }
}
