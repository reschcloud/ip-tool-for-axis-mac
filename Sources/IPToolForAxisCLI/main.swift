// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

// ip-tool-for-axis-cli – command line tool to find and configure Axis devices.
// Reference: Linux cmd/ip-tool-for-axis-cli/main.go

import AxisCore
import Darwin
import Foundation

func printErr(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

var args = Array(CommandLine.arguments.dropFirst())
// Strip arguments that macOS interprets itself (e.g. -AppleLanguages '(en)')
while let i = args.firstIndex(where: { $0.hasPrefix("-Apple") || $0.hasPrefix("-NS") }), i + 1 < args.count {
    args.removeSubrange(i...(i + 1))
}
let httpsOnly = args.contains { $0 == "--https-only" || $0 == "-https-only" }
    || ["1", "true", "yes"].contains(ProcessInfo.processInfo.environment["AXIS_HTTPS_ONLY"]?.lowercased() ?? "")
args.removeAll { $0 == "--https-only" || $0 == "-https-only" }

/// Device the current command talks to (for error messages and the subnet note).
nonisolated(unsafe) var currentHost = ""

// MARK: - Commands

func cmdList(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["t"], repeatedFlags: ["ip"], boolFlags: ["json", "csv"])
    guard a.positional.isEmpty else { throw UsageError(tr(format: "Unknown option %@", a.positional[0])) }
    guard let duration = parseDuration(a["t"] ?? "5") else {
        throw UsageError(tr(format: "Invalid search duration “%@”", a["t"] ?? ""))
    }
    if a.bool("json") && a.bool("csv") { throw UsageError(tr("-json and -csv exclude each other")) }
    let warned = WarnOnce()
    let devices: [AxisDevice]
    do {
        devices = try await discoverDevices(for: duration, manual: a.list("ip"),
                                            options: DiscoveryOptions(httpsOnly: httpsOnly)) { w in
            if warned.first(w) { printErr(tr(format: "Note: %@", w)) }
        }
    } catch let e as ConfigError {
        throw UsageError(e.message)
    }
    if a.bool("json") {
        FileHandle.standardOutput.write(try devicesJSON(devices, httpsOnly: httpsOnly))
        return
    }
    if a.bool("csv") {
        print(devicesCSV(devices, httpsOnly: httpsOnly), terminator: "")
        return
    }
    if devices.isEmpty {
        printErr(tr("No devices found."))
        return
    }
    print(deviceTable(devices, httpsOnly: httpsOnly))
    for n in noRouteNotes(devices) { printErr(n) }
}

/// Prints each warning only once.
final class WarnOnce: @unchecked Sendable {
    private var seen = Set<String>()
    private let lock = NSLock()
    func first(_ s: String) -> Bool { lock.withLock { seen.insert(s).inserted } }
}

func cmdInfo(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["u"])
    let (host, port) = try parseHostPort(try a.single())
    let user = a["u"] ?? "root"
    currentHost = host
    let fields = try await deviceInfo(host: host, port: port, httpsOnly: httpsOnly) {
        try await login(host: host, port: port, user: user)
    }
    print(formatFields(fields))
}

