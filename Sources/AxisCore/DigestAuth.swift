// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import CryptoKit
import Foundation

// HTTP digest authentication (RFC 7616) as used by Axis devices. Own implementation
// because URLSession does not reliably support digest with SHA-256.
// Reference: Linux internal/axis/digest.go

/// An authentication challenge from `WWW-Authenticate`.
struct AuthChallenge: Sendable, Equatable {
    /// "digest" or "basic" (lower case)
    var scheme: String
    var realm = ""
    var nonce = ""
    var opaque = ""
    /// Upper case, e.g. "MD5", "SHA-256", "SHA-256-SESS"; empty = MD5
    var algorithm = ""
    var qop = ""
    /// Counter for `nc`, increases with every request using the same nonce
    var nc = 0

    init(scheme: String) { self.scheme = scheme }

    var isBasic: Bool { scheme == "basic" }
    private var isSHA256: Bool { algorithm.hasPrefix("SHA-256") }

    /// Picks the best of all challenges: digest before basic, SHA-256 before MD5.
    /// `headers` are the values of all `WWW-Authenticate` headers; URLSession combines several
    /// into one (“Basic realm="x", Digest realm="x", …”) – that is split up as well.
    static func best(from headers: [String]) -> AuthChallenge? {
        var best: AuthChallenge?
        for c in headers.flatMap(parse) {
            guard let b = best else { best = c; continue }
            if c.scheme == "digest" && b.scheme != "digest" {
                best = c
            } else if c.scheme == "digest" && c.isSHA256 && !b.isSHA256 {
                best = c
            }
        }
        return best
    }

    /// Splits a header value into all challenges it contains.
    static func parse(_ header: String) -> [AuthChallenge] {
        var out: [AuthChallenge] = []
        var s = Substring(header)
        while true {
            s = s.drop { $0 == " " || $0 == "," }
            guard !s.isEmpty else { break }
            // scheme token up to the space
            let scheme = s.prefix { $0 != " " && $0 != "," }
            s = s.dropFirst(scheme.count)
            var c = AuthChallenge(scheme: scheme.lowercased())
            // key=value parameters up to the next scheme (a token not followed by “=”)
            while true {
                let rest = s.drop { $0 == " " || $0 == "," }
                let key = rest.prefix { $0 != "=" && $0 != " " && $0 != "," }
                let afterKey = rest.dropFirst(key.count).drop { $0 == " " }
                guard !key.isEmpty, afterKey.first == "=" else { break }
                var v = afterKey.dropFirst().drop { $0 == " " }
                let value: Substring
                if v.first == "\"" {
                    v = v.dropFirst()
                    if let end = v.firstIndex(of: "\"") {
                        value = v[..<end]
                        s = v[v.index(after: end)...]
                    } else {
                        value = v
                        s = ""
                    }
                } else {
                    value = v.prefix { $0 != "," }
                    s = v.dropFirst(value.count)
                }
                let val = value.trimmingCharacters(in: .whitespaces)
                switch key.lowercased() {
                case "realm": c.realm = val
                case "nonce": c.nonce = val
                case "opaque": c.opaque = val
                case "algorithm": c.algorithm = val.uppercased()
                case "qop": c.qop = val
                default: break
                }
            }
            out.append(c)
        }
        return out
    }

    /// Value for the `Authorization` header. Increments `nc`. Pass `cnonce` only in tests.
    mutating func authorization(method: String, uri: String, user: String, password: String,
                                cnonce: String? = nil) -> String {
        if isBasic {
            return "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
        }
        let sha = isSHA256
        func h(_ s: String) -> String {
            let d = Data(s.utf8)
            return sha ? SHA256.hash(data: d).hex : Insecure.MD5.hash(data: d).hex
        }
        nc += 1
        let ncs = String(format: "%08x", nc)
        let cn = cnonce ?? (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()

        var ha1 = h("\(user):\(realm):\(password)")
        if algorithm.hasSuffix("-SESS") {
            ha1 = h("\(ha1):\(nonce):\(cn)")
        }
        let ha2 = h("\(method):\(uri)")
        let useQop = qop.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "auth" }
        let response = useQop
            ? h([ha1, nonce, ncs, cn, "auth", ha2].joined(separator: ":"))
            : h("\(ha1):\(nonce):\(ha2)")

        var parts = [
            #"username="\#(user)""#,
            #"realm="\#(realm)""#,
            #"nonce="\#(nonce)""#,
            #"uri="\#(uri)""#,
            #"response="\#(response)""#,
        ]
        if !algorithm.isEmpty { parts.append("algorithm=\(algorithm)") }
        if !opaque.isEmpty { parts.append(#"opaque="\#(opaque)""#) }
        if useQop { parts += ["qop=auth", "nc=\(ncs)", #"cnonce="\#(cn)""#] }
        return "Digest " + parts.joined(separator: ", ")
    }
}

extension Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
