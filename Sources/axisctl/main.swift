// SPDX-License-Identifier: GPL-3.0-or-later

// axisctl – command line tool to find and configure Axis devices.
// Reference: axis_ip_tool_linux/cmd/axisctl/main.go

import AxisCore
import Darwin
import Foundation

func printErr(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

var args = Array(CommandLine.arguments.dropFirst())
// Strip arguments that macOS interprets itself (e.g. -AppleLanguages '(en)')
if let i = args.firstIndex(where: { $0.hasPrefix("-Apple") || $0.hasPrefix("-NS") }), i + 1 < args.count {
    args.removeSubrange(i...(i + 1))
}
let httpsOnly = args.contains { $0 == "--https-only" || $0 == "-https-only" }
    || ["1", "true", "yes"].contains(ProcessInfo.processInfo.environment["AXIS_HTTPS_ONLY"]?.lowercased() ?? "")
args.removeAll { $0 == "--https-only" || $0 == "-https-only" }

// MARK: - Commands

func cmdList(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["t"])
    guard a.positional.isEmpty else { throw UsageError(tr(format: "Unknown option %@", a.positional[0])) }
    guard let duration = parseDuration(a["t"] ?? "5") else {
        throw UsageError(tr(format: "Invalid search duration “%@”", a["t"] ?? ""))
    }
    let collector = Task {
        var registry = DeviceRegistry()
        var warned = Set<String>()
        for await event in Discovery.events(DiscoveryOptions(httpsOnly: httpsOnly)) {
            switch event {
            case let .device(d):
                registry.update(d)
            case let .warning(w):
                if warned.insert(w).inserted { printErr(tr(format: "Note: %@", w)) }
            }
        }
        return registry
    }
    try? await Task.sleep(for: duration)
    collector.cancel()
    let devices = await collector.value.all
    if devices.isEmpty {
        printErr(tr("No devices found."))
    } else {
        print(deviceTable(devices, httpsOnly: httpsOnly))
    }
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

/// Device the current command talks to (for error messages).
nonisolated(unsafe) var currentHost = ""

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

// MARK: - Main

let command = args.first ?? ""
let rest = Array(args.dropFirst())
do {
    switch command {
    case "list", "ls":
        try await cmdList(rest)
    case "info":
        try await cmdInfo(rest)
    case "version", "--version":
        print("axisctl \(AxisIPToolVersion.string)")
    case "", "-h", "--help", "help":
        print(tr(axisctlUsage), terminator: "")
        if command.isEmpty { exit(2) }
    case "init", "net", "time", "restart", "reset", "batch":
        printErr(tr(format: "axisctl: “%@” is not implemented yet", command))
        exit(2)
    default:
        throw UsageError(tr(format: "Unknown command “%@” (see axisctl help)", command))
    }
} catch let e as UsageError {
    printErr(tr(format: "Error: %@", e.message))
    exit(2)
} catch {
    printErr(tr(format: "Error: %@", userMessage(for: error, host: currentHost)))
    exit(1)
}