func cmdInit(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["u", "freq", "mount"], boolFlags: ["ipv6"])
    let (host, port) = try parseHostPort(try a.single())
    currentHost = host
    let user = a["u"] ?? "root"
    let setup = try setupArguments(a)
    var password = ProcessInfo.processInfo.environment["AXIS_PASSWORD"] ?? ""
    var repeated = password
    if password.isEmpty {
        password = try readPassword(tr("New password: "))
        repeated = try readPassword(tr("Repeat: "))
    }
    try validateInitialPassword(user: user, password: password, repeated: repeated)
    let c = VapixClient(host: host, port: port, httpsOnly: httpsOnly)
    if !(await c.isSecure()) && !httpsOnly {
        printErr(tr("Warning: the device does not offer HTTPS – the password is sent unencrypted."))
    }
    try await c.createInitialUser(user, password: password)
    print(tr(format: "User “%@” created.", user))
    guard !setup.isEmpty else { return }
    do {
        let skipped = try await c.with(user: user, password: password).applyInitialSetup(setup)
        if setup.powerFrequency != 0 && !skipped.contains(.powerFrequency) {
            print(tr(format: "Power line frequency: %d Hz", setup.powerFrequency))
        }
        if let v = setup.ipv6, !skipped.contains(.ipv6) { print("IPv6: " + (v ? tr("enabled") : tr("disabled"))) }
        if let m = setup.mount, !skipped.contains(.mount) { print(tr(format: "Mounting position: %@", m.label)) }
        for s in skipped { print(tr(format: "%@: not supported by the device", s.label)) }
    } catch {
        throw VapixError.failed(tr(format: "power line frequency/mounting position: %@",
                                   userMessage(for: error, host: host)))
    }
}

func cmdNet(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["u", "ip", "gw", "hostname", "dns"], boolFlags: ["dhcp"])
    let (host, port) = try parseHostPort(try a.single())
    currentHost = host
    guard a.bool("dhcp") || a["ip"] != nil || a["hostname"] != nil || a["dns"] != nil else {
        throw UsageError(tr("Nothing to change – use -dhcp, -ip, -hostname or -dns"))
    }
    let c = try await login(host: host, port: port, user: a["u"] ?? "root")
    let cfg = try applyNetworkArguments(a, to: try await c.network())
    try await c.setNetwork(cfg)
    print(tr("Network settings applied."))
}

func cmdTime(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["u", "tz", "ntp"], boolFlags: ["sync"])
    let (host, port) = try parseHostPort(try a.single())
    currentHost = host
    let tz = a["tz"] ?? TimeZone.current.identifier
    var sync = a.bool("sync", default: true)
    let c = try await login(host: host, port: port, user: a["u"] ?? "root")
    if let arg = a["ntp"], !arg.isEmpty {
        let cfg = ntpFromArgument(arg, old: try? await c.ntp())
        try await c.setNTP(cfg)
        sync = sync && !cfg.enabled
    } else if let t = try? await c.ntp(), t.enabled {
        sync = false // the clock comes via NTP
    }
    try await c.setTime(timeZone: tz, syncNow: sync)
    if let t = try? await c.ntp() { print("NTP: " + describeNTP(t)) }
    print(tr("Date & time set."))
}

func cmdIdentify(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["u", "d"], boolFlags: ["stop"])
    let (host, port) = try parseHostPort(try a.single())
    currentHost = host
    guard let d = parseDuration(a["d"] ?? "30s") else {
        throw UsageError(tr(format: "Invalid duration “%@”", a["d"] ?? ""))
    }
    let c = try await login(host: host, port: port, user: a["u"] ?? "root")
    if a.bool("stop") {
        do {
            try await c.stopIdentify()
        } catch VapixError.notSupported {
            throw VapixError.failed(tr("This firmware cannot stop early – the LED stops by itself"))
        }
        print(tr("Stopped."))
        return
    }
    try await c.identify(duration: d)
    let secs = min(max(Int(d.components.seconds), 1), 3600)
    print(tr(format: "%@ signals for %d s (status LED, on some models a sound).", host, secs))
}

func cmdRestart(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["u"])
    let (host, port) = try parseHostPort(try a.single())
    currentHost = host
    let c = try await login(host: host, port: port, user: a["u"] ?? "root")
    try await c.restart()
    print(tr("Restart triggered."))
}

