// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Observation

// State and logic of the device list window, without SwiftUI so it can be tested.
// Reference: Linux cmd/ip-tool-for-axis/window.go (onDevice, refreshInfo, unlock)
// and actions.go (withLogin, askLogin, unlockOthers, loginInfo).

/// Credentials for one device (kept in memory only).
public struct Credentials: Sendable, Equatable {
    public var user: String
    public var password: String
    public init(user: String, password: String) { self.user = user; self.password = password }
}

/// The view shows the login dialog while `DeviceList.loginRequest` is set.
public struct LoginRequest: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var key: String
    /// “Name (IP)”
    public var title: String
    public var user: String
    /// Why the previous attempt failed
    public var error: String?
    /// Other devices the credentials can also be tried on
    public var otherCandidates: Int
    public var forAll: Bool
    /// What to do after a successful login
    public var then: DeviceAction = .logIn
}

/// A short message shown at the bottom of the window.
public struct Notice: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var text: String
}

@MainActor @Observable
public final class DeviceList {
    public private(set) var registry = DeviceRegistry()
    public var selection = Set<String>()
    public private(set) var searching = false
    public private(set) var notice: Notice?
    public var loginRequest: LoginRequest?
    /// The view shows the corresponding dialog while one of these is set (see DeviceActions.swift)
    public var passwordRequest: PasswordRequest?
    public var networkRequest: NetworkRequest?
    public var timeRequest: TimeRequest?
    /// Setting “Use HTTPS only”
    public var httpsOnly: Bool {
        didSet { if httpsOnly != oldValue { options.httpsOnly = httpsOnly; refresh() } }
    }

    /// Devices whose login is being checked right now
    public internal(set) var checkingLogin = Set<String>()
    var credentials: [String: Credentials] = [:]
    private var lastUser = "root"
    private var lastForAll = false
    private var options: DiscoveryOptions
    private var discovery: Task<Void, Never>?
    /// Increases with every new search; results of older searches are dropped
    var generation = 0

    public init(options: DiscoveryOptions = DiscoveryOptions()) {
        self.options = options
        self.httpsOnly = options.httpsOnly
    }

    public var devices: [AxisDevice] { registry.all }

    /// HTTPS port for new clients (only differs in tests)
    var httpsPort: Int { options.httpsPort }

    // MARK: - Discovery

