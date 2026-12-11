// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import CryptoKit
import Foundation

// Firmware from axis.com: catalog from the public listings under /ftp/pub_soft/{MPQT,PACS}/,
// SHA-256 checked download (needs the My Axis session cookie), upgrade via
// firmwaremanagement.cgi. Reference: Linux internal/axis/firmware.go and fwmgr.go

public enum MyAxis {
    public static let cookie = "axis_connect_session_sid"
    public static let loginURL = URL(string: "https://www.axis.com/my-axis/login?axis_destination=https%3A%2F%2Fwww.axis.com%2Fftp%2Fpub_soft%2F")!
    /// Only change in tests
    nonisolated(unsafe) public static var site = "https://www.axis.com"
}

/// An AXIS OS version (“11.11.73”).
public struct FWVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let parts: [Int]

    static let ltsTracks: [[Int]: String] = [
        [12, 11]: "LTS 2026", [11, 11]: "LTS 2024", [10, 12]: "LTS 2022",
        [9, 80]: "LTS 2020", [8, 40]: "LTS 2018", [6, 50]: "LTS 2016",
    ]

    public init?(_ s: String) {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("v") { t.removeFirst() }
        let p = t.split(whereSeparator: { $0 == "." || $0 == "_" }).map { Int($0) }
        guard (2...5).contains(p.count), p.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        parts = p.map { $0! }
    }

    func part(_ i: Int) -> Int { i < parts.count ? parts[i] : 0 }
    public var description: String { parts.map(String.init).joined(separator: ".") }
    public var track: [Int] { [part(0), part(1)] }
    public var isLTS: Bool { Self.ltsTracks[track] != nil }
    public var trackName: String {
        if let n = Self.ltsTracks[track] { return "\(n) (\(track[0]).\(track[1]))" }
        return tr(format: "AXIS OS %d (active)", track[0])
    }

    public static func < (a: FWVersion, b: FWVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) where a.part(i) != b.part(i) { return a.part(i) < b.part(i) }
        return false
    }
    public static func == (a: FWVersion, b: FWVersion) -> Bool { !(a < b) && !(b < a) }
    public func hash(into h: inout Hasher) { h.combine(description) }
}

/// A product folder on axis.com.
public struct FirmwareProduct: Sendable, Equatable {
    /// MPQT or PACS
    public var source: String
    /// e.g. P3225-VE_Mk_II
    public var folder: String
    var path: String { "/ftp/pub_soft/\(source)/\(folder)/" }
}

public struct FirmwareFile: Sendable, Equatable {
    public var product: FirmwareProduct
    public var version: FWVersion
    public var name: String
    public var url: URL
    /// Approximate (the listing rounds)
    public var size: Int64
    public var sha256: String
}

/// A suggested update: “Current track”, “Latest LTS”, “Latest” (combined if equal).
public struct FirmwareChoice: Sendable, Equatable {
    public var labels: [String]
    public var version: FWVersion
    public var label: String { labels.map { tr($0) }.joined(separator: " · ") }
}

public enum FirmwareError: Error, LocalizedError, Equatable {
    /// A download needs a My Axis sign-in
    case myAxisLogin
    public var errorDescription: String? { tr("Sign in with your Axis account (My Axis) to download firmware") }
}

/// Newer versions to offer: the newest of the current track (LTS stays on major.minor, active
/// track on the major version), the newest LTS, the newest overall – only those newer than
/// `current`.
public func firmwareChoices(current: FWVersion?, versions: [FWVersion]) -> [FirmwareChoice] {
    let sorted = versions.sorted(by: >)
    var out: [FirmwareChoice] = []
    func add(_ label: String, _ pick: (FWVersion) -> Bool) {
        guard let v = sorted.first(where: pick) else { return }
        if let i = out.firstIndex(where: { $0.version == v }) { out[i].labels.append(label) } else {
            out.append(FirmwareChoice(labels: [label], version: v))
        }
    }
    if let c = current {
        if c.isLTS { add("Current track") { $0.track == c.track } } else { add("Current track") { $0.part(0) == c.part(0) } }
    }
    add("Latest LTS") { $0.isLTS }
    add("Latest") { _ in true }
    guard let c = current else { return out }
    return out.filter { $0.version > c }
}