func cmdReset(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["u"], boolFlags: ["all", "y"])
    let (host, port) = try parseHostPort(try a.single())
    currentHost = host
    let c = try await login(host: host, port: port, user: a["u"] ?? "root")
    let what = a.bool("all") ? tr("All settings, users, passwords AND the IP settings")
        : tr("All settings, users and passwords (IP settings are kept)")
    if !a.bool("y") && !confirm(tr(format: "%@ on %@ will be deleted. Continue? [y/N] ", what, host)) {
        throw VapixError.failed(tr("Cancelled"))
    }
    try await c.factoryReset(keepNetwork: !a.bool("all"))
    print(tr("Loading factory defaults, the device restarts (about 1–2 minutes)."))
}

/// -freq/-mount/-ipv6 for commissioning (defaults: 50 Hz, ceiling, IPv6 on).
func setupArguments(_ a: Arguments) throws -> InitialSetup {
    guard let freq = Int(a["freq"] ?? "50"), [0, 50, 60].contains(freq) else {
        throw UsageError(tr("-freq: 50, 60 or 0 (don't change)"))
    }
    let mount: Mount?
    do { mount = try Mount.parse(a["mount"] ?? "ceiling") } catch { throw UsageError(error.message) }
    return InitialSetup(powerFrequency: freq, mount: mount, ipv6: a.bool("ipv6", default: true))
}

/// Client with checked credentials. Password from $AXIS_PASSWORD or prompted without echo.
func login(host: String, port: Int, user: String) async throws -> VapixClient {
    var password = ProcessInfo.processInfo.environment["AXIS_PASSWORD"] ?? ""
    if password.isEmpty {
        password = try readPassword(tr(format: "Password for %@@%@: ", user, host))
    }
    let c = VapixClient(host: host, port: port, user: user, password: password, httpsOnly: httpsOnly)
    try await c.checkLogin()
    return c
}

func readPassword(_ prompt: String) throws -> String {
    var buf = [CChar](repeating: 0, count: 1024)
    guard readpassphrase(prompt, &buf, buf.count, RPP_REQUIRE_TTY) != nil else {
        throw VapixError.failed(tr("No password entered"))
    }
    let pw = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    buf.withUnsafeMutableBufferPointer { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    guard !pw.isEmpty else { throw VapixError.failed(tr("No password entered")) }
    return pw
}

/// Asks a yes/no question on the terminal (default no).
func confirm(_ prompt: String) -> Bool {
    print(prompt, terminator: "")
    fflush(stdout)
    guard let line = readLine() else { return false }
    return ["y", "yes", "j", "ja"].contains(line.trimmingCharacters(in: .whitespaces).lowercased())
}

// MARK: - Main

let command = args.first ?? ""
let rest = Array(args.dropFirst())
do {
    switch command {
    case "list", "ls": try await cmdList(rest)
    case "info": try await cmdInfo(rest)
    case "init": try await cmdInit(rest)
    case "net": try await cmdNet(rest)
    case "time": try await cmdTime(rest)
    case "identify", "id": try await cmdIdentify(rest)
    case "restart": try await cmdRestart(rest)
    case "reset": try await cmdReset(rest)
    case "batch": try await cmdBatch(rest)
    case "firmware", "fw": try await cmdFirmware(rest)
    case "ptz": try await cmdPTZ(rest)
    case "version", "--version":
        print("ip-tool-for-axis-cli \(AppVersion.string)")
    case "", "-h", "--help", "help":
        print(tr(cliUsage), terminator: "")
        if command.isEmpty { exit(2) }
    default:
        throw UsageError(tr(format: "Unknown command “%@” (see ip-tool-for-axis-cli help)", command))
    }
} catch let e as UsageError {
    printErr(tr(format: "Error: %@", e.message))
    exit(2)
} catch {
    printErr(tr(format: "Error: %@", userMessage(for: error, host: currentHost)))
    // A connection failure to an address outside every local network: explain why (ADR 0010)
    if let e = error as? URLError, VapixClient.isConnectFailure(e) || e.code == .timedOut,
       let h = reachHint(currentHost), !h.command.isEmpty {
        printErr(reachHintText(h))
    }
    exit(1)
}