    /// Clears the list and searches again.
    public func refresh() {
        discovery?.cancel()
        generation += 1
        registry = DeviceRegistry()
        selection = []
        checkingLogin = []
        searching = options.bonjour || options.ssdp
        guard searching else { return }
        let gen = generation
        let stream = Discovery.events(options)
        discovery = Task { [weak self] in
            // Initial search phase for the “Searching …” placeholder; discovery keeps running
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                if self?.generation == gen { self?.searching = false }
            }
            for await event in stream {
                guard let self, self.generation == gen else { break }
                switch event {
                case let .device(d): self.apply(d)
                case let .warning(w): self.show(w)
                }
            }
        }
    }

    public func stop() {
        discovery?.cancel()
        discovery = nil
        searching = false
    }

    /// Merges a (partial) device update into the list.
    public func apply(_ d: AxisDevice) {
        let ch = registry.update(d)
        guard !ch.key.isEmpty else { return }
        if !ch.removed.isEmpty, selection.remove(ch.removed) != nil {
            selection.insert(ch.key)
        }
        if !ch.removed.isEmpty, let c = credentials.removeValue(forKey: ch.removed) {
            credentials[ch.key] = c
        }
        refreshInfo(ch.key)
    }

    // MARK: - State for the view

    /// A query is running whose result may change the status.
    public func isBusy(_ d: AxisDevice) -> Bool {
        d.online && (!d.enriched || checkingLogin.contains(d.key))
    }

    public func status(_ d: AxisDevice) -> DeviceStatus { d.status(httpsOnly: httpsOnly) }

    /// Clicking the status logs in (or would set the initial password).
    public func canClickStatus(_ d: AxisDevice) -> Bool {
        guard d.online, !isBusy(d) else { return false }
        return [.notLoggedIn, .wrongPassword, .noPassword].contains(status(d))
    }

    public func statusClicked(_ key: String) {
        guard let d = registry[key], d.online else { return }
        switch status(d) {
        case .notLoggedIn, .wrongPassword:
            requestLogin(key)
        case .noPassword:
            requestPassword(key)
        default:
            break
        }
    }

    public func show(_ text: String) {
        notice = Notice(text: text)
    }

    public func dismissNotice(_ n: Notice) {
        if notice == n { notice = nil }
    }

    // MARK: - Login

    /// Opens the login dialog for `key` (or reports why logging in is impossible).
    public func requestLogin(_ key: String, error: String? = nil, then: DeviceAction = .logIn) {
        guard let d = registry[key], d.online, !d.ip.isEmpty else { return }
        if d.needsSetup == true {
            show(tr(format: "%@: no user yet – set a password first", label(d)))
            requestPassword(key)
            return
        }
        let others = loginCandidates(except: key).count
        loginRequest = LoginRequest(key: key, title: "\(label(d)) (\(d.ip))",
                                    user: credentials[key]?.user ?? lastUser, error: error,
                                    otherCandidates: others, forAll: others > 0 && lastForAll, then: then)
    }

    public func cancelLogin() { loginRequest = nil }

    /// Tries the credentials from the login dialog. On failure the dialog opens again with the error.
    public func submitLogin(_ req: LoginRequest, password: String) async {
        loginRequest = nil
        let user = req.user.trimmingCharacters(in: .whitespaces)
        lastUser = user
        lastForAll = req.forAll
        guard let d = registry[req.key] else { return }
        let gen = generation
        let creds = Credentials(user: user, password: password)
        checkingLogin.insert(req.key)
        defer { checkingLogin.remove(req.key) }
        do {
            let info = try await loginInfo(client(d, creds))
            guard gen == generation, let dev = registry[req.key] else { return }
            credentials[req.key] = creds
            apply(asUpdate(info, dev))
            if req.then == .logIn { show(tr(format: "%@: logged in", label(dev))) }
            checkingLogin.remove(req.key)
            if req.then != .logIn { await open(req.then, req.key) }
            if req.forAll { await unlockOthers(except: req.key, creds) }
        } catch VapixError.noUser {
            guard gen == generation else { return }
            credentials[req.key] = nil
            apply(AxisDevice(serial: d.serial, ip: d.ip, port: d.port, needsSetup: true, online: true))
            show("\(label(d)): \(VapixError.noUser.localizedDescription)")
        } catch let e as VapixError where e.isAuth {
            guard gen == generation else { return }
            setAuth(req.key, ok: false)
            checkingLogin.remove(req.key)
            requestLogin(req.key, error: e.localizedDescription, then: req.then)
        } catch {
            guard gen == generation else { return }
            show("\(label(d)): \(userMessage(for: error, host: d.ip))")
        }
    }

    /// Other reachable devices without a checked login (locked, not logged in or wrong
    /// password), but not in factory state.
    public func loginCandidates(except key: String) -> [String] {
        registry.all.filter {
            $0.key != key && $0.online && !$0.ip.isEmpty && !$0.unlocked && $0.needsSetup != true
        }.map(\.key)
    }

    /// Tries the credentials on all other candidates and reports the result.
    private func unlockOthers(except key: String, _ creds: Credentials) async {
        let keys = loginCandidates(except: key)
        guard !keys.isEmpty else { return }
        let gen = generation
        let targets = keys.compactMap { k in registry[k].map { (k, client($0, creds)) } }
        for (k, _) in targets { checkingLogin.insert(k) }
        var ok = 0
        await withTaskGroup(of: (String, AxisDevice?).self) { group in
            for (k, c) in targets {
                group.addTask { (k, try? await loginInfo(c)) }
            }
            for await (k, info) in group {
                checkingLogin.remove(k)
                // Other credentials: the status stays as it is
                guard gen == generation, let info, let dev = registry[k] else { continue }
                ok += 1
                credentials[k] = creds
                apply(asUpdate(info, dev))
            }
        }
        guard gen == generation else { return }
        switch ok {
        case keys.count: show(tr(format: "Credentials valid on all %d other devices", ok))
        case 0: show(tr("Credentials not valid on any other device"))
        default: show(tr(format: "Credentials valid on %d of %d other devices", ok, keys.count))
        }
    }

    /// Reads locked information with known credentials once discovery has queried the device
    /// (cameras often show up with their link-local address first).
    private func refreshInfo(_ key: String) {
        guard let d = registry[key], let creds = credentials[key], !d.unlocked, !d.ip.isEmpty, d.online,
              d.enriched, !checkingLogin.contains(key) else { return }
        checkingLogin.insert(key)
        let gen = generation
        let ip = d.ip
        let c = client(d, creds)
        Task {
            let result: Result<AxisDevice, any Error>
            do { result = .success(try await loginInfo(c)) } catch { result = .failure(error) }
            guard gen == generation else { return } // searched again meanwhile
            checkingLogin.remove(key)
            switch result {
            case let .success(info):
                if let dev = registry[key] { apply(asUpdate(info, dev)) }
            case let .failure(e as VapixError) where e.isAuth:
                setAuth(key, ok: false)
            case .failure:
                if let dev = registry[key], dev.ip != ip { refreshInfo(key) } // address changed meanwhile
            }
        }
    }

    /// Records whether the credentials for `key` are valid (status column).
    func setAuth(_ key: String, ok: Bool) {
        guard let d = registry[key] else { return }
        var u = AxisDevice(serial: d.serial, ip: d.ip, port: d.port, online: d.online)
        if ok {
            u.unlocked = true
        } else {
            u.authFailed = true
            credentials[key] = nil
        }
        apply(u)
    }

    func client(_ d: AxisDevice, _ c: Credentials) -> VapixClient {
        VapixClient(host: d.ip, port: d.port, user: c.user, password: c.password,
                    httpsOnly: httpsOnly, httpsPort: options.httpsPort)
    }
}

/// Name, otherwise IP.
public func label(_ d: AxisDevice) -> String { d.name.isEmpty ? d.ip : d.name }

/// Checks the credentials and reads model, firmware and the configured host name. The result
/// is a device update without identity (see `asUpdate`).
public func loginInfo(_ c: VapixClient) async throws -> AxisDevice {
    try await c.checkLogin()
    let info = try await c.basicInfo()
    var out = AxisDevice(model: info.model, firmware: info.firmware, unlocked: true, online: true)
    if let n = try? await c.network(), !n.hostname.isEmpty {
        out.hostname = n.hostname.lowercased()
        out.hostnameSet = true
    }
    return out
}

/// Adds the identity of the device to a `loginInfo` result.
public func asUpdate(_ info: AxisDevice, _ dev: AxisDevice) -> AxisDevice {
    var u = info
    u.serial = dev.serial
    u.ip = dev.ip
    u.port = dev.port
    return u
}
