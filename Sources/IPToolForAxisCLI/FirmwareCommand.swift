// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import Foundation

// `firmware`: compare with axis.com and update one or more devices.
// Reference: Linux cmd/ip-tool-for-axis-cli/main.go (cmdFirmware, prepareFirmware, upgradeFirmware)

let firmwareUsage = """
    Usage: ip-tool-for-axis-cli firmware <ip> [<ip> …] [options]

    Without -version/-file: shows the installed firmware and the versions on axis.com.
    With several devices, all are checked and downloaded first; after one confirmation
    they are updated one after another (an error does not stop the others). The password
    is asked once and reused; a device with a different password asks again.
    Downloading from axis.com needs a My Axis sign-in: sign in once in the app
    (Firmware → Sign In) or set $AXIS_MYAXIS_SESSION to the value of the
    axis_connect_session_sid cookie of www.axis.com.

      -u root                 user name
      -version V              update to this version from axis.com (“latest”, “lts”, “track” or e.g. 9.80.132)
      -file F.bin             update with a local firmware file
      -factory none|soft|hard factory defaults after the update (soft: keep network settings)
      -download-only          only download into the cache, don't update
      -y                      don't ask

    """

private struct FWJob {
    var host: String
    var client: VapixClient
    var info: AxisDevice
    var path: URL
}

func cmdFirmware(_ args: [String]) async throws {
    if args.contains(where: { $0 == "-h" || $0 == "--help" || $0 == "-help" }) {
        print(tr(firmwareUsage), terminator: "")
        return
    }
    let a = try Arguments(args, valueFlags: ["u", "version", "file", "factory"], boolFlags: ["y", "download-only"])
    guard !a.positional.isEmpty else { throw UsageError(tr("Specify at least one IP address")) }
    guard let factory = FactoryDefaultMode(rawValue: a["factory"] ?? "none") else {
        throw UsageError(tr("-factory: none, soft or hard"))
    }
    let version = a["version"] ?? "", file = a["file"] ?? ""
    if !version.isEmpty && !file.isEmpty { throw UsageError(tr("-version and -file exclude each other")) }
    let user = a["u"] ?? "root"
    let multi = a.positional.count > 1
    var password = ProcessInfo.processInfo.environment["AXIS_PASSWORD"] ?? ""
    var todo: [FWJob] = []
    var failed = 0
    for (i, target) in a.positional.enumerated() {
        if multi { print((i > 0 ? "\n" : "") + "[\(i + 1)/\(a.positional.count)] \(target)") }
        do {
            let (host, port) = try parseHostPort(target)
            currentHost = host
            if let j = try await prepare(host: host, port: port, user: user, password: &password, version: version, file: file) {
                todo.append(j)
            }
        } catch {
            if !multi { throw error }
            printErr(tr(format: "Error: %@", userMessage(for: error, host: target)))
            failed += 1
        }
    }
    if (version.isEmpty && file.isEmpty) || a.bool("download-only") || todo.isEmpty {
        return try summary(failed, a.positional.count)
    }
    print()
    for j in todo {
        print(tr(format: "Update %@ (%@) from %@ with %@", j.info.model, j.host, j.info.firmware, j.path.lastPathComponent))
    }
    if factory != .none { print(tr(format: "and reset to factory defaults (%@).", factory.rawValue)) }
    let what = todo.count > 1 ? tr(format: "%d devices are updated one after another; each restarts", todo.count)
        : tr("The device restarts")
    if !a.bool("y") && !confirm(tr(format: "%@ and is unavailable for several minutes. Continue? [y/N] ", what)) {
        throw VapixError.failed(tr("Cancelled"))
    }
    for (i, j) in todo.enumerated() {
        if multi { print("\n[\(i + 1)/\(todo.count)] \(j.info.model) (\(j.host))") }
        do {
            try await upgrade(j, factory: factory)
        } catch {
            if !multi { throw error }
            printErr(tr(format: "Error: %@", userMessage(for: error, host: j.host)))
            failed += 1
        }
    }
    try summary(failed, a.positional.count)
}

