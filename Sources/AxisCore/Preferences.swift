// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Settings of the app, stored in UserDefaults (the macOS counterpart of the Linux
// settings.json). Credentials are never stored (ADR 0004).
// Reference: Linux cmd/ip-tool-for-axis/settings.go

public struct Preferences: @unchecked Sendable {
    let defaults: UserDefaults

    /// `defaults` only differs in tests.
    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    private enum Key {
        static let httpsOnly = "httpsOnly"
        static let manual = "manualDevices"
        static let powerFrequency = "setupPowerFrequency"
        static let mount = "setupMount"
        static let ipv6 = "setupIPv6"
        static let noFirmwareCheck = "noFirmwareCheck"
        static let noUpdateCheck = "noUpdateCheck"
        static let updateCheckedAt = "updateCheckedAt"
        static let updateTag = "updateTag"
        static let dismissedUpdate = "dismissedUpdate"
    }

    public var httpsOnly: Bool {
        get { defaults.bool(forKey: Key.httpsOnly) }
        nonmutating set { defaults.set(newValue, forKey: Key.httpsOnly) }
    }

    /// Manually added entries, as typed (addresses, host names, URLs, ranges)
    public var manual: [String] {
        get { defaults.stringArray(forKey: Key.manual) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Key.manual) }
    }

    /// The last commissioning choice; default 50 Hz, ceiling, IPv6 on.
    public var setup: InitialSetup {
        get {
            var s = InitialSetup(powerFrequency: 50, mount: .ceiling, ipv6: true)
            if let f = defaults.object(forKey: Key.powerFrequency) as? Int, [0, 50, 60].contains(f) { s.powerFrequency = f }
            if let m = defaults.string(forKey: Key.mount) { s.mount = Mount(rawValue: m) }
            if let v = defaults.object(forKey: Key.ipv6) as? Bool { s.ipv6 = v }
            return s
        }
        nonmutating set {
            defaults.set(newValue.powerFrequency, forKey: Key.powerFrequency)
            defaults.set(newValue.mount?.rawValue ?? "", forKey: Key.mount)
            defaults.set(newValue.ipv6 ?? true, forKey: Key.ipv6)
        }
    }

    /// Compare the firmware with axis.com (list hint)
    public var firmwareCheck: Bool {
        get { !defaults.bool(forKey: Key.noFirmwareCheck) }
        nonmutating set { defaults.set(!newValue, forKey: Key.noFirmwareCheck) }
    }

    /// Check GitHub for app updates once a day (ADR 0012)
    public var updateCheck: Bool {
        get { !defaults.bool(forKey: Key.noUpdateCheck) }
        nonmutating set { defaults.set(!newValue, forKey: Key.noUpdateCheck) }
    }

    public var updateCheckedAt: Date? {
        get { defaults.object(forKey: Key.updateCheckedAt) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Key.updateCheckedAt) }
    }

    /// Latest release tag found by the last check ("" = none newer)
    public var updateTag: String {
        get { defaults.string(forKey: Key.updateTag) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Key.updateTag) }
    }

    /// Release the user dismissed the hint for
    public var dismissedUpdate: String {
        get { defaults.string(forKey: Key.dismissedUpdate) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Key.dismissedUpdate) }
    }
}
