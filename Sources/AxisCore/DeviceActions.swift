// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// Configuration actions of the device list: initial password, network, date & time.
// Reference: Linux cmd/ip-tool-for-axis/actions.go (onPassword, onNetwork,
// networkDialog, onTime, timeDialog, withLogin).

/// What the user wants to do with a device.
public enum DeviceAction: Sendable, Equatable {
    case logIn, setPassword, network, dateTime
}

public struct PasswordRequest: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var key: String
    public var title: String
    /// The device already has a user – the dialog explains that instead
    public var alreadySetUp: Bool
    /// HTTP only: the password goes over the network unencrypted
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

extension DeviceList {
    /// Starts `action` for `key`: asks for credentials first if needed, then opens the dialog.
    public func open(_ action: DeviceAction, _ key: String) async {
        guard let d = registry[key], d.online, !d.ip.isEmpty else { return }
        switch action {
        case .setPassword:
            requestPassword(key)
            return
        case .logIn:
            requestLogin(key)
            return
        case .network, .dateTime:
            break
        }
        if d.needsSetup == true {
            show(tr(format: "%@: no user yet – set a password first", label(d)))
            requestPassword(key)
            return
        }
        guard let creds = credentials[key] else {
            requestLogin(key, then: action)
            return
        }
        let gen = generation
        let c = client(d, creds)
        checkingLogin.insert(key)
        defer { if gen == generation { checkingLogin.remove(key) } }
        do {
            switch action {
            case .network:
                let cfg = try await c.network()
                guard gen == generation else { return }
                networkRequest = NetworkRequest(key: key, title: label(d), config: cfg)
            default:
                var ntp = NTPConfig()
                var ntpError: String?
                do {
                    ntp = try await c.ntp()
                } catch let e as VapixError where e.isAuth {
                    throw e
                } catch {
                    ntpError = userMessage(for: error, host: d.ip)
                }
                guard gen == generation else { return }
                timeRequest = TimeRequest(key: key, title: label(d), timeZone: TimeZone.current.identifier,
                                          ntp: ntp, ntpError: ntpError)
            }
        } catch let e as VapixError where e.isAuth {
            guard gen == generation else { return }
            checkingLogin.remove(key)
            setAuth(key, ok: false)
            requestLogin(key, error: e.localizedDescription, then: action)
        } catch {
            guard gen == generation else { return }
            show("\(label(d)): \(userMessage(for: error, host: d.ip))")
        }
    }

    /// Opens the initial password dialog.
    public func requestPassword(_ key: String) {
        guard let d = registry[key], d.online, !d.ip.isEmpty else { return }
        passwordRequest = PasswordRequest(key: key, title: label(d), alreadySetUp: d.needsSetup == false,
                                          unencrypted: d.https == false)
    }

    /// Creates the first administrator. Throws for the dialog to show the error.
    public func setInitialPassword(_ req: PasswordRequest, user: String, password: String,
                                   repeated: String) async throws {
        let user = user.trimmingCharacters(in: .whitespaces)
        try validateInitialPassword(user: user, password: password, repeated: repeated)
        guard let d = registry[req.key] else { return }
        let anon = VapixClient(host: d.ip, port: d.port, httpsOnly: httpsOnly, httpsPort: httpsPort)
        do {
            try await anon.createInitialUser(user, password: password)
        } catch {
            throw DialogError(userMessage(for: error, host: d.ip))
        }
        credentials[req.key] = Credentials(user: user, password: password)
        passwordRequest = nil
        // Not in factory state any more; the known credentials then unlock the device
        apply(AxisDevice(serial: d.serial, ip: d.ip, port: d.port, needsSetup: false, online: true))
        show(tr(format: "User “%@” created on %@", user, d.ip))
    }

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
                if gen == generation { refresh() }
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
}

/// An error message for a dialog.
public struct DialogError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
