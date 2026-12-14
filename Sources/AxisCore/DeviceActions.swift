// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Actions of the device list: password, network, date & time, restart, factory defaults,
// identify, web interface. Reference: Linux cmd/ip-tool-for-axis/actions.go (withLogin,
// passwordAction, changePassword, onNetwork, onTime, onRestart, onReset, onIdentify, openWeb)

/// What the user wants to do with a device.
public enum DeviceAction: Sendable, Equatable {
    case logIn, setPassword, network, dateTime
    /// Ask before restarting / resetting …
    case confirmRestart, confirmReset
    /// … and do it (confirmation given)
    case restart, reset(keepNetwork: Bool)
    case identify, preview, firmware, browser

    /// Works without an app login: the web interface has its own login and live view may be
    /// open for anonymous viewers. Setting the initial password needs no login either, but
    /// `requiresLogin` is false in factory state anyway – changing a password does need one.
    public var worksWithoutLogin: Bool {
        switch self {
        case .browser, .preview, .logIn: true
        default: false
        }
    }
}

/// The address a double click on a table cell opens the web interface with.
public enum WebAddress: Sendable { case hostname, ipv4, ipv6 }

/// Create the first administrator (factory state), with commissioning settings.
public struct PasswordRequest: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var key: String
    public var title: String
    /// HTTP only: the password goes over the network unencrypted
    public var unencrypted: Bool
    /// Preset: the last commissioning choice
    public var setup: InitialSetup
}

/// Change the password of an existing user (needs a login).
public struct ChangePasswordRequest: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var key: String
    public var title: String
    public var user: String
    public var unencrypted: Bool
}

public struct NetworkRequest: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var key: String
    public var title: String
    /// Current configuration as read from the device
    public var config: NetworkConfig
}

public struct TimeRequest: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var key: String
    public var title: String
    /// Suggestion: the Mac's time zone
    public var timeZone: String
    public var ntp: NTPConfig
    /// NTP settings could not be read – they are not offered then
    public var ntpError: String?
}

/// Restart or factory defaults – asks for confirmation.
public struct Confirmation: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case restart, reset }
    public let id = UUID()
    public var key: String
    public var kind: Kind
    public var title: String
    public var address: String
}

extension DeviceList {
    /// The selected device if exactly one is selected.
    public var selectedDevice: AxisDevice? {
        selection.count == 1 ? selection.first.flatMap { registry[$0] } : nil
    }

    /// All selected devices in list order.
    public var selectedDevices: [AxisDevice] {
        registry.all.filter { selection.contains($0.key) }
    }

    /// A user exists but no valid login is known: actions open the login first (lock icon).
    public func requiresLogin(_ d: AxisDevice) -> Bool {
        guard d.online, !d.unlocked, d.needsSetup != true else { return false }
        return !d.canCreateUser
    }

    /// Starts `action` for `key`: asks for credentials first if needed and continues with the
    /// action after the login.
    public func open(_ action: DeviceAction, _ key: String) async {
        guard let d = registry[key], !d.ip.isEmpty else { return }
        // A device in a foreign subnet cannot be configured: show the hint instead of letting
        // every action run into a connection timeout.
        if status(d) == .noRoute {
            showSubnetHint(key)
            return
        }
        guard d.online else { return }
        if !action.worksWithoutLogin && requiresLogin(d) && credentials[key] == nil {
            requestLogin(key, then: action)
            return
        }
        switch action {
        case .logIn:
            requestLogin(key)
        case .setPassword:
            passwordAction(key)
        case .browser:
            openWeb(key)
        case .confirmRestart:
            confirmation = Confirmation(key: key, kind: .restart, title: label(d), address: d.ip)
        case .confirmReset:
            confirmation = Confirmation(key: key, kind: .reset, title: label(d), address: d.ip)
        case .network:
            if d.needsSetup == true { return needsPasswordFirst(key) }
            guard let cfg = await withLogin(key, then: action, { try await $0.network() }) else { return }
            networkRequest = NetworkRequest(key: key, title: label(d), config: cfg)
        case .dateTime:
            if d.needsSetup == true { return needsPasswordFirst(key) }
            let host = d.ip
            let st: (NTPConfig, String?)? = await withLogin(key, then: action) { c in
                do {
                    return (try await c.ntp(), nil)
                } catch let e as VapixError where e.isAuth {
                    throw e
                } catch {
                    return (NTPConfig(), userMessage(for: error, host: host))
                }
            }
            guard let st else { return }
            timeRequest = TimeRequest(key: key, title: label(d), timeZone: TimeZone.current.identifier,
                                      ntp: st.0, ntpError: st.1)
        case .restart:
            guard await withLogin(key, then: action, { (c: VapixClient) async throws -> Bool in
                try await c.checkLogin()
                try await c.restart()
                return true
            }) != nil else { return }
            show(tr("Restart triggered"))
        case let .reset(keepNetwork):
            guard await withLogin(key, then: action, { (c: VapixClient) async throws -> Bool in
                try await c.checkLogin() // don't allow triggering it anonymously
                try await c.factoryReset(keepNetwork: keepNetwork)
                return true
            }) != nil else { return }
            credentials[key] = nil
            if let dev = registry[key] {
                apply(AxisDevice(serial: dev.serial, ip: dev.ip, port: dev.port, needsSetup: true, online: true))
            }
            show(keepNetwork ? tr(format: "%@ is being reset and restarts (about 1–2 minutes)", label(d))
                 : tr(format: "%@ is being reset – search again afterwards, the IP address changes", label(d)))
        case .identify:
            guard await withLogin(key, then: action, { (c: VapixClient) async throws -> Bool in
                try await c.checkLogin()
                try await c.identify()
                return true
            }) != nil else { return }
            let secs = Int(Identify.duration.components.seconds)
            show(tr(format: "%@ flashes its status LED for %d s", label(d), secs),
                 action: .stopIdentify(key: key), seconds: secs)
        case .preview, .firmware:
            openExtra(action, key)
        }
    }

