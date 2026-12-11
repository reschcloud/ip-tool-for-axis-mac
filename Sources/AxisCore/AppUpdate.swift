// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Checks GitHub for a newer release of the app itself (not camera firmware): at most once a
// day, only for release builds, nothing but the standard headers and the User-Agent is sent,
// nothing is installed (ADR 0012). Reference: Linux internal/appupdate/check.go

public enum AppUpdate {
    public static let repository = "reschcloud/ip-tool-for-axis-macos"
    public static let interval: TimeInterval = 24 * 3600

    /// A plain X.Y.Z release (development builds like “dev” or X.Y.Z.N.gHASH don't check).
    public static func isRelease(_ v: String) -> Bool { parse(v) != nil }

    /// Is another check allowed?
    public static func due(last: Date?, now: Date = Date()) -> Bool {
        last.map { now.timeIntervalSince($0) >= interval } ?? true
    }

    public static func releaseURL(_ tag: String) -> URL {
        URL(string: "https://github.com/\(repository)/releases/tag/\(tag)")!
    }

    /// The tag of a newer stable release, "" if there is none.
    public static func check(installed: String,
                             endpoint: URL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        async throws -> String {
        guard let current = parse(installed) else { return "" }
        var req = URLRequest(url: endpoint, timeoutInterval: 5)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("ip-tool-for-axis/\(installed)", forHTTPHeaderField: "User-Agent")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        let (data, resp) = try await URLSession(configuration: cfg).data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return "" } // no published stable release
        guard code == 200 else { throw VapixError.failed(tr(format: "Latest release: HTTP %d", code)) }
        struct Release: Decodable { var tag_name: String; var draft: Bool?; var prerelease: Bool? }
        let r = try JSONDecoder().decode(Release.self, from: data)
        guard let latest = parse(r.tag_name), r.draft != true, r.prerelease != true,
              latest.lexicographicallyPrecedes(current) == false, latest != current else { return "" }
        return r.tag_name
    }

    static func parse(_ s: String) -> [Int]? {
        guard let m = s.wholeMatch(of: /v?([0-9]+)\.([0-9]+)\.([0-9]+)/) else { return nil }
        return [Int(m.output.1)!, Int(m.output.2)!, Int(m.output.3)!]
    }
}
