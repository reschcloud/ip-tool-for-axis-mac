// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Identify: the device flashes its status LED (and plays a sound on some models).
// Reference: Linux internal/axis/identify.go

public enum Identify {
    /// Default time a device signals its location
    public static let duration: Duration = .seconds(30)
    /// Upper limit of findmydevice.cgi
    static let maxSeconds = 3600
}

extension VapixClient {
    /// Flashes the status LED for `duration`. Needs administrator rights. Newer firmware has
    /// findmydevice.cgi; older firmware only the LED control of the action rules
    /// (ledcontrol/getleds.cgi + set.cgi: the LED named “status”, otherwise the first one, in
    /// its first color). Throws `notSupported` if the device has neither.
    public func identify(duration: Duration = Identify.duration) async throws {
        let secs = min(max(Int(duration.components.seconds), 1), Identify.maxSeconds)
        do {
            try await jsonCall("findmydevice.cgi", "find", params: ["duration": secs], auth: true)
            return
        } catch VapixError.api(_, _, 2201) {
            return // busy: already signalling
        } catch VapixError.notSupported {
        } catch VapixError.api(_, _, 2102) {
        }
        try await identifyLED(secs)
    }

    /// Ends `identify` early. The LED fallback of old firmware cannot be stopped
    /// (`notSupported`); it ends after its duration.
    public func stopIdentify() async throws {
        do {
            try await jsonCall("findmydevice.cgi", "stop", auth: true)
        } catch VapixError.api(_, _, 2102) {
            throw VapixError.notSupported
        }
    }

    private func identifyLED(_ secs: Int) async throws {
        let data = try await request("GET", "/axis-cgi/ledcontrol/getleds.cgi?schemaversion=1", auth: true).data
        guard let (name, color) = pickLED(String(decoding: data, as: UTF8.self)) else {
            throw VapixError.notSupported
        }
        let q = formEncode([("schemaversion", "1"), ("name", name), ("color", color), ("duration", String(secs))])
        let res = String(decoding: try await request("GET", "/axis-cgi/ledcontrol/set.cgi?" + q, auth: true).data,
                         as: UTF8.self)
        if res.lowercased().contains("error") {
            throw VapixError.failed(tr(format: "LED control: %@", xmlText(res)))
        }
    }
}

/// Chooses an LED and a color from the getleds.cgi response. The colors of an LED are those
/// between its name and the next LED name. The format is not documented – parsed loosely.
func pickLED(_ resp: String) -> (name: String, color: String)? {
    let nameRe = /(?i)<LedName>\s*([^<\s]+)\s*<\/LedName>|LedName="([^"]+)"/
    let colorRe = /(?i)<ColorName>\s*([^<\s]+)\s*<\/ColorName>|ColorName="([^"]+)"/
    let names = resp.matches(of: nameRe)
    var best: (name: String, color: String)?
    for (i, m) in names.enumerated() {
        let end = i + 1 < names.count ? names[i + 1].range.lowerBound : resp.endIndex
        let n = String(m.output.1 ?? m.output.2 ?? "")
        guard !n.isEmpty, let cm = resp[m.range.upperBound..<end].firstMatch(of: colorRe) else { continue }
        let c = String(cm.output.1 ?? cm.output.2 ?? "")
        if best == nil || (n.lowercased().contains("status") && !best!.name.lowercased().contains("status")) {
            best = (n, c)
        }
    }
    return best
}

/// Reduces an XML error answer to its text.
func xmlText(_ s: String) -> String {
    let t = s.replacing(/<[^>]*>/, with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return t.count > 200 ? String(t.prefix(200)) + "…" : t
}