/// The public firmware listings of axis.com, cached for 30 minutes.
public actor FirmwareCatalog {
    public static let shared = FirmwareCatalog()

    struct Entry: Sendable, Equatable {
        var name: String
        var dir: Bool
        var size: Int64 = 0
        var sha256 = ""
    }

    private var cache: [String: (entries: [Entry], at: Date)] = [:]
    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpAdditionalHeaders = ["User-Agent": VapixSession.userAgent]
        session = URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
    }

    /// axis.com redirects missing pages to “Page not found” and downloads without sign-in to
    /// the login – redirects are never followed.
    final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    func list(_ path: String) async throws -> [Entry] {
        if let c = cache[path], Date().timeIntervalSince(c.at) < 1800 { return c.entries }
        guard let url = URL(string: MyAxis.site + path) else { return [] }
        let (data, resp) = try await session.data(from: url)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        var entries: [Entry] = []
        switch code {
        case 200: entries = parseListing(String(decoding: data, as: UTF8.self))
        case 404, 410, 300..<400: break // missing
        default: throw VapixError.failed(tr(format: "axis.com: HTTP %d for %@", code, path))
        }
        cache[path] = (entries, Date())
        return entries
    }

    /// The product folder for the models (product number first, then the full name): exact
    /// match of the normalized name, otherwise the longest folder that is a prefix.
    public func findProduct(_ models: [String]) async throws -> FirmwareProduct? {
        var all: [(FirmwareProduct, String)] = []
        for src in ["MPQT", "PACS"] {
            for e in try await list("/ftp/pub_soft/\(src)/") where e.dir {
                all.append((FirmwareProduct(source: src, folder: e.name), normModel(e.name)))
            }
        }
        for m in models {
            let n = normModel(m)
            if !n.isEmpty, let f = all.first(where: { $0.1 == n }) { return f.0 }
        }
        var best: (FirmwareProduct, String)?
        for m in models {
            let n = normModel(m)
            for f in all where f.1.count >= 4 && n.hasPrefix(f.1) && f.1.count > (best?.1.count ?? 0) { best = f }
        }
        return best?.0
    }

    /// Versions of a product, newest first.
    public func versions(_ p: FirmwareProduct) async throws -> [FWVersion] {
        try await list(p.path).compactMap { e in
            guard e.dir, let v = FWVersion(e.name), v.part(0) >= 5 else { return nil }
            return v
        }.sorted(by: >)
    }

    /// The firmware file of a version.
    public func file(_ p: FirmwareProduct, _ v: FWVersion) async throws -> FirmwareFile {
        let dir = p.path + v.description.replacing(".", with: "_") + "/"
        for e in try await list(dir) where !e.dir && e.name.lowercased().hasSuffix(".bin") && !e.sha256.isEmpty && e.size >= 1 << 20 {
            if let url = URL(string: MyAxis.site + dir + e.name) {
                return FirmwareFile(product: p, version: v, name: e.name, url: url, size: e.size, sha256: e.sha256)
            }
        }
        throw VapixError.failed(tr(format: "No firmware file for %@ %@ on axis.com", p.folder, v.description))
    }

    /// Newer versions for a device (`nil` product = model not on axis.com).
    public func choices(models: [String], firmware: String) async throws -> (FirmwareProduct?, [FirmwareChoice]) {
        guard let p = try await findProduct(models) else { return (nil, []) }
        return (p, firmwareChoices(current: FWVersion(firmware), versions: try await versions(p)))
    }

    /// Checks that a My Axis session allows downloads.
    public func checkSession(_ value: String) async throws {
        guard validCookieValue(value), let url = URL(string: MyAxis.site + "/ftp/pub_soft/MPQT/P3225-VE_Mk_II/latest/P3225-VE_Mk_II.bin")
        else { throw FirmwareError.myAxisLogin }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.setValue("\(MyAxis.cookie)=\(value)", forHTTPHeaderField: "Cookie")
        let (_, resp) = try await session.data(for: req)
        guard let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else {
            throw FirmwareError.myAxisLogin
        }
    }

    /// Downloads a file into the cache (by SHA-256) and returns its path; a cached file
    /// with the right checksum is used directly.
    public func download(_ f: FirmwareFile, session value: String,
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        let dir = firmwareCacheDir().appending(path: f.sha256)
        let dst = dir.appending(path: (f.name as NSString).lastPathComponent)
        if (try? fileSHA256(dst)) == f.sha256 { return dst }
        guard validCookieValue(value) else { throw FirmwareError.myAxisLogin }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var req = URLRequest(url: f.url)
        req.setValue("\(MyAxis.cookie)=\(value)", forHTTPHeaderField: "Cookie")
        req.timeoutInterval = 60
        let (bytes, resp) = try await session.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 || (300..<400).contains(code) { throw FirmwareError.myAxisLogin }
        guard code == 200 else { throw VapixError.failed(tr(format: "Download: HTTP %d", code)) }
        let total = resp.expectedContentLength > 0 ? resp.expectedContentLength : f.size
        let limit = f.size + f.size / 50 + 1 << 20 // the listing size is rounded
        let tmp = dir.appending(path: ".part-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let h = try FileHandle(forWritingTo: tmp)
        var hasher = SHA256()
        var done: Int64 = 0
        var buf = Data()
        buf.reserveCapacity(256 << 10)
        var last = Date.distantPast
        func flush() throws {
            try h.write(contentsOf: buf)
            hasher.update(data: buf)
            done += Int64(buf.count)
            buf.removeAll(keepingCapacity: true)
            if done > limit { throw VapixError.failed(tr("Download: the file is larger than announced on axis.com")) }
            if Date().timeIntervalSince(last) > 0.2 { last = Date(); progress(done, total) }
        }
        do {
            for try await b in bytes {
                buf.append(b)
                if buf.count >= 256 << 10 { try flush() }
            }
            try flush()
            try h.close()
        } catch {
            try? h.close()
            throw error
        }
        progress(done, total)
        guard hasher.finalize().hex == f.sha256 else {
            throw VapixError.failed(tr("The download does not match the SHA-256 checksum from axis.com – nothing was changed"))
        }
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.moveItem(at: tmp, to: dst)
        return dst
    }
}

