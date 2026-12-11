# 0002 – Dual-track discovery, continuous monitoring and the registry

- Status: accepted
- Date: 2026-12-11

## Context

Axis devices announce themselves differently depending on firmware and network setup, results
arrive at different times, and users expect an accurate online/offline state without searching
again. Linux solves this with a monitoring engine (ADR 0002 there).

## Decision

- Discover with Bonjour (NWBrowser for `_axis-video._tcp` and `_vapix-http._tcp`, resolved with
  dns_sd for host name, IPv4, IPv6 and interface) and SSDP (plain BSD UDP socket:
  Network.framework cannot receive the unicast replies to a multicast M-SEARCH).
- Feed all partial updates into `DeviceRegistry` (key = serial number, else address incl.
  non-default port; a later serial re-keys an address-only entry).
- Monitor continuously in the `Discoverer` actor: ping every 2 s (unprivileged ICMP datagram
  sockets; IPv4 first, IPv6 fallback for host names), VAPIX query every 10 s (max. 16 in
  flight), DNS for host names every 60 s, IPv6 neighbors every 10 s (`ping ff02::1` + `ndp -an`,
  matched by MAC = serial). Offline after 10 s without a sign of life, 25 s for devices that
  never answer pings. Manual devices use the same pipeline.

## Consequences

- App and CLI see the same list and online semantics as on Linux.
- macOS asks for local network access; without it neither Bonjour nor SSDP replies arrive
  (the app shows a hint).
- `ndp` is an external tool; if it disappears, IPv6 addresses only come from mDNS/DNS.

## Alternatives considered

- **Network.framework for SSDP** – cannot receive the unicast replies.
- **Parsing the routing socket for neighbors** – much more code than one `ndp -an` call every 10 s.
