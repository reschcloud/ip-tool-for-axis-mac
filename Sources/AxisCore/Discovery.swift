// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Darwin
import Foundation

// Discovery runs on two tracks like AXIS IP Utility – Bonjour/mDNS (Bonjour.swift) and
// SSDP/UPnP (SSDP.swift) – and then monitors every device continuously: ping every 2 s
// (IPv4 first, IPv6 fallback for host names), VAPIX query every 10 s, IPv6 neighbors every
// 10 s. Manual devices use the same pipeline (ADR 0002, 0006).
// Reference: Linux internal/axis/discovery.go (Discover, discoverer)

/// Something discovery reports.
public enum DiscoveryEvent: Sendable, Equatable {
    /// Partial information about a device – merge it with `DeviceRegistry.update`.
    case device(AxisDevice)
    /// A discovery method does not work (the others keep running). `detail` explains the cause
    /// and what to do (tooltip in the app, second line in the CLI).
    case warning(String, detail: String? = nil)
}

/// Throws `PingError`.
public typealias PingFunction = @Sendable (String, Duration) async throws -> Duration
public typealias ResolveFunction = @Sendable (String) async -> (v4: [String], v6: [String])?

public struct DiscoveryOptions: Sendable {
    public var bonjour = true
    public var ssdp = true
    /// Enrich finds (model, factory state, HTTPS …)
    public var enrich = true
    /// Ping, re-query and resolve devices continuously
    public var monitor = true
    /// Look up IPv6 addresses in the neighbor table
    public var neighbors = true
    public var httpsOnly = false
    /// Only change in tests
    public var httpsPort = 443
    public var ssdpInterval: Duration = Monitoring.checkInterval
    /// How long to collect SSDP responses per round
    public var ssdpListen: Duration = .seconds(4)
    /// Only change in tests
    public var ssdpHost = "239.255.255.250"
    public var ssdpPort: UInt16 = 1900
    public var enrichInterval: TimeInterval = 10
    public var pingInterval: Duration = Monitoring.pingInterval
    /// Replaces ICMP in tests
    public var ping: PingFunction?
    /// Replaces DNS in tests
    public var resolve: ResolveFunction?

    public init(bonjour: Bool = true, ssdp: Bool = true, enrich: Bool = true, httpsOnly: Bool = false) {
        self.bonjour = bonjour; self.ssdp = ssdp; self.enrich = enrich; self.httpsOnly = httpsOnly
    }
}

/// A running discovery. It stops when `stop()` is called or the event stream is no longer
/// consumed.
public final class DiscoverySession: Sendable {
    public let events: AsyncStream<DiscoveryEvent>
    private let discoverer: Discoverer
    private let task: Task<Void, Never>

    init(_ opts: DiscoveryOptions) {
        let (stream, cont) = AsyncStream.makeStream(of: DiscoveryEvent.self)
        let d = Discoverer(opts, out: cont)
        let task = Task {
            await d.run()
            cont.finish()
        }
        cont.onTermination = { _ in task.cancel() }
        events = stream
        discoverer = d
        self.task = task
    }

    /// Starts monitoring a device that discovery didn't find (manual input).
    public func add(_ dev: AxisDevice) {
        guard dev.online else { return }
        Task { await discoverer.emit(dev) }
    }

    /// Stops monitoring a device (e.g. a removed manual entry).
    public func forget(_ dev: AxisDevice) {
        Task { await discoverer.forget(dev) }
    }

    public func stop() { task.cancel() }
}

public enum Discovery {
    /// Starts discovery and monitoring.
    public static func start(_ opts: DiscoveryOptions = DiscoveryOptions()) -> DiscoverySession {
        DiscoverySession(opts)
    }

    /// Searches until the stream is no longer consumed (or the consuming task is cancelled).
    public static func events(_ opts: DiscoveryOptions = DiscoveryOptions()) -> AsyncStream<DiscoveryEvent> {
        start(opts).events
    }
}

