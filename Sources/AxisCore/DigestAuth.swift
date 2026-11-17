// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

// HTTP-Digest-Authentifizierung (RFC 7616), wie sie Axis-Geräte verwenden. Eigene
// Implementierung, weil URLSession Digest mit SHA-256 nicht zuverlässig beherrscht.
// Vorlage: axis_ip_tool_linux/internal/axis/digest.go

/// Eine Anmelde-Aufforderung aus `WWW-Authenticate`.
struct AuthChallenge: Sendable, Equatable {
    /// "digest" oder "basic" (klein geschrieben)
    var scheme: String
    var realm = ""
    var nonce = ""
    var opaque = ""
    /// groß geschrieben, z. B. "MD5", "SHA-256", "SHA-256-SESS"; leer = MD5
    var algorithm = ""
    var qop = ""
    /// Zähler für `nc`, steigt mit jeder Anfrage auf dieselbe Nonce
    var nc = 0

    init(scheme: String) { self.scheme = scheme }

    var isBasic: Bool { scheme == "basic" }
    private var isSHA256: Bool { algorithm.hasPrefix("SHA-256") }

    /// Wählt aus allen Aufforderungen die beste: Digest vor Basic, SHA-256 vor MD5.
    /// `headers` sind die Werte aller `WWW-Authenticate`-Header; URLSession fasst mehrere
    /// zu einem zusammen („Basic realm="x", Digest realm="x", …“) – auch das wird zerlegt.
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

    /// Zerlegt einen Header-Wert in alle enthaltenen Aufforderungen.
    static func parse(_ header: String) -> [AuthChallenge] {
        var out: [AuthChallenge] = []
        var s = Substring(header)
        while true {
            s = s.drop { $0 == " " || $0 == "," }
            guard !s.isEmpty else { break }
            // Schema-Token bis zum Leerzeichen
            let scheme = s.prefix { $0 != " " && $0 != "," }
            s = s.dropFirst(scheme.count)
            var c = AuthChallenge(scheme: scheme.lowercased())
            // Parameter key=value bis zum nächsten Schema (Token ohne „=“ dahinter)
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

    /// Wert für den `Authorization`-Header. Erhöht `nc`. `cnonce` nur für Tests vorgeben.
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