    /// Hook for live view and firmware (LiveView.swift, Firmware.swift in the app layer).
    func openExtra(_ action: DeviceAction, _ key: String) {
        extraActionHandler?(action, key)
    }

    /// Runs `op` with the stored credentials. Without credentials, or if they are rejected,
    /// the login dialog opens and `then` runs again after the login. Returns `nil` then or
    /// after an error (shown as a notice).
    func withLogin<T: Sendable>(_ key: String, then: DeviceAction,
                                _ op: @Sendable (VapixClient) async throws -> T) async -> T? {
        guard let d = registry[key] else { return nil }
        if d.needsSetup == true {
            needsPasswordFirst(key)
            return nil
        }
        guard let creds = credentials[key] else {
            requestLogin(key, then: then)
            return nil
        }
        let gen = generation
        let c = client(d, creds)
        checkingLogin.insert(key)
        defer { if gen == generation { checkingLogin.remove(currentKey(key)) } }
        do {
            let v = try await op(c)
            return gen == generation ? v : nil
        } catch VapixError.noUser {
            guard gen == generation else { return nil }
            credentials[currentKey(key)] = nil
            apply(AxisDevice(serial: d.serial, ip: d.ip, port: d.port, needsSetup: true, online: true))
            show("\(label(d)): \(VapixError.noUser.localizedDescription)")
        } catch let e as VapixError where e.isAuth {
            guard gen == generation else { return nil }
            let key = currentKey(key)
            checkingLogin.remove(key)
            setAuth(key, ok: false)
            requestLogin(key, error: e.localizedDescription, then: then)
        } catch {
            guard gen == generation else { return nil }
            showError(label(d), userMessage(for: error, host: d.ip))
        }
        return nil
    }

    private func needsPasswordFirst(_ key: String) {
        guard let d = registry[key] else { return }
        show(tr(format: "%@: no user yet – set a password first", label(d)))
        requestPassword(key)
    }

    // MARK: - Password

    /// “Set password” in factory state, otherwise “Change password” (after logging in).
    public func passwordAction(_ key: String) {
        guard let d = registry[key] else { return }
        if d.canCreateUser { return requestPassword(key) }
        guard d.unlocked, let creds = credentials[key] else {
            // A user exists but we are not logged in: log in first, then change the password
            requestLogin(key, then: .setPassword)
            return
        }
        changePasswordRequest = ChangePasswordRequest(key: key, title: label(d), user: creds.user,
                                                      unencrypted: d.https == false)
    }

    /// Opens the initial password dialog.
    public func requestPassword(_ key: String) {
        guard let d = registry[key], d.online, !d.ip.isEmpty else { return }
        passwordRequest = PasswordRequest(key: key, title: label(d), unencrypted: d.https == false, setup: prefs.setup)
    }

