// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Commissioning: the image settings the setup wizard of the web interface asks for.
// Reference: Linux internal/axis/setup.go

/// Mounting position (values of ImageSource.I<n>.CameraTiltOrientation).
public enum Mount: String, Sendable, CaseIterable {
    case ceiling, wall, desk

    var tilt: String {
        switch self {
        case .ceiling: "-90"
        case .wall: "0"
        case .desk: "90"
        }
    }

    public var label: String {
        switch self {
        case .ceiling: tr("Ceiling")
        case .wall: tr("Wall")
        case .desk: tr("Desk")
        }
    }

    /// Accepts “ceiling”, “wall”, “desk” and “none” (→ nil).
    public static func parse(_ s: String) throws(ConfigError) -> Mount? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if ["", "-", "none"].contains(t) { return nil }
        guard let m = Mount(rawValue: t) else {
            throw ConfigError(tr(format: "Unknown mounting position “%@” (ceiling, wall, desk, none)", s))
        }
        return m
    }
}

/// Settings for commissioning. `nil`/0 means “don't change”.
public struct InitialSetup: Sendable, Equatable {
    /// Power line frequency in Hz: 50 or 60 (0 = don't change)
    public var powerFrequency = 0
    public var mount: Mount?
    /// Enable/disable IPv6
    public var ipv6: Bool?

    public init(powerFrequency: Int = 0, mount: Mount? = nil, ipv6: Bool? = nil) {
        self.powerFrequency = powerFrequency; self.mount = mount; self.ipv6 = ipv6
    }

    public var isEmpty: Bool { powerFrequency == 0 && mount == nil && ipv6 == nil }

    public func validate() throws(ConfigError) {
        if powerFrequency != 0 && powerFrequency != 50 && powerFrequency != 60 {
            throw ConfigError(tr(format: "Invalid power line frequency %d Hz (50 or 60)", powerFrequency))
        }
    }

    /// E.g. “power line frequency 50 Hz, mounting position Ceiling, IPv6 enabled”.
    public var summary: String {
        var parts: [String] = []
        if powerFrequency != 0 { parts.append(tr(format: "power line frequency %d Hz", powerFrequency)) }
        if let mount { parts.append(tr(format: "mounting position %@", mount.label)) }
        if let ipv6 { parts.append(ipv6 ? tr("IPv6 enabled") : tr("IPv6 disabled")) }
        return parts.joined(separator: ", ")
    }
}

/// A setting the device does not know (see `applyInitialSetup`).
public enum SetupSetting: String, Sendable, Equatable {
    case powerFrequency, mount, ipv6

    public var label: String {
        switch self {
        case .powerFrequency: tr("Power line frequency")
        case .mount: tr("Mounting position")
        case .ipv6: "IPv6"
        }
    }
}

/// The parameter that switches IPv6 (“Network.IPv6.Enable”; the name differs between firmware
/// versions, so the group is searched). `nil` = not available.
func ipv6EnableParam(_ p: [String: String]) -> String? {
    if p["Network.IPv6.Enable"] != nil { return "Network.IPv6.Enable" }
    return p.keys.sorted().first { $0.wholeMatch(of: /Network\.IPv6\.[A-Za-z0-9]*Enable[A-Za-z0-9]*/) != nil }
}

extension VapixClient {
    /// Sets power line frequency and mounting position on all image sources that have these
    /// settings (thermal cameras have no power line frequency, for example) and switches IPv6.
    /// Returns the settings the device does not know.
    @discardableResult
    public func applyInitialSetup(_ s: InitialSetup) async throws -> [SetupSetting] {
        try s.validate()
        guard !s.isEmpty else { return [] }
        let p = try await params("ImageSource")
        var q: [String: String] = [:]
        var freq = false, tilt = false
        for k in p.keys {
            guard let m = k.wholeMatch(of: /ImageSource\.I\d+\.(CaptureFrequency|CameraTiltOrientation)/) else { continue }
            if m.1 == "CaptureFrequency" && s.powerFrequency != 0 {
                q[k] = "\(s.powerFrequency)Hz"
                freq = true
            } else if m.1 == "CameraTiltOrientation", let mount = s.mount {
                q[k] = mount.tilt
                tilt = true
            }
        }
        var skipped: [SetupSetting] = []
        if s.powerFrequency != 0 && !freq { skipped.append(.powerFrequency) }
        if s.mount != nil && !tilt { skipped.append(.mount) }
        if let on = s.ipv6 {
            if let key = ipv6EnableParam(try await params("Network.IPv6")) {
                q[key] = yesNo(on)
            } else {
                skipped.append(.ipv6)
            }
        }
        guard !q.isEmpty else { return skipped }
        // Like the web interface wizard: the power line frequency question is done.
        if freq { q["System.CaptureFrequencySet"] = "yes" }
        let body = formBody([("action", "update")] + q.keys.sorted().map { ($0, q[$0]!) })
        do {
            let data = try await request("POST", "/axis-cgi/param.cgi", body: body, contentType: formType, auth: true).data
            if containsError(data) { throw VapixError.failed(text(data)) }
        } catch where s.ipv6 == false && Self.isDisconnect(error) {
            // Disabling IPv6 can cut the connection before the answer arrives.
        }
        return skipped
    }
}
