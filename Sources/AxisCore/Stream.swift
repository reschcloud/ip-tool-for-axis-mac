// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import os

// Live image as MJPEG (axis-cgi/mjpg/video.cgi). Reference: Linux internal/axis/stream.go

/// Selects the MJPEG stream. 0 = device default.
public struct StreamOptions: Sendable, Equatable {
    /// Requested width; the height follows 16:9. Rejected → default resolution
    public var width = 0
    /// Maximum frame rate
    public var fps = 0
    public init(width: Int = 0, fps: Int = 0) { self.width = width; self.fps = fps }
}

/// Splits a multipart/x-mixed-replace body into JPEG frames. Unlike a generic multipart
/// parser it uses the Content-Length of each part (Axis always sends it), so a frame is
/// delivered as soon as it is complete – not only when the next one starts.
public struct MJPEGParser: Sendable {
    static let maxFrame = 16 << 20
    private let delim: [UInt8]
    private var buf: [UInt8] = []
    private enum State { case boundary, headers, body(Int?) }
    private var state = State.boundary
    private var length: Int?

    /// `contentType` of the response; `nil` if it is not a multipart type with a boundary.
    public init?(contentType: String) {
        let parts = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let mt = parts.first, mt.lowercased().hasPrefix("multipart/"),
              var b = parts.dropFirst().first(where: { $0.lowercased().hasPrefix("boundary=") })?.dropFirst(9)
        else { return nil }
        if b.hasPrefix("\"") && b.hasSuffix("\"") && b.count >= 2 { b = b.dropFirst().dropLast() }
        // some firmware writes the boundary with leading dashes in the header too
        while b.hasPrefix("-") { b = b.dropFirst() }
        guard !b.isEmpty else { return nil }
        delim = Array(("--" + b).utf8)
    }

    /// Adds received bytes and returns the JPEG frames completed by them.
    public mutating func feed(_ data: Data) throws -> [Data] {
        buf.append(contentsOf: data)
        var frames: [Data] = []
        var pos = 0
        defer { buf.removeFirst(pos) }
        while true {
            switch state {
            case .boundary:
                guard let nl = buf[pos...].firstIndex(of: 0x0a) else {
                    if buf.count - pos > 1 << 20 { pos = buf.count } // garbage without line end
                    return frames
                }
                let line = buf[pos..<nl]
                pos = nl + 1
                if trimmed(line).starts(with: delim) { state = .headers; length = nil }
            case .headers:
                guard let nl = buf[pos...].firstIndex(of: 0x0a) else { return frames }
                let line = String(decoding: trimmed(buf[pos..<nl]), as: UTF8.self)
                pos = nl + 1
                if line.isEmpty {
                    state = .body(length)
                } else if let c = line.firstIndex(of: ":"),
                          line[..<c].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                    length = Int(line[line.index(after: c)...].trimmingCharacters(in: .whitespaces))
                }
            case let .body(len?) where len >= 0 && len <= Self.maxFrame:
                guard buf.count - pos >= len else { return frames }
                let d = Data(buf[pos..<pos + len])
                pos += len
                if isJPEG(d) { frames.append(d) }
                state = .boundary
            case .body:
                // No length: up to the next boundary
                let marker = [0x0d, 0x0a] + delim
                guard let r = find(marker, from: pos) else {
                    if buf.count - pos > Self.maxFrame { throw VapixError.failed(tr("Stream frame too large")) }
                    return frames
                }
                let d = Data(buf[pos..<r])
                pos = r + 2 // the boundary line follows
                if isJPEG(d) { frames.append(d) }
                state = .boundary
            }
        }
    }

    private func trimmed(_ s: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var s = s
        while let f = s.first, f == 0x20 || f == 0x09 || f == 0x0d || f == 0x0a { s = s.dropFirst() }
        while let l = s.last, l == 0x20 || l == 0x09 || l == 0x0d || l == 0x0a { s = s.dropLast() }
        return s
    }

    private func find(_ needle: [UInt8], from: Int) -> Int? {
        guard buf.count - from >= needle.count else { return nil }
        var i = from
        while i <= buf.count - needle.count {
            if buf[i] == needle[0] && buf[i..<i + needle.count].elementsEqual(needle) { return i }
            i += 1
        }
        return nil
    }
}

extension VapixClient {
    /// The live image as a sequence of JPEG frames until the consumer stops iterating or the
    /// connection breaks. A rejected resolution falls back to the device default; firmware
    /// without MJPEG throws `notSupported` (callers then poll snapshots).
    public func stream(_ opt: StreamOptions = StreamOptions()) async throws -> AsyncThrowingStream<Data, Error> {
        var q: [(String, String)] = []
        if opt.fps > 0 { q.append(("fps", String(opt.fps))) }
        if opt.width > 0 {
            do {
                return try await openStream(q + [("resolution", "\(opt.width)x\(opt.width * 9 / 16)")])
            } catch VapixError.http(400, _) {
                // resolution not supported → device default
            }
        }
        return try await openStream(q)
    }