/// Entries of an axis.com directory listing (rows with link, size and SHA-256).
func parseListing(_ page: String) -> [FirmwareCatalog.Entry] {
    var out: [FirmwareCatalog.Entry] = []
    for row in page.matches(of: /(?s)<tr>(.*?)<\/tr>/) {
        let r = String(row.output.1)
        guard let a = r.firstMatch(of: /<a href="([^"]*)">([^<]*)<\/a>/) else { continue }
        var name = htmlUnescape(String(a.output.2))
        let dir = name.hasSuffix("/")
        if dir { name.removeLast() }
        guard name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.-]{0,99}/) != nil else { continue } // “Parent Directory”
        var e = FirmwareCatalog.Entry(name: name, dir: dir)
        if let s = r.firstMatch(of: /<td class="size">([^<]*)<\/td>/) { e.size = parseSize(String(s.output.1)) }
        if let s = r.firstMatch(of: /<td class="sha256">([0-9a-fA-F]{64})<\/td>/) { e.sha256 = s.output.1.lowercased() }
        out.append(e)
    }
    return out
}

func htmlUnescape(_ s: String) -> String {
    s.replacing("&amp;", with: "&").replacing("&lt;", with: "<").replacing("&gt;", with: ">")
        .replacing("&quot;", with: "\"").replacing("&#39;", with: "'")
}

/// “55.6M” → bytes.
func parseSize(_ s: String) -> Int64 {
    var t = s.trimmingCharacters(in: .whitespaces)
    var mult = 1.0
    if let l = t.last, let m = ["K": 1024.0, "M": 1048576.0, "G": 1073741824.0][String(l)] {
        mult = m
        t.removeLast()
    }
    return Int64((Double(t) ?? 0) * mult)
}

/// Lower case letters and digits, without a leading “AXIS ”.
func normModel(_ s: String) -> String {
    var t = s.trimmingCharacters(in: .whitespaces)
    if t.count > 5 && t.prefix(5).lowercased() == "axis " { t = String(t.dropFirst(5)) }
    return String(t.lowercased().filter { ($0.isASCII && $0.isLetter) || ($0.isASCII && $0.isNumber) })
}

