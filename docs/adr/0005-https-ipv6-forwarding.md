# 0005 – HTTPS policy, IPv6/link-local handling and browser forwarding

- Status: accepted
- Date: 2026-12-11

## Context

Axis cameras use self-signed certificates and often announce only IPv4 via mDNS, while their
link-local IPv6 addresses are useful but cannot be opened in a browser.

## Decision

- Probe HTTPS with a TLS handshake on 443 (cached 10 s); otherwise HTTP unless “Use HTTPS only”.
  Certificates are accepted but not verified or pinned. A manual URL's scheme and port win.
- IPv6 addresses come from mDNS, DNS and the neighbor table; link-local is preferred (EUI-64 from
  the MAC when possible).
- Link-local web interfaces open through a local `127.0.0.1` forwarding (`Forwarder`,
  Network.framework): Safari and other browsers cannot open `fe80::…%en0` URLs. URLSession
  itself accepts zoned URLs, so VAPIX traffic needs no forwarding.

## Consequences

- Works without certificate setup; encrypted, but no protection against an active attacker
  (stated in the README).
- HTTPS-only users get “No HTTPS” instead of a silent downgrade.

## Alternatives considered

- **Trusting certificates on first use** – Axis certificates change after a factory reset; users
  would see scary warnings for a normal operation.