private func summary(_ failed: Int, _ total: Int) throws {
    if failed == 0 { return }
    throw VapixError.failed(total == 1 ? tr("Failed") : tr(format: "%d of %d devices failed", failed, total))
}

/// Logs in with the shared password (asked if empty, asked again once if rejected).
private func loginShared(host: String, port: Int, user: String, password: inout String) async throws -> VapixClient {
    for attempt in 0..<2 {
        if password.isEmpty || attempt > 0 { password = try readPassword(tr(format: "Password for %@@%@: ", user, host)) }
        let c = VapixClient(host: host, port: port, user: user, password: password, httpsOnly: httpsOnly)
        do {
            try await c.checkLogin()
            return c
        } catch VapixError.auth where attempt == 0 {
            printErr("\(host): \(VapixError.auth.localizedDescription)")
        }
    }
    throw VapixError.auth
}

private func prepare(host: String, port: Int, user: String, password: inout String, version: String,
                     file: String) async throws -> FWJob? {
    let c = try await loginShared(host: host, port: port, user: user, password: &password)
    let info = try await c.basicInfo()
    print(tr(format: "Device:    %@ (%@)", info.model, host))
    print(tr(format: "Installed: %@", info.firmware))
    if !file.isEmpty { return FWJob(host: host, client: c, info: info, path: URL(fileURLWithPath: file)) }
    let prod = (try? await c.productNumber()) ?? ""
    guard let p = try await FirmwareCatalog.shared.findProduct([prod, info.model]) else {
        throw VapixError.failed(tr(format: "No firmware for %@ on axis.com", info.model))
    }
    let versions = try await FirmwareCatalog.shared.versions(p)
    let cur = FWVersion(info.firmware)
    if let cur { print(tr(format: "Track:     %@", cur.trackName)) }
    let choices = firmwareChoices(current: cur, versions: versions)
    if choices.isEmpty { print(tr("axis.com:  no newer version")) }
    for c in choices { print("axis.com:  \(c.version)  (\(c.label))") }
    guard !version.isEmpty else { return nil }
    let want: FWVersion
    switch version.lowercased() {
    case "latest": guard let v = versions.first else { throw VapixError.failed(tr("No version on axis.com")) }; want = v
    case "lts": guard let v = versions.first(where: \.isLTS) else { throw VapixError.failed(tr("No LTS version on axis.com")) }; want = v
    case "track":
        guard let v = choices.first(where: { $0.labels.contains("Current track") })?.version else {
            print(tr("Already up to date on the current track."))
            return nil
        }
        want = v
    default:
        guard let v = FWVersion(version), versions.contains(v) else {
            throw VapixError.failed(tr(format: "Version %@ is not available on axis.com for %@", version, p.folder))
        }
        want = v
    }
    if let cur, cur == want {
        print(tr("Already installed."))
        return nil
    }
    let f = try await FirmwareCatalog.shared.file(p, want)
    guard let session = MyAxisSession.load() else { throw FirmwareError.myAxisLogin }
    let path = try await FirmwareCatalog.shared.download(f, session: session.value, progress: progressPrinter(tr("Downloading")))
    print()
    return FWJob(host: host, client: c, info: info, path: path)
}

private func upgrade(_ j: FWJob, factory: FactoryDefaultMode) async throws {
    let newVer = try await j.client.upgradeFirmware(j.path, factoryDefault: factory, progress: progressPrinter(tr("Uploading")))
    print()
    if factory != .none {
        print(tr(format: "Installing %@ and resetting to factory defaults – the device restarts.", newVer))
        return
    }
    try await j.client.waitForUpgrade(old: j.info.firmware, want: newVer) { s in
        switch s {
        case .installing: print(tr(format: "Installing %@ …", newVer))
        case .restarting: print(tr("Restarting …"))
        case .done: print(tr(format: "Updated to %@", newVer))
        }
    }
}

/// “Downloading … 42 %” on one line.
private func progressPrinter(_ what: String) -> @Sendable (Int64, Int64) -> Void {
    { done, total in
        guard total > 0 else { return }
        FileHandle.standardOutput.write(Data("\r\(what) … \(Int(Double(done) / Double(total) * 100)) %".utf8))
    }
}