    private func openStream(_ q: [(String, String)]) async throws -> AsyncThrowingStream<Data, Error> {
        let path = "/axis-cgi/mjpg/video.cgi" + (q.isEmpty ? "" : "?" + formEncode(q))
        let base = try await baseURL()
        guard let url = URL(string: base + path) else { throw VapixError.failed(tr(format: "Invalid address %@", base + path)) }
        var auth = try await authorizationHeader(method: "GET", path: path)
        for attempt in 0..<2 {
            var req = URLRequest(url: url, timeoutInterval: 15)
            if let auth { req.setValue(auth, forHTTPHeaderField: "Authorization") }
            let s = StreamConnection(req)
            let resp = try await s.response()
            if resp.statusCode == 401 && attempt == 0 && !user.isEmpty {
                s.cancel()
                // the nonce expired: get a fresh challenge and try once more
                resetChallenge()
                auth = try await authorizationHeader(method: "GET", path: path)
                continue
            }
            do {
                try Self.check(resp.statusCode, path)
            } catch {
                s.cancel()
                throw error
            }
            // URLSession splits multipart/x-mixed-replace itself and reports every part as a
            // response of its own (image/jpeg); otherwise the body is parsed here.
            let ctype = resp.value(forHTTPHeaderField: "Content-Type") ?? ""
            let parser = MJPEGParser(contentType: ctype)
            guard parser != nil || ctype.lowercased().hasPrefix("image/") else {
                s.cancel()
                throw VapixError.failed(tr(format: "Unexpected stream format “%@”", ctype))
            }
            return s.frames(parser)
        }
        throw VapixError.auth
    }
}

/// One streaming request; data arrives through the delegate and is split into frames.
final class StreamConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession!
    private var task: URLSessionDataTask!
    private var responseCont: CheckedContinuation<HTTPURLResponse, Error>?
    private var gotResponse: HTTPURLResponse?
    private var responseError: Error?
    private var frameCont: AsyncThrowingStream<Data, Error>.Continuation?
    /// Multipart body parsed here …
    private var parser: MJPEGParser?
    /// … or split by URLSession (every part is a response of its own)
    private var part = Data()
    private var partLength: Int64 = -1
    /// Frames completed before the consumer attached
    private var ready: [Data] = []
    private var finished: Error??
    /// The first data decides: a JPEG start marker means URLSession splits the parts
    private var modeKnown = false

    init(_ req: URLRequest) {
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.urlCredentialStorage = nil
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 15 // idle time between data, the body never ends
        cfg.timeoutIntervalForResource = .infinity
        cfg.httpAdditionalHeaders = ["User-Agent": VapixSession.userAgent]
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        task = session.dataTask(with: req)
        task.resume()
    }

    func response() async throws -> HTTPURLResponse {
        try await withCheckedThrowingContinuation { c in
            lock.lock()
            if let r = gotResponse { lock.unlock(); return c.resume(returning: r) }
            if let e = responseError { lock.unlock(); return c.resume(throwing: e) }
            responseCont = c
            lock.unlock()
        }
    }

    /// The frames; `parser` is unused (the mode follows from the response).
    func frames(_ p: MJPEGParser?) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(2)) { cont in
            let (early, end): ([Data], Error??) = lock.withLock {
                frameCont = cont
                defer { ready = [] }
                return (ready, finished)
            }
            for f in early { cont.yield(f) }
            if let end { cont.finish(throwing: end) }
            cont.onTermination = { [weak self] _ in self?.cancel() }
        }
    }

    func cancel() {
        task.cancel()
        session.invalidateAndCancel()
    }

    /// Call with the lock held.
    private func emitLocked(_ f: Data) {
        guard isJPEG(f) else { return }
        if let c = frameCont { c.yield(f) } else { ready.append(f); if ready.count > 2 { ready.removeFirst() } }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async
        -> URLSession.ResponseDisposition {
        let http = response as? HTTPURLResponse
        let c: CheckedContinuation<HTTPURLResponse, Error>? = lock.withLock {
            if gotResponse == nil {
                gotResponse = http
                parser = MJPEGParser(contentType: http?.value(forHTTPHeaderField: "Content-Type") ?? "")
            } else if !part.isEmpty {
                emitLocked(part) // a new part begins: the previous one (without length) is complete
            }
            part = Data()
            partLength = response.expectedContentLength
            defer { responseCont = nil }
            return responseCont
        }
        if let http { c?.resume(returning: http) } else { c?.resume(throwing: VapixError.invalidResponse("video.cgi")) }
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        defer { lock.unlock() }
        if !modeKnown {
            modeKnown = true
            if data.count >= 2 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8 { parser = nil }
        }
        if parser != nil {
            do {
                for f in try parser!.feed(data) { emitLocked(f) }
            } catch {
                finished = .some(error)
                frameCont?.finish(throwing: error)
                task.cancel()
            }
            return
        }
        part.append(data)
        if partLength > 0 && Int64(part.count) >= partLength {
            emitLocked(part)
            part = Data()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let rc = responseCont
        responseCont = nil
        if gotResponse == nil { responseError = error ?? VapixError.invalidResponse("video.cgi") }
        if parser == nil && !part.isEmpty { emitLocked(part) }
        part = Data()
        let end: Error? = (error as? URLError)?.code == .cancelled ? nil : (error ?? VapixError.failed(tr("Stream ended")))
        if finished == nil { finished = .some(end) }
        let fc = frameCont
        lock.unlock()
        rc?.resume(throwing: error ?? VapixError.invalidResponse("video.cgi"))
        if let end { fc?.finish(throwing: end) } else { fc?.finish() }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.performDefaultHandling, nil)
    }
}