    /// Creates the first administrator and applies the commissioning settings. Throws for the
    /// dialog to show the error.
    public func setInitialPassword(_ req: PasswordRequest, user: String, password: String,
                                   repeated: String, setup: InitialSetup) async throws {
        let user = user.trimmingCharacters(in: .whitespaces)
        try validateInitialPassword(user: user, password: password, repeated: repeated)
        prefs.setup = setup
        guard let d = registry[req.key] else { return }
        do {
            try await client(d).createInitialUser(user, password: password)
        } catch VapixError.hasUser {
            passwordRequest = nil
            apply(AxisDevice(serial: d.serial, ip: d.ip, port: d.port, needsSetup: false, locked: true, online: d.online))
            show(tr("A user already exists on this device – please log in"))
            requestLogin(req.key, error: VapixError.hasUser.localizedDescription)
            return
        } catch {
            throw DialogError(userMessage(for: error, host: d.ip))
        }
        let creds = Credentials(user: user, password: password)
        credentials[req.key] = creds
        // The user exists – only report errors of the image settings
        var result = ""
        if !setup.isEmpty {
            do {
                let skipped = try await client(d, creds).applyInitialSetup(setup)
                result = setupResult(setup, skipped: skipped)
            } catch {
                result = " – " + tr(format: "power line frequency/mounting position/IPv6 not set: %@",
                                    userMessage(for: error, host: d.ip))
            }
        }
        passwordRequest = nil
        apply(AxisDevice(serial: d.serial, ip: d.ip, port: d.port, needsSetup: false, unlocked: true, online: d.online))
        show(tr(format: "User “%@” created on %@", user, d.ip) + result)
    }

    /// Changes the password of a user with the stored administrator login.
    public func changePassword(_ req: ChangePasswordRequest, user: String, password: String, repeated: String) async throws {
        let target = user.trimmingCharacters(in: .whitespaces)
        try validateInitialPassword(user: target, password: password, repeated: repeated)
        guard let d = registry[req.key], let creds = credentials[req.key] else {
            throw DialogError(VapixError.auth.localizedDescription)
        }
        do {
            try await client(d, creds).changePassword(user: target, password: password)
        } catch {
            throw DialogError(userMessage(for: error, host: d.ip))
        }
        changePasswordRequest = nil
        if target == creds.user {
            credentials[req.key] = Credentials(user: target, password: password)
            apply(AxisDevice(serial: d.serial, ip: d.ip, port: d.port, unlocked: true, online: d.online))
        }
        show(tr(format: "Password for %@ changed", target))
    }

    // MARK: - Network, time

    /// Writes the network settings. Throws for the dialog to show the error.
    public func applyNetwork(_ req: NetworkRequest, _ cfg: NetworkConfig) async throws {
        try cfg.validate()
        guard let d = registry[req.key], let creds = credentials[req.key] else { throw DialogError(VapixError.auth.localizedDescription) }
        do {
            try await client(d, creds).setNetwork(cfg)
        } catch {
            throw DialogError(userMessage(for: error, host: d.ip))
        }
        networkRequest = nil
        if !cfg.hostnameFromDHCP && !cfg.hostname.isEmpty {
            apply(AxisDevice(serial: d.serial, ip: d.ip, port: d.port, hostname: cfg.hostname.lowercased(),
                             hostnameSet: true, online: true))
        }
        let gen = generation
        let rescanAfter: Duration?
        // Compare with the configured address, not with the one we reach the device at
        // (they differ behind NAT/port forwarding)
        if !cfg.dhcp && (req.config.dhcp || cfg.address != req.config.address) {
            show(tr(format: "New address %@ set – the list will be refreshed", cfg.address))
            rescanAfter = .seconds(5)
        } else if cfg.dhcp != req.config.dhcp {
            show(tr("Switched to DHCP – the list will be refreshed"))
            rescanAfter = .seconds(8)
        } else {
            show(tr("Network settings saved"))
            rescanAfter = nil
        }
        if let rescanAfter {
            Task {
                try? await Task.sleep(for: rescanAfter)
                if gen == generation { rescan() }
            }
        }
    }

    /// Writes time zone, NTP (if readable) and optionally the Mac's clock.
    public func applyTime(_ req: TimeRequest, timeZone: String, ntp: NTPConfig, syncNow: Bool) async throws {
        let setNTP = req.ntpError == nil
        if setNTP { try ntp.validate() }
        guard let d = registry[req.key], let creds = credentials[req.key] else { throw DialogError(VapixError.auth.localizedDescription) }
        let c = client(d, creds)
        do {
            if setNTP { try await c.setNTP(ntp) }
            // The clock only makes sense without NTP
            try await c.setTime(timeZone: timeZone.trimmingCharacters(in: .whitespaces),
                                syncNow: syncNow && !(setNTP && ntp.enabled))
        } catch {
            throw DialogError(userMessage(for: error, host: d.ip))
        }
        timeRequest = nil
        show(tr("Date & time saved"))
    }

    // MARK: - Other

    /// A client for the live view: with the stored credentials, otherwise anonymous
    /// (cameras may allow anonymous viewers).
    public func liveClient(_ key: String) -> VapixClient? {
        guard let d = registry[key], !d.ip.isEmpty else { return nil }
        return client(d, credentials[key])
    }

