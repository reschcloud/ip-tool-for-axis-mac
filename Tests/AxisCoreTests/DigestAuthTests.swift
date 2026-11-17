// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import AxisCore

@Suite struct DigestAuthTests {
    // Beispiel aus RFC 7616, Abschnitt 3.9.1
    private func rfcChallenge(_ algorithm: String) -> AuthChallenge {
        var c = AuthChallenge(scheme: "digest")
        c.realm = "http-auth@example.org"
        c.nonce = "7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v"
        c.opaque = "FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS"
        c.algorithm = algorithm
        c.qop = "auth, auth-int"
        return c
    }

    @Test(arguments: [("MD5", "8ca523f5e9506fed4657c9700eebdbec"),
                      ("SHA-256", "753927fa0e85d155564e2e272a28d1802ca10daf4496794697cf8db5856cb6c1")])
    func rfc7616(algorithm: String, response: String) {
        var c = rfcChallenge(algorithm)
        let h = c.authorization(method: "GET", uri: "/dir/index.html", user: "Mufasa",
                                password: "Circle of Life", cnonce: "f2/wE4q74E6zIJEtWaHKaf5wv/H5QzzpXusqGemxURZJ")
        #expect(h.contains(#"response="\#(response)""#), "\(h)")
        #expect(h.contains("nc=00000001") && h.contains("qop=auth") && h.contains("algorithm=\(algorithm)"))
        #expect(h.contains(#"opaque="FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS""#))
        // nächste Anfrage mit derselben Nonce zählt hoch
        #expect(c.authorization(method: "GET", uri: "/", user: "u", password: "p").contains("nc=00000002"))
    }

    /// URLSession fasst mehrere WWW-Authenticate-Header zu einem zusammen.
    @Test func zusammengefassteHeader() throws {
        let combined = #"Basic realm="AXIS_ACCC8E", Digest realm="AXIS_ACCC8E", nonce="a,b", algorithm=MD5, qop="auth", Digest realm="AXIS_ACCC8E", nonce="xyz", algorithm=SHA-256, qop="auth""#
        let all = AuthChallenge.parse(combined)
        #expect(all.map(\.scheme) == ["basic", "digest", "digest"])
        #expect(all[1].nonce == "a,b")
        let best = try #require(AuthChallenge.best(from: [combined]))
        #expect(best.algorithm == "SHA-256" && best.nonce == "xyz" && best.qop == "auth")
    }

    @Test func digestVorBasic() throws {
        let best = try #require(AuthChallenge.best(from: [#"Basic realm="x""#, #"Digest realm="x", nonce="n""#]))
        #expect(best.scheme == "digest" && best.algorithm.isEmpty)
        // ohne qop: Antwort nach RFC 2069
        var c = best
        #expect(!c.authorization(method: "GET", uri: "/", user: "u", password: "p").contains("qop="))
    }

    @Test func basic() throws {
        var c = try #require(AuthChallenge.best(from: [#"Basic realm="x""#]))
        #expect(c.authorization(method: "GET", uri: "/", user: "root", password: "pass") == "Basic cm9vdDpwYXNz")
    }
}