/// Host name → IPv4 and global IPv6 addresses (getaddrinfo, 5 s); `nil` if not resolvable.
public func resolveHost(_ host: String) async -> (v4: [String], v6: [String])? {
    await withCheckedContinuation { (cont: CheckedContinuation<(v4: [String], v6: [String])?, Never>) in
        let done = OSAllocatedUnfairLockBox()
        DispatchQueue.global().async {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            var res: UnsafeMutablePointer<addrinfo>?
            var v4: [String] = [], v6: [String] = []
            if getaddrinfo(host, nil, &hints, &res) == 0, let first = res {
                for p in sequence(first: first, next: { $0.pointee.ai_next }) {
                    guard let sa = p.pointee.ai_addr, let a = sockaddrIP(sa)?.withoutZone else { continue }
                    let s = a.description
                    if a.is4 { if !v4.contains(s) { v4.append(s) } } else if a.isGlobalUnicast, !v6.contains(s) { v6.append(s) }
                }
                freeaddrinfo(res)
                if done.first() { cont.resume(returning: (v4, v6)) }
            } else if done.first() {
                cont.resume(returning: nil)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if done.first() { cont.resume(returning: nil) } }
    }
}

/// A flag that is true exactly once (for racing continuations).
final class OSAllocatedUnfairLockBox: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    func first() -> Bool { lock.withLock { d in defer { d = true }; return !d } }
}

import os

