// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Observation

// State and logic of the device list window, without SwiftUI so it can be tested.
// Reference: Linux cmd/ip-tool-for-axis/window.go (rescan, onDevice, refreshInfo, tick,
// manual devices) and actions.go (withLogin, askLogin, unlockOthers, loginInfo, subnetHelp).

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
    /// HTTP only: the password goes over the network unencrypted
    public var unencrypted = false
    /// Other devices the credentials can also be tried on
    public var otherCandidates: Int
    public var forAll: Bool
    /// What to do after a successful login
    public var then: DeviceAction = .logIn
}

/// A short message shown at the bottom of the window, optionally with a button.
public struct Notice: Identifiable, Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case stopIdentify(key: String)
    }

    public let id = UUID()
    public var text: String
    /// Explanation shown on hover
    public var detail: String?
    public var action: Action?
    /// How long the notice stays
    public var seconds = 6

    public var actionTitle: String? {
        switch action {
        case .stopIdentify: tr("Stop")
        case nil: nil
        }
    }
}

/// An error message that needs the user's attention.
public struct ErrorAlert: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var title: String
    public var message: String
}

/// “Camera in a different subnet” with the command that makes it reachable (ADR 0010).
public struct SubnetHint: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var title: String
    public var hint: NoRouteHint?
}

@MainActor @Observable
public final class DeviceList {
    public private(set) var registry = DeviceRegistry()
    public var selection = Set<String>()
    /// Discovery and monitoring are running
    public private(set) var running = false
    public private(set) var notice: Notice?
    /// An error of an action the user started: shown as an alert (notices vanish by themselves)
    public var errorAlert: ErrorAlert?
    /// Last reply of any device (indicator tooltip)
    public private(set) var lastReply: Date?
    public var loginRequest: LoginRequest?
    /// The view shows the corresponding dialog while one of these is set (see DeviceActions.swift)
    public var passwordRequest: PasswordRequest?
    public var changePasswordRequest: ChangePasswordRequest?
    public var networkRequest: NetworkRequest?
    public var timeRequest: TimeRequest?
    public var confirmation: Confirmation?
    public var subnetHint: SubnetHint?
    /// Manually added entries (as typed), stored in the preferences
    public private(set) var manual: [String]
    /// Setting “Use HTTPS only”
    public var httpsOnly: Bool {
        didSet {
            guard httpsOnly != oldValue else { return }
            prefs.httpsOnly = httpsOnly
            options.httpsOnly = httpsOnly
            show(httpsOnly ? tr("Encrypted connections (HTTPS) only")
                 : tr("HTTP is allowed again if a device doesn't offer HTTPS"))
            rescan()
        }
    }

    /// Devices whose login is being checked right now (status shows a spinner)
    public internal(set) var checkingLogin = Set<String>()
    /// Login queries running, also the silent background ones
    var infoRunning = Set<String>()
    /// Last login query per device
    var infoAt: [String: Date] = [:]
    var credentials: [String: Credentials] = [:]
    /// Old key → new key of re-keyed devices (IP → serial number): a running login check or
    /// action captured the old key and must find the device under its current one
    var renamed: [String: String] = [:]
    var lastUser = "root"
    var lastForAll = false
    let prefs: Preferences
    private(set) var options: DiscoveryOptions
    private var session: DiscoverySession?
    private var discovery: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    @ObservationIgnored let forwarder = Forwarder()
    /// Opens URLs (the app sets NSWorkspace)
    @ObservationIgnored public var urlOpener: (@MainActor (URL) -> Void)?
    /// Writes text to the clipboard (set by the app).
    @ObservationIgnored public var clipboardWriter: (@MainActor (String) -> Void)?
    /// Live view and firmware dialogs live in the app layer
    @ObservationIgnored public var extraActionHandler: (@MainActor (DeviceAction, String) -> Void)?
    /// Increases with every new search; results of older searches are dropped
    var generation = 0

    public init(options: DiscoveryOptions = DiscoveryOptions(), preferences: Preferences = Preferences()) {
        prefs = preferences
        var o = options
        o.httpsOnly = options.httpsOnly || preferences.httpsOnly
        self.options = o
        httpsOnly = o.httpsOnly
        manual = preferences.manual
    }

    public var devices: [AxisDevice] { registry.all }