    /// The live view needs a login: ask for it and reopen the live view afterwards.
    public func liveViewNeedsLogin(_ key: String, error: String? = nil) {
        if let d = registry[key], d.needsSetup == true { return needsPasswordFirst(key) }
        requestLogin(key, error: error, then: .preview)
    }

    /// Credentials are known for the device (logged in at least once).
    public func hasCredentials(_ key: String) -> Bool { credentials[key] != nil }

    /// Reads firmware/model again with the known credentials (e.g. after an update).
    public func refreshSoon(_ key: String) {
        infoAt[key] = nil
        refreshInfo(key)
    }

    /// Verified credentials of a logged-in device (batch: used instead of the shared password).
    public func verifiedCredentials(_ key: String) -> Credentials? {
        guard let d = registry[key], d.unlocked else { return nil }
        return credentials[key]
    }

    /// Ends “Identify” early (notice button).
    public func stopIdentify(_ key: String) async {
        guard let d = registry[key], let creds = credentials[key] else { return }
        do {
            try await client(d, creds).stopIdentify()
        } catch VapixError.notSupported {
            show(tr(format: "%@: this firmware stops the LED by itself", label(d)))
        } catch {
            showError(label(d), userMessage(for: error, host: d.ip))
        }
    }

    public func noticeAction(_ n: Notice) {
        dismissNotice(n)
        switch n.action {
        case let .stopIdentify(key)?: Task { await stopIdentify(key) }
        case nil: break
        }
    }

    /// The URL of the web interface. Link-local IPv6 addresses need a local forwarding
    /// because browsers don't support zones in URLs.
    public func webURL(_ key: String, viaIPv6: Bool = false) -> URL? {
        guard let d = registry[key] else { return nil }
        if !viaIPv6 && !d.ip.contains("%") { return d.webURL(defaultHTTPSPort: httpsPort) }
        let t = d.webTargetIPv6(defaultHTTPSPort: httpsPort)
        guard !t.host.isEmpty else { return nil }
        if t.host.contains("%") {
            do {
                let local = try forwarder.local(host: t.host, port: t.port)
                show(tr(format: "Web interface via %@ (interface %@), forwarded locally", d.preferredIPv6, d.iface))
                return URL(string: "\(t.scheme)://\(local)/")
            } catch {
                show(tr(format: "Forwarding not possible: %@", error.localizedDescription))
                return nil
            }
        }
        return URL(string: "\(t.scheme)://\(joinHostPort(t.host, t.port))/")
    }

    /// Opens the web interface in the default browser (set by the app).
    public func openWeb(_ key: String, viaIPv6: Bool = false) {
        if let url = webURL(key, viaIPv6: viaIPv6) { urlOpener?(url) }
    }

    /// Click on a host name or address in the table: opens the web interface via exactly that
    /// address. A link-local IPv6 URL needs the zone (`%25en0`), which cannot be handed to
    /// the browser by the system: it is copied to the clipboard to paste instead (the context
    /// menu's “Open Website via IPv6” forwards locally, ADR 0005).
    public func openWeb(_ key: String, via address: WebAddress) {
        guard let d = registry[key] else { return }
        let host = switch address {
        case .hostname: d.webHostname
        case .ipv4: d.ipv4
        case .ipv6: d.ipv6Endpoint
        }
        guard !host.isEmpty else { return }
        if address == .ipv4 && status(d) == .noRoute { return showSubnetHint(key) }
        let url = d.webURLString(host: host, defaultHTTPSPort: httpsPort)
        if host.contains("%") {
            clipboardWriter?(url)
            show(tr(format: "Copied %@ – paste it into the browser's address bar", url))
        } else if let u = URL(string: url) {
            urlOpener?(u)
        }
    }

    /// Device list as CSV or JSON for “Export device list …”.
    public func exportData(json: Bool) throws -> Data {
        json ? try devicesJSON(devices, httpsOnly: httpsOnly) : Data(devicesCSV(devices, httpsOnly: httpsOnly).utf8)
    }
}

/// “, 50 Hz, Ceiling, IPv6 enabled” for the message after commissioning.
func setupResult(_ s: InitialSetup, skipped: [SetupSetting]) -> String {
    var out = ""
    if s.powerFrequency != 0 && !skipped.contains(.powerFrequency) { out += ", \(s.powerFrequency) Hz" }
    if let m = s.mount, !skipped.contains(.mount) { out += ", " + m.label }
    if let v = s.ipv6, !skipped.contains(.ipv6) { out += ", " + (v ? tr("IPv6 enabled") : tr("IPv6 disabled")) }
    return out
}

/// An error message for a dialog.
public struct DialogError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
