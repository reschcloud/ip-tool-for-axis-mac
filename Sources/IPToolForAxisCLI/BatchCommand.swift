// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import Foundation

// `batch`: configure several devices one after another.
// Reference: Linux cmd/ip-tool-for-axis-cli/batch.go

func cmdBatch(_ args: [String]) async throws {
    if args.contains(where: { $0 == "-h" || $0 == "--help" || $0 == "-help" }) {
        print(tr(batchUsage), terminator: "")
        return
    }
    let a = try Arguments(args, valueFlags: ["u", "freq", "mount", "ip", "gw", "dns", "order", "csv", "hostname", "nr",
                                             "tz", "ntp", "t", "log"],
                          boolFlags: ["init", "ipv6", "dhcp", "dry-run", "y"])
    var s = BatchSettings()
    s.user = a["u"] ?? "root"
    s.initPassword = a.bool("init")
    guard let order = BatchOrder(rawValue: a["order"] ?? "serial") else { throw UsageError(tr("-order: serial, ip or name")) }
    s.order = order
    s.hostnamePattern = a["hostname"] ?? ""
    guard let nr = Int(a["nr"] ?? "1") else { throw UsageError(tr("-nr: a number")) }
    s.firstNumber = nr
    s.timeZone = a["tz"] ?? ""
    if s.initPassword { s.setup = try setupArguments(a) }
    if a.bool("dhcp") && a["ip"] != nil { throw UsageError(tr("-dhcp and -ip exclude each other")) }
    if a.bool("dhcp") {
        s.setNetwork = true
        s.dhcp = true
    } else if let r = a["ip"] {
        let parts = r.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw UsageError(tr("-ip needs a prefix, e.g. 10.0.0.20/24")) }
        s.setNetwork = true
        s.startIP = parts[0]
        do { s.prefix = try parsePrefix(parts[1]) } catch { throw UsageError(error.message) }
        s.gateway = a["gw"] ?? ""
    }
    if let dns = a["dns"], !dns.isEmpty { s.dns = dns.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
    if let ntp = a["ntp"], !ntp.isEmpty {
        s.setNTP = true
        s.ntp = ntpFromArgument(ntp, old: nil)
    }
    var plan: [Batch.PlanRow]?
    if let path = a["csv"] {
        let data: Data
        do { data = try Data(contentsOf: URL(fileURLWithPath: path)) } catch { throw UsageError(error.localizedDescription) }
        do { plan = try Batch.parsePlan(data) } catch { throw UsageError(error.message) }
        if !s.setNetwork && plan!.contains(where: { !$0.ip.isEmpty }) {
            throw UsageError(tr("The CSV plan contains IP addresses – please specify -ip START/PREFIX (prefix and range check), e.g. -ip 10.0.0.1/24"))
        }
    }
    if !s.setNetwork && !s.setNTP && s.timeZone.isEmpty && s.hostnamePattern.isEmpty && plan == nil && !s.initPassword {
        throw UsageError(tr("Nothing to do – see ip-tool-for-axis-cli batch -h"))
    }
    guard let duration = parseDuration(a["t"] ?? "5") else { throw UsageError(tr(format: "Invalid search duration “%@”", a["t"] ?? "")) }

    printErr(tr("Discovering devices …"))
    let warned = WarnOnce()
    let all = try await discoverDevices(for: duration, options: DiscoveryOptions(httpsOnly: httpsOnly)) { w in
        if warned.first(w) { printErr(tr(format: "Note: %@", w)) }
    }
    let wanted = a.positional.isEmpty ? (plan ?? []).map(\.serial) : a.positional
    guard !wanted.isEmpty else { throw UsageError(tr("No devices given (serial numbers/IPs or -csv)")) }
    let (devs, missing) = Batch.pick(all, wanted)
    if !missing.isEmpty {
        throw VapixError.failed(tr(format: "Not found: %@ (extend the search duration with -t?)", missing.joined(separator: ", ")))
    }
    var as_: [Assignment]
    do { as_ = try Batch.plan(devs, s, all: all) } catch { throw UsageError(error.message) }
    if let plan {
        Batch.apply(plan, to: &as_)
        Batch.check(&as_, s, all: all)
    }
    await Batch.markUsedAddresses(&as_)
    print(Batch.planTable(as_))
    if s.initPassword && !s.setup.isEmpty {
        print(tr(format: "Devices in factory state additionally: %@", s.setup.summary))
    }
    let bad = as_.filter { !$0.ok }.count
    if bad > 0 { throw VapixError.failed(tr(format: "%d device(s) with problems – please correct the plan", bad)) }
    if a.bool("dry-run") { return }
    if !a.bool("y") && !confirm(tr(format: "Configure %d device(s) now? [y/N] ", as_.count)) {
        throw VapixError.failed(tr("Cancelled"))
    }
    s.password = ProcessInfo.processInfo.environment["AXIS_PASSWORD"] ?? ""
    if s.password.isEmpty {
        s.password = try readPassword(tr(format: "Password for %@: ", s.user))
        if s.initPassword, try readPassword(tr("Repeat: ")) != s.password {
            throw VapixError.failed(tr("Passwords do not match"))
        }
    }
    if s.initPassword && s.password.count < 8 { throw VapixError.failed(tr("Please use at least 8 characters")) }
    let plan_ = as_
    let res = await Batch.run(as_, s, httpsOnly: httpsOnly) { e in
        let label = "[\(e.index + 1)/\(plan_.count)] \(plan_[e.index].device.serial)"
        if !e.done {
            print("\(label): \(e.step) …")
        } else if let err = e.error {
            print("\(label): " + tr(format: "ERROR – %@", err))
        } else {
            print("\(label): " + tr("done"))
        }
    }
    let failed = res.filter { $0.error != nil }.count
    if let path = a["log"] {
        try Batch.resultsCSV(res).write(toFile: path, atomically: true, encoding: .utf8)
        print(tr(format: "Log: %@", path))
    }
    print(tr(format: "%d of %d device(s) configured successfully.", res.count - failed, res.count))
    if failed > 0 { throw VapixError.failed(tr(format: "%d device(s) failed", failed)) }
}

let batchUsage = """
    ip-tool-for-axis-cli batch – configure several devices one after another

    Usage: ip-tool-for-axis-cli batch [options] [DEVICE …]
      DEVICE = serial number or current IP. None given: all devices from -csv.

    Access:
      -u root                 user (password from $AXIS_PASSWORD or prompt)
      -init                   create the first administrator on devices in factory state
      -freq 50                also set the power line frequency (50, 60; 0 = don't change)
      -mount ceiling          also set the mounting position (ceiling, wall, desk, none)
      -ipv6=true              also enable/disable IPv6 on the cameras
    Network (omit = unchanged):
      -dhcp                   IPv4 via DHCP
      -ip START/PREFIX        sequential static addresses, e.g. 10.0.0.20/24
      -gw G  -dns A,B         gateway, DNS servers
      -order serial|ip|name   order of address assignment (default serial)
      -csv PLAN               assignment from CSV: serial;IP;host name (overrides -ip/-hostname)
    Host name, time:
      -hostname PATTERN       # = sequential number (## → 01, 02 …), @ = last octet of the IP,
                              e.g. camera-## or cam-@
      -nr 1                   start value for #
      -tz Europe/Vienna       time zone
      -ntp dhcp|off|S1,S2     NTP
    Run:
      -t 5s                   discovery duration
      -dry-run                only show the plan
      -y                      run without confirmation
      -log FILE.csv           write a log

    """