func validCookieValue(_ s: String) -> Bool {
    !s.isEmpty && s.count <= 4096 && s.unicodeScalars.allSatisfy { $0.value > 32 && $0.value <= 126 && !";,\"\\".unicodeScalars.contains($0) }
}

func fileSHA256(_ url: URL) throws -> String {
    let h = try FileHandle(forReadingFrom: url)
    defer { try? h.close() }
    var hasher = SHA256()
    while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { hasher.update(data: d) }
    return hasher.finalize().hex
}

/// ~/Library/Caches/ip-tool-for-axis/firmware
nonisolated(unsafe) var firmwareCacheOverride: URL?

public func firmwareCacheDir() -> URL {
    if let o = firmwareCacheOverride { return o }
    return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "ip-tool-for-axis/firmware")
}

// MARK: - My Axis session

/// The My Axis session cookie: stored with mode 0600 in Application Support (shared by app
/// and CLI) or given via $AXIS_MYAXIS_SESSION.
public struct MyAxisSession: Codable, Sendable, Equatable {
    public var value: String
    public var expires: Date?
    public var savedAt: Date?

    public init(value: String, expires: Date? = nil) { self.value = value; self.expires = expires }

    static var path: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "ip-tool-for-axis/myaxis-session.json")
    }

    public static func load() -> MyAxisSession? {
        if var v = ProcessInfo.processInfo.environment["AXIS_MYAXIS_SESSION"]?.trimmingCharacters(in: .whitespaces), !v.isEmpty {
            if v.hasPrefix(MyAxis.cookie + "=") { v.removeFirst(MyAxis.cookie.count + 1) }
            return validCookieValue(v) ? MyAxisSession(value: v) : nil
        }
        guard let data = try? Data(contentsOf: path) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let s = try? dec.decode(MyAxisSession.self, from: data), validCookieValue(s.value),
              s.expires.map({ $0 > Date() }) ?? true else { return nil }
        return s
    }

    public func save() throws {
        var s = self
        s.savedAt = Date()
        let dir = Self.path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = .prettyPrinted
        let tmp = dir.appending(path: "myaxis-session.json.tmp")
        FileManager.default.createFile(atPath: tmp.path, contents: try enc.encode(s), attributes: [.posixPermissions: 0o600])
        _ = try FileManager.default.replaceItemAt(Self.path, withItemAt: tmp)
    }

    public static func forget() {
        try? FileManager.default.removeItem(at: path)
    }
}

// MARK: - Upgrade (firmwaremanagement.cgi)

/// Settings after the update.
public enum FactoryDefaultMode: String, Sendable, CaseIterable {
    case none, soft, hard
}

public enum UpgradeStage: Sendable, Equatable { case installing, restarting, done }

extension VapixClient {
    /// The firmware management API (status); `notSupported` on old firmware.
    public func firmwareStatus() async throws -> [String: String] {
        struct S: Decodable { var activeFirmwareVersion: String? }
        let s = try await jsonCall("firmwaremanagement.cgi", "status", auth: true, as: S.self)
        return ["active": s?.activeFirmwareVersion ?? ""]
    }