    /// HTTPS port for new clients (only differs in tests)
    var httpsPort: Int { options.httpsPort }

    // MARK: - Discovery

    /// Clears the list and searches again; manual entries are monitored again.
    public func rescan() {
        discovery?.cancel()
        session?.stop()
        generation += 1
        registry = DeviceRegistry()
        selection = []
        checkingLogin = []
        infoRunning = []
        renamed = [:]
        let gen = generation
        let s = Discovery.start(options)
        session = s
        running = true
        for spec in manual {
            do {
                for e in try Manual.parse(spec) { e.devices.forEach(s.add) }
            } catch {
                show(tr(format: "Manual camera %@: %@", spec, error.localizedDescription))
            }
        }
        discovery = Task { [weak self] in
            for await event in s.events {
                guard let self, self.generation == gen else { break }
                switch event {
                case let .device(d): self.apply(d)
                case let .warning(w, detail): self.show(w, detail: detail, seconds: detail == nil ? 6 : 20)
                }
            }
        }
        if ticker == nil {
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    self?.tick()
                }
            }
        }
    }

    public func stop() {
        discovery?.cancel()
        session?.stop()
        ticker?.cancel()
        discovery = nil
        session = nil
        ticker = nil
        running = false
        forwarder.close()
    }

    /// Runs every second: devices without a sign of life go offline, information requiring a
    /// login is refreshed.
    func tick(now: Date = Date()) {
        registry.expire(now: now)
        for key in credentials.keys { refreshInfo(key) }
    }

    /// Merges a (partial) device update into the list.
    public func apply(_ d: AxisDevice) {
        let ch = registry.update(d)
        guard !ch.key.isEmpty else { return }
        if !ch.removed.isEmpty { moveState(from: ch.removed, to: ch.key) }
        if let seen = d.lastSeen, lastReply.map({ seen > $0 }) ?? true { lastReply = seen }
        refreshInfo(ch.key)
    }

    /// The current key of a device that may have been re-keyed since `key` was captured.
    func currentKey(_ key: String) -> String {
        var k = key
        for _ in 0..<8 {
            guard let n = renamed[k], n != k else { break }
            k = n
        }
        return k
    }

    /// Moves selection, credentials and query state when a device is re-keyed (IP → serial).
    private func moveState(from old: String, to key: String) {
        if selection.remove(old) != nil { selection.insert(key) }
        if let c = credentials.removeValue(forKey: old) { credentials[key] = c }
        if let t = infoAt.removeValue(forKey: old) { infoAt[key] = t }
        renamed[old] = key
        if checkingLogin.remove(old) != nil { checkingLogin.insert(key) }
        if infoRunning.remove(old) != nil { infoRunning.insert(key) }
    }

    // MARK: - State for the view

    /// A query is running whose result may change the status.
    public func isBusy(_ d: AxisDevice) -> Bool {
        d.online && (!d.enriched || checkingLogin.contains(d.key))
    }

    public func status(_ d: AxisDevice) -> DeviceStatus { d.status(httpsOnly: httpsOnly) }

    /// Clicking the status logs in, sets the initial password or explains the subnet problem.
    public func canClickStatus(_ d: AxisDevice) -> Bool {
        if status(d) == .noRoute { return true }
        guard d.online, !isBusy(d) else { return false }
        return [.notLoggedIn, .wrongPassword, .noPassword].contains(status(d))
    }

    public func statusClicked(_ key: String) {
        guard let d = registry[key] else { return }
        switch status(d) {
        case .noRoute: showSubnetHint(key)
        case .notLoggedIn, .wrongPassword: if d.online { requestLogin(key) }
        case .noPassword: if d.online { requestPassword(key) }
        default: break
        }
    }

    public func show(_ text: String, detail: String? = nil, action: Notice.Action? = nil, seconds: Int = 6) {
        notice = Notice(text: text, detail: detail, action: action, seconds: seconds)
    }

    /// Shows the error of an action the user started (alert).
    public func showError(_ title: String, _ message: String) {
        errorAlert = ErrorAlert(title: title, message: message)
    }

    public func dismissNotice(_ n: Notice) {
        if notice == n { notice = nil }
    }

    /// Forgets all credentials and resets the visible login state.
    public func forgetCredentials() {
        credentials = [:]
        infoAt = [:]
        registry.clearAuth()
        show(tr("Credentials forgotten – log in again when needed"))
    }

    /// The subnet hint for a device that cannot be reached (status “Different subnet”).
    public func showSubnetHint(_ key: String) {
        guard let d = registry[key] else { return }
        let used = registry.all.map(\.ipv4).filter { !$0.isEmpty }
        subnetHint = SubnetHint(title: label(d), hint: reachHint(d.ipv4, iface: d.iface, used: used))
    }

    // MARK: - Manual devices

    /// Parses the input, starts monitoring the new entries and stores them. Returns the
    /// number of cameras (ranges contain several).
    @discardableResult
    public func addManual(_ input: String) async throws -> Int {
        let entries = try await Task.detached { try Manual.parse(input) }.value
        var added: [ManualEntry] = []
        var seen = Set<String>()
        for e in entries where !manual.contains(e.spec) && seen.insert(e.spec).inserted { added.append(e) }
        guard !added.isEmpty else { throw ConfigError(tr("These cameras are already being monitored")) }
        for e in added {
            manual.append(e.spec)
            e.devices.forEach { session?.add($0) }
        }
        prefs.manual = manual
        let n = added.reduce(0) { $0 + $1.devices.count }
        show(n == 1 ? tr("Monitoring 1 camera") : tr(format: "Monitoring %d cameras", n))
        return n
    }

    /// The manual entry a device belongs to (context menu “Remove from list”).
    public func manualSpec(_ key: String) -> String? {
        registry[key].flatMap { Manual.spec(for: $0, in: manual) }
    }

    /// Stops monitoring an entry. The list is rebuilt by a new discovery run.
    public func removeManual(_ spec: String) {
        guard let i = manual.firstIndex(of: spec) else { return }
        manual.remove(at: i)
        prefs.manual = manual
        // Forget credentials of these devices, so a camera reusing the address doesn't get them
        if let entries = try? Manual.parse(spec) {
            let targets = entries.flatMap(\.devices)
            for d in registry.all where targets.contains(where: { Manual.sameTarget($0, d) }) {
                credentials[d.key] = nil
                infoAt[d.key] = nil
            }
        }
        rescan()
        show(tr(format: "No longer monitoring %@", spec))
    }

    // MARK: - Login

    /// Opens the login dialog for `key` (or the initial password dialog in factory state).
    public func requestLogin(_ key: String, error: String? = nil, then: DeviceAction = .logIn) {
        guard let d = registry[key], d.online, !d.ip.isEmpty else { return }
        if d.needsSetup == true || (d.canCreateUser && error == nil && then == .logIn) {
            // Factory state: there is no user to log in as – create one instead.
            if d.needsSetup == true { show(tr(format: "%@: no user yet – set a password first", label(d))) }
            requestPassword(key)
            return
        }
        if loginRequest?.key == key && error == nil { return } // already open
        let others = loginCandidates(except: key).count
        loginRequest = LoginRequest(key: key, title: "\(label(d)) (\(d.ip))",
                                    user: credentials[key]?.user ?? lastUser, error: error,
                                    unencrypted: d.https == false, otherCandidates: others,
                                    forAll: others > 0 && lastForAll, then: then)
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
        // The device may be re-keyed meanwhile (the login reveals the serial number)
        defer { checkingLogin.remove(currentKey(req.key)) }
        do {
            let info = try await loginInfo(client(d, creds))
            let key = currentKey(req.key)
            guard gen == generation, let dev = registry[key] else { return }
            credentials[key] = creds
            infoAt[key] = Date()
            apply(asUpdate(info, dev))
            let now = currentKey(key)
            if req.then == .logIn { show(tr(format: "%@: logged in", label(dev))) }
            checkingLogin.remove(now)
            if req.then != .logIn { await open(req.then, now) }
            if req.forAll { await unlockOthers(except: now, creds) }
        } catch VapixError.noUser {
            guard gen == generation else { return }
            credentials[currentKey(req.key)] = nil
            apply(AxisDevice(serial: d.serial, ip: d.ip, port: d.port, needsSetup: true, online: true))
            show("\(label(d)): \(VapixError.noUser.localizedDescription)")
        } catch let e as VapixError where e.isAuth {
            guard gen == generation else { return }
            let key = currentKey(req.key)
            setAuth(key, ok: false)
            checkingLogin.remove(key)
            requestLogin(key, error: e.localizedDescription, then: req.then)
        } catch {
            guard gen == generation else { return }
            showError(label(d), userMessage(for: error, host: d.ip))
        }
    }

    /// Other reachable devices without a checked login (locked, not logged in or wrong
    /// password), but not in factory state and answering VAPIX.
    public func loginCandidates(except key: String) -> [String] {
        registry.all.filter {
            $0.key != key && $0.online && !$0.ip.isEmpty && !$0.unlocked && $0.needsSetup != true
                && ![.noVAPIX, .unresolved, .noRoute].contains($0.status())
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
            for await (old, info) in group {
                let k = currentKey(old)
                checkingLogin.remove(k)
                // Other credentials: the status stays as it is
                guard gen == generation, let info, let dev = registry[k] else { continue }
                ok += 1
                credentials[k] = creds
                infoAt[k] = Date()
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

    /// Reads model and firmware with the known credentials if the device does not reveal them
    /// anonymously – once discovery has queried the device (cameras often show up with their
    /// link-local address first), then silently every check interval (password changed?
    /// new firmware?).
    func refreshInfo(_ key: String) {
        guard let d = registry[key], let creds = credentials[key], !d.ip.isEmpty, d.online, d.enriched,
              !checkingLogin.contains(key), !infoRunning.contains(key) else { return }
        if let t = infoAt[key], Date().timeIntervalSince(t) < 10 { return }
        infoAt[key] = Date()
        infoRunning.insert(key)
        // Spinner only on the first check – the repetition runs silently
        let quiet = d.unlocked
        if !quiet { checkingLogin.insert(key) }
        let gen = generation
        let ip = d.ip
        let c = client(d, creds)
        Task {
            let result: Result<AxisDevice, any Error>
            do { result = .success(try await loginInfo(c)) } catch { result = .failure(error) }
            guard gen == generation else { return } // searched again meanwhile
            let key = currentKey(key)
            infoRunning.remove(key)
            checkingLogin.remove(key)
            switch result {
            case let .success(info):
                if let dev = registry[key] { apply(asUpdate(info, dev)) }
            case .failure(VapixError.noUser):
                credentials[key] = nil
                if let dev = registry[key] {
                    apply(AxisDevice(serial: dev.serial, ip: dev.ip, port: dev.port, needsSetup: true, online: dev.online))
                }
            case let .failure(e as VapixError) where e.isAuth:
                setAuth(key, ok: false)
            case .failure:
                if let dev = registry[key], dev.ip != ip { // address changed meanwhile
                    infoAt[key] = nil
                    refreshInfo(key)
                }
            }
        }
    }

    /// Records whether the credentials for `key` are valid (status column).
    public func setAuth(_ key: String, ok: Bool) {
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

    func client(_ d: AxisDevice, _ c: Credentials? = nil) -> VapixClient {
        d.client(user: c?.user ?? "", password: c?.password ?? "", httpsOnly: httpsOnly,
                 defaultHTTPSPort: options.httpsPort)
    }
}

/// Name, otherwise address.
public func label(_ d: AxisDevice) -> String { d.name.isEmpty ? d.ip : d.name }

/// Checks the credentials and reads model, firmware and the configured host name. The result
/// is a device update without identity (see `asUpdate`).
public func loginInfo(_ c: VapixClient) async throws -> AxisDevice {
    try await c.checkLogin()
    let info = try await c.basicInfo()
    var out = AxisDevice(serial: info.serial, model: info.model, firmware: info.firmware, unlocked: true, online: true)
    if let n = try? await c.network(), !n.hostname.isEmpty {
        out.hostname = n.hostname.lowercased()
        out.hostnameSet = true
    }
    return out
}

/// Adds the identity of the device to a `loginInfo` result.
public func asUpdate(_ info: AxisDevice, _ dev: AxisDevice) -> AxisDevice {
    var u = info
    // The list's serial is the identity; the login only supplies it for address-only entries
    if !dev.serial.isEmpty { u.serial = dev.serial }
    u.ip = dev.ip
    u.port = dev.port
    return u
}
