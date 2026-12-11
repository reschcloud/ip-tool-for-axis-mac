// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Network
import os

// Browsers can't open a link-local URL with zone (“http://[fe80::1%25en0]/”). The app
// therefore forwards a local TCP port via the right interface to the device and opens
// http(s)://127.0.0.1:<port>/. Reference: Linux internal/axis/forward.go

/// Keeps one local port open per target until `close` is called.
public final class Forwarder: Sendable {
    private let listeners = OSAllocatedUnfairLock(initialState: [String: (NWListener, Int)]())
    private let queue = DispatchQueue(label: "iptoolforaxis.forwarder")

    public init() {}

    /// The local address (“127.0.0.1:41234”) for `host` (IPv6 with zone) and `port`.
    public func local(host: String, port: Int) throws -> String {
        let target = joinHostPort(host, port)
        if let (_, p) = listeners.withLock({ $0[target] }) { return "127.0.0.1:\(p)" }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        let failure = OSAllocatedUnfairLock<NWError?>(initialState: nil)
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case let .failed(e): failure.withLock { $0 = e }; ready.signal()
            default: break
            }
        }
        let q = queue
        l.newConnectionHandler = { client in
            guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return client.cancel() }
            let remote = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
            Forwarder.pipe(client, remote, queue: q)
        }
        l.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success, failure.withLock({ $0 }) == nil, let p = l.port else {
            l.cancel()
            throw failure.withLock { $0 } ?? NWError.posix(.ETIMEDOUT)
        }
        listeners.withLock { $0[target] = (l, Int(p.rawValue)) }
        return "127.0.0.1:\(p.rawValue)"
    }

    /// Stops all forwardings (existing connections run out).
    public func close() {
        listeners.withLock { ls in
            for (l, _) in ls.values { l.cancel() }
            ls.removeAll()
        }
    }

    private static func pipe(_ a: NWConnection, _ b: NWConnection, queue: DispatchQueue) {
        let stop: @Sendable () -> Void = { a.cancel(); b.cancel() }
        b.stateUpdateHandler = { state in
            switch state {
            case .ready:
                copy(a, b, stop)
                copy(b, a, stop)
            case .failed, .waiting: stop()
            default: break
            }
        }
        a.start(queue: queue)
        b.start(queue: queue)
    }

    private static func copy(_ from: NWConnection, _ to: NWConnection, _ stop: @escaping @Sendable () -> Void) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
            if let data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { e in
                    if e != nil { stop() } else if !done && error == nil { copy(from, to, stop) }
                })
            }
            if done || error != nil {
                to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                if error != nil { stop() }
            } else if data == nil || data!.isEmpty {
                copy(from, to, stop)
            }
        }
    }
}
