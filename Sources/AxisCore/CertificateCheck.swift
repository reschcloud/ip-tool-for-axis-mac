// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Network
import os
import Security

// Is the device's HTTPS certificate valid for its host name? Display only (green lock): VAPIX
// and the browser forwarding keep accepting any certificate (ADR 0005, ADR 0015).

enum CertificateCheck {
    private static let ttl: TimeInterval = 60
    private static let cache = OSAllocatedUnfairLock(initialState: [String: (valid: Bool, at: Date)]())

    /// TLS handshake with `address` (SNI = `hostname`); the certificate chain is evaluated
    /// against the system trust store and `hostname`. `nil` if no handshake took place.
    static func valid(address: String, port: Int, hostname: String) async -> Bool? {
        let key = "\(address)|\(port)|\(hostname)"
        if let e = cache.withLock({ $0[key] }), Date().timeIntervalSince(e.at) < ttl { return e.valid }
        guard let result = await handshake(address: address, port: port, hostname: hostname) else { return nil }
        cache.withLock { $0[key] = (result, Date()) }
        return result
    }

    private static func handshake(address: String, port: Int, hostname: String) async -> Bool? {
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        let verdict = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let t = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(t.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(t.securityProtocolOptions, hostname)
        sec_protocol_options_set_verify_block(t.securityProtocolOptions, { _, trustRef, done in
            let trust = sec_trust_copy_ref(trustRef).takeRetainedValue()
            SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, hostname as CFString))
            let ok = SecTrustEvaluateWithError(trust, nil)
            verdict.withLock { $0 = ok }
            done(true) // the handshake goes on either way; only the verdict counts
        }, .global())
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 3
        let params = NWParameters(tls: t, tcp: tcp)
        params.preferNoProxies = true
        let conn = NWConnection(host: NWEndpoint.Host(address), port: p, using: params)
        let finished = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool?, Never>) in
                let finish: @Sendable () -> Void = {
                    let first = finished.withLock { f in defer { f = true }; return !f }
                    guard first else { return }
                    conn.cancel()
                    cont.resume(returning: verdict.withLock { $0 })
                }
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready, .failed, .cancelled, .waiting: finish()
                    default: break
                    }
                }
                conn.start(queue: .global())
                DispatchQueue.global().asyncAfter(deadline: .now() + 4) { finish() }
            }
        } onCancel: {
            conn.cancel()
        }
    }
}

extension AxisDevice {
    /// The name the HTTPS certificate should be valid for: a host name entered instead of an
    /// address, otherwise the host name (mDNS names with “.local”); "" if none is known.
    public var certificateHostname: String {
        if !ip.isEmpty && IPAddr(ip) == nil { return ip }
        return hostname.isEmpty ? "" : webHostname
    }
}