    /// Uploads a firmware file (multipart: json + file) and returns the new version. The
    /// device verifies the signature before installing.
    public func upgradeFirmware(_ file: URL, factoryDefault: FactoryDefaultMode = .none,
                                progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> String {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size >= 1 << 20, size <= 2 << 30 else {
            throw VapixError.failed(tr(format: "%@ does not look like a firmware file (size)", file.lastPathComponent))
        }
        do {
            _ = try await firmwareStatus() // also primes the digest challenge
        } catch VapixError.notSupported {
            throw VapixError.failed(tr("The firmware upgrade API (firmwaremanagement.cgi) is not supported by this firmware"))
        }
        // The multipart body goes into a temporary file: URLSession uploads it from disk.
        let boundary = "iptoolforaxis-\(UUID().uuidString)"
        let json = try JSONSerialization.data(withJSONObject: ["apiVersion": "1.0", "context": "ip-tool-for-axis",
                                                               "method": "upgrade",
                                                               "params": ["factoryDefaultMode": factoryDefault.rawValue]])
        let name = file.lastPathComponent.map { $0 == "\"" || $0 == "\\" || $0.asciiValue.map { $0 < 32 } == true ? "_" : String($0) }.joined()
        var head = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"json\"\r\nContent-Type: application/json\r\n\r\n".utf8)
        head += json
        head += Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        let tail = Data("\r\n--\(boundary)--\r\n".utf8)
        let body = FileManager.default.temporaryDirectory.appending(path: "fw-upload-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: body.path, contents: head)
        defer { try? FileManager.default.removeItem(at: body) }
        let out = try FileHandle(forWritingTo: body)
        try out.seekToEnd()
        let input = try FileHandle(forReadingFrom: file)
        while let d = try input.read(upToCount: 4 << 20), !d.isEmpty { try out.write(contentsOf: d) }
        try input.close()
        try out.write(contentsOf: tail)
        try out.close()

        let path = "/axis-cgi/firmwaremanagement.cgi"
        let base = try await baseURL()
        guard let url = URL(string: base + path) else { throw VapixError.failed(tr(format: "Invalid address %@", base + path)) }
        var data = Data()
        var status = 0
        for attempt in 0..<2 {
            var req = URLRequest(url: url, timeoutInterval: 120)
            req.httpMethod = "POST"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            if let a = try await authorizationHeader(method: "POST", path: path) { req.setValue(a, forHTTPHeaderField: "Authorization") }
            (data, status) = try await Uploader.upload(req, from: body, progress: progress)
            if status == 401 && attempt == 0 { resetChallenge(); continue }
            break
        }
        try Self.check(status, "firmwaremanagement.cgi")
        let env = try? JSONDecoder().decode(JSONEnvelope<[String: String]>.self, from: data)
        if let e = env?.error { throw VapixError.api(method: "upgrade", message: e.message ?? "", code: e.code ?? 0) }
        guard let env else { throw VapixError.invalidResponse("upgrade") }
        return env.data?["firmwareVersion"] ?? ""
    }

    /// Waits until the device runs `want` (or, without it, another version than `old`).
    public func waitForUpgrade(old: String, want: String, stage: @escaping @Sendable (UpgradeStage) -> Void) async throws {
        var wentOffline = false
        var last: UpgradeStage?
        func report(_ s: UpgradeStage) { if s != last { last = s; stage(s) } }
        report(.installing)
        let deadline = Date().addingTimeInterval(20 * 60)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(5))
            let info: AxisDevice
            do {
                info = try await withTimeout(.seconds(6)) { try await self.basicInfo() }
            } catch {
                wentOffline = true
                report(.restarting)
                resetBase()
                continue
            }
            if (!want.isEmpty && info.firmware == want) || (want.isEmpty && wentOffline && info.firmware != old) {
                report(.done)
                return
            }
            if wentOffline {
                if info.firmware == old {
                    throw VapixError.failed(tr(format: "The device restarted with the old firmware %@ (rolled back?)", old))
                }
                throw VapixError.failed(tr(format: "The device restarted with firmware %@ instead of %@", info.firmware, want))
            }
            report(.installing)
        }
        throw VapixError.failed(wentOffline ? tr("The device did not come back within 20 minutes")
                                : tr("The device did not restart within 20 minutes"))
    }

    func resetBase() {
        base = nil
        picked = nil
    }
}

/// One upload from a file with progress.
final class Uploader: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private let progress: @Sendable (Int64, Int64) -> Void
    private var data = Data()
    private var cont: CheckedContinuation<(Data, Int), Error>?

    private init(_ progress: @escaping @Sendable (Int64, Int64) -> Void) { self.progress = progress }

    static func upload(_ req: URLRequest, from file: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> (Data, Int) {
        let u = Uploader(progress)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 30 * 60
        cfg.httpAdditionalHeaders = ["User-Agent": VapixSession.userAgent]
        let s = URLSession(configuration: cfg, delegate: u, delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                u.cont = c
                s.uploadTask(with: req, fromFile: file).resume()
            }
        } onCancel: {
            s.invalidateAndCancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        progress(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) { data.append(d) }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { cont?.resume(throwing: error) } else {
            cont?.resume(returning: (data, (task.response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        cont = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.performDefaultHandling, nil)
    }
}