/// The monitoring state. All mutation happens on the actor; network work runs in child tasks.
actor Discoverer {
    /// The address a device is monitored at (ping, query).
    struct Target {
        var serial = ""
        /// Address or host name
        var ip = ""
        var port = 0
        var scheme = ""
        var httpsPort = 0
        var online = false
        var source = ""
        /// Ping candidates, IPv4 first, then IPv6
        var pingIPs: [String] = []
        var resolvedIPv4 = ""
        var resolvedIPv6: [String] = []
        var iface = ""
        var resolvedAt: Date?
        var resolving = false
        /// Consecutive failed lookups
        var resolveFail = 0
        var resolveFailed = false
        var remote4: Bool?
        var remote6: Bool?

        var isHost: Bool { IPAddr(ip) == nil }
    }

    private let opts: DiscoveryOptions
    private let out: AsyncStream<DiscoveryEvent>.Continuation
    private let jobs: AsyncStream<@Sendable () async -> Void>
    private let jobsCont: AsyncStream<@Sendable () async -> Void>.Continuation
    private var targets: [String: Target] = [:]
    private var enrichedAt: [String: Date] = [:]
    private var enriching = Set<String>()
    private var enrichQueue: [AxisDevice] = []
    private var enrichActive = 0
    private var ifaces = Set<String>()
    private var pingWarned = false
    private static let maxEnrich = 16

    init(_ opts: DiscoveryOptions, out: AsyncStream<DiscoveryEvent>.Continuation) {
        self.opts = opts
        self.out = out
        (jobs, jobsCont) = AsyncStream.makeStream(of: (@Sendable () async -> Void).self)
    }

    func run() async {
        let jobs = self.jobs
        let opts = self.opts
        await withTaskGroup(of: Void.self) { group in
            // Network work of the actor runs here, so cancelling discovery cancels it too
            group.addTask {
                await withTaskGroup(of: Void.self) { inner in
                    for await job in jobs { inner.addTask(operation: job) }
                }
            }
            let emit: @Sendable (AxisDevice) -> Void = { dev in Task { await self.emit(dev) } }
            let warn: @Sendable (String) -> Void = { [out] in out.yield(.warning($0)) }
            if opts.bonjour {
                for type in Bonjour.types {
                    group.addTask { await Bonjour.browse(type, emit: emit, warn: warn) }
                }
            }
            if opts.ssdp {
                group.addTask { [out] in
                    // A failing round repeats every 10 s: report a warning once, again only
                    // after it changed or a round succeeded in between
                    var last: SSDP.Warning?
                    while !Task.isCancelled {
                        let w = await SSDP.round(host: opts.ssdpHost, port: opts.ssdpPort,
                                                 listen: opts.ssdpListen, emit: emit)
                        if let w, w != last { out.yield(.warning(w.text, detail: w.detail)) }
                        last = w
                        try? await Task.sleep(for: opts.ssdpInterval)
                    }
                }
            }
            if opts.monitor {
                group.addTask {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: opts.pingInterval)
                        if Task.isCancelled { break }
                        await self.monitorTick()
                    }
                }
            }
            if opts.neighbors {
                group.addTask {
                    var wait: Duration = .seconds(2) // find devices (and thus interfaces) first
                    while !Task.isCancelled {
                        try? await Task.sleep(for: wait)
                        if Task.isCancelled { break }
                        wait = await self.neighborTick() ? Monitoring.checkInterval : .seconds(2)
                    }
                }
            }
            await group.waitForAll()
        }
        jobsCont.finish()
    }

    private func spawn(_ job: @escaping @Sendable () async -> Void) { jobsCont.yield(job) }

    private func found(_ d: AxisDevice) { out.yield(.device(d)) }

    func emit(_ dev: AxisDevice) {
        if !dev.iface.isEmpty { ifaces.insert(dev.iface) }
        track(dev)
        found(dev)
        if !dev.ip.isEmpty { enrichSoon(dev) }
    }

    func forget(_ dev: AxisDevice) {
        targets[dev.key] = nil
        if !dev.serial.isEmpty { targets[dev.ip] = nil }
    }

    /// Remembers the address to monitor (routable before link-local, like `AxisDevice.merge`).
    private func track(_ dev: AxisDevice) {
        let key = dev.key
        guard !key.isEmpty else { return }
        if targets[key] == nil {
            guard !dev.gone && dev.online else { return }
            targets[key] = Target(serial: dev.serial, scheme: dev.scheme, httpsPort: dev.httpsPort, source: dev.source)
        }
        var t = targets[key]!
        if dev.gone { t.online = false } else if dev.online { t.online = true }
        if !dev.ip.isEmpty && !(isAnyLinkLocal(dev.ip) && !t.ip.isEmpty && !isAnyLinkLocal(t.ip)) {
            if t.ip != dev.ip {
                t.pingIPs = []; t.resolvedIPv4 = ""; t.resolvedIPv6 = []; t.iface = ""
                t.resolvedAt = nil; t.resolving = false; t.resolveFail = 0; t.resolveFailed = false
                t.remote4 = nil; t.remote6 = nil
            }
            t.ip = dev.ip
            t.port = dev.port
        }
        if !dev.scheme.isEmpty { t.scheme = dev.scheme }
        if dev.httpsPort != 0 { t.httpsPort = dev.httpsPort }
        if !dev.serial.isEmpty { t.serial = dev.serial }
        if let r = dev.remoteIPv4 { t.remote4 = r }
        if let r = dev.remoteIPv6 { t.remote6 = r }
        if let r = dev.resolveFailed { t.resolveFailed = r }
        targets[key] = t
        // Device was known only by address before (SSDP) → don't monitor it twice
        if !dev.serial.isEmpty && !dev.ip.isEmpty, let old = targets[dev.ip], old.serial.isEmpty, dev.ip != key {
            targets[dev.ip] = nil
        }
    }

    /// Queries `dev` if the last query of this address is older than the enrich interval.
    private func enrichSoon(_ dev: AxisDevice) {
        guard opts.enrich else { return }
        let ep = dev.endpoint
        if enriching.contains(ep) { return }
        if let t = enrichedAt[ep], Date().timeIntervalSince(t) < opts.enrichInterval { return }
        enrichedAt[ep] = Date()
        enriching.insert(ep)
        enrichQueue.append(dev)
        startEnrichments()
    }

    private func startEnrichments() {
        while enrichActive < Self.maxEnrich, !enrichQueue.isEmpty {
            let dev = enrichQueue.removeFirst()
            enrichActive += 1
            let opts = self.opts
            spawn {
                let upd = await Enrichment.enrich(dev, httpsOnly: opts.httpsOnly, httpsPort: opts.httpsPort)
                await self.enriched(dev, upd)
            }
        }
    }

    private func enriched(_ dev: AxisDevice, _ upd: AxisDevice?) {
        enrichActive -= 1
        enriching.remove(dev.endpoint)
        startEnrichments()
        guard let upd else { return }
        if !upd.serial.isEmpty {
            // Let the neighbor table find IPv6 addresses for manual IP targets too
            for (k, t) in targets where t.ip == dev.ip && (dev.port == 0 || t.port == dev.port) {
                targets[k]!.serial = upd.serial
            }
        }
        found(upd)
    }

    /// One monitoring round: resolve host names, re-query, ping.
    func monitorTick() {
        let now = Date()
        for (key, t) in targets where !t.ip.isEmpty {
            let isHost = t.isHost
            if isHost && !t.resolving && (t.resolvedAt.map { now.timeIntervalSince($0) >= Monitoring.resolveTTL } ?? true) {
                targets[key]!.resolving = true
                let host = t.ip
                let resolve = opts.resolve ?? { await resolveHost($0) }
                spawn {
                    let r = await resolve(host)
                    await self.resolved(key: key, host: host, r)
                }
            }
            var dev = update(for: t)
            dev.online = true
            enrichSoon(dev)
            let cands = isHost ? t.pingIPs : [t.ip]
            if cands.isEmpty {
                // Host name not resolved (yet): report the state without a sign of life.
                found(update(for: t))
                continue
            }
            let ping: PingFunction = opts.ping ?? { addr, timeout in try await Ping.ping(addr, timeout: timeout) }
            spawn {
                let r = await Ping.pingAny(cands, timeout: Monitoring.pingTimeout, using: ping)
                await self.pinged(t, r)
            }
        }
    }

    /// An update with the monitored address and what is known about it.
    private func update(for t: Target) -> AxisDevice {
        var u = AxisDevice(serial: t.serial, ip: t.ip, port: t.port, source: t.source, scheme: t.scheme,
                           httpsPort: t.httpsPort, iface: t.iface, ipv6: t.resolvedIPv6)
        u.resolvedIPv4 = t.resolvedIPv4
        u.resolveFailed = t.isHost ? t.resolveFailed : nil
        u.remoteIPv4 = t.remote4
        u.remoteIPv6 = t.remote6
        return u
    }

    private func pinged(_ t: Target, _ r: (rtt: Duration?, used: String, noReply: Bool, error: PingError?)) {
        var u = update(for: t)
        if let e = r.error, !r.noReply {
            if !pingWarned {
                pingWarned = true
                let msg = if case let .failed(m) = e { m } else { "" }
                out.yield(.warning(tr(format: "Ping not possible (%@) – reachability via HTTP only", msg)))
            }
            found(u) // still report the resolved addresses/route: they don't depend on ping
            return
        }
        let now = Date()
        u.pingAt = now
        u.ping = r.rtt
        u.pingAddr = r.used
        if r.rtt != nil {
            u.online = true
            u.lastSeen = now
        }
        found(u)
    }

    /// Stores the addresses of a host name for ping and display.
    private func resolved(key: String, host: String, _ r: (v4: [String], v6: [String])?) {
        guard var t = targets[key], t.ip == host else { return }
        t.resolvedAt = Date()
        t.resolving = false
        func clear() {
            t.pingIPs = []; t.resolvedIPv4 = ""; t.resolvedIPv6 = []; t.iface = ""
            t.remote4 = nil; t.remote6 = nil
        }
        if let r {
            let cands = Array(r.v4.prefix(2)) + Array(r.v6.prefix(1))
            if cands.isEmpty {
                // resolved, but no usable address (e.g. only link-local)
                t.resolveFail = 0
                t.resolveFailed = true
                clear()
            } else {
                t.resolveFail = 0
                t.resolveFailed = false
                t.pingIPs = cands
                t.resolvedIPv4 = r.v4.first ?? ""
                t.resolvedIPv6 = r.v6
                let primary = r.v4.first ?? r.v6.first ?? ""
                t.iface = primary.isEmpty ? "" : ifaceForIP(primary)
                t.remote4 = r.v4.first.flatMap(isRemoteIP)
                t.remote6 = r.v6.first.flatMap(isRemoteIP)
            }
        } else {
            t.resolveFail += 1
            t.resolveFailed = true
            // Don't keep showing/pinging an address that DNS no longer returns.
            if t.resolveFail >= 2 { clear() }
        }
        targets[key] = t
    }

    /// Addresses all IPv6 nodes on every interface with discovered devices and matches the
    /// neighbor table entries to the devices by MAC (= serial number). `false` = no interface yet.
    func neighborTick() async -> Bool {
        let ifs = ifaces
        guard !ifs.isEmpty else { return false }
        for i in ifs { await Ping.pingAllNodes(i) }
        try? await Task.sleep(for: .seconds(1))
        let nb = await neighbors6()
        let byMAC = Dictionary(grouping: nb, by: \.mac)
        for t in targets.values where t.online && !t.serial.isEmpty {
            // complete list (even empty) so that vanished addresses are dropped
            var u = AxisDevice(serial: t.serial)
            u.ipv6Full = true
            for n in byMAC[t.serial] ?? [] {
                u.ipv6.append(n.addr)
                u.iface = n.iface
            }
            found(u)
        }
        return true
    }
}
