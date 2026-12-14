# 0015 – Check the HTTPS certificate against the host name, for display only

- Status: accepted
- Date: 2026-12-14

## Context

Axis cameras ship with a self-signed certificate; ADR 0005 therefore accepts any certificate
for VAPIX and the browser forwarding. Some installations replace it with a certificate from a
public or company CA. Users want to see at a glance whether a camera is reached unencrypted,
encrypted with an unverifiable certificate, or with a certificate that is valid for its name.

## Decision

- Enrichment does a separate TLS handshake to the device address with the host name as SNI and
  evaluates the chain with `SecPolicyCreateSSL` against the system trust store (including
  CAs the user trusts) and the host name. The result is `AxisDevice.certValid`, cached 60 s.
- The host name is a manually entered name if the device was added by name, otherwise its host
  name (mDNS names with `.local`). Without a host name the certificate counts as not valid.
- The check runs in parallel with the other queries, so that a slow device does not lose it to
  the enrichment time limit.
- Connection column: green lock = HTTPS with a valid certificate, grey lock = HTTPS without,
  red open lock = HTTP.
- Nothing else changes: connections still accept any certificate (ADR 0005), and the result is
  not exported (CSV/JSON) or shown by the CLI.

## Consequences

- One additional TLS handshake per HTTPS device and minute.
- A green lock says that the certificate is valid for the name, not that the app verified the
  connection it uses.

## Alternatives considered

- **Verify certificates for all connections when they are valid** – changes ADR 0005 and
  breaks factory-state cameras; not needed for the display.
- **Evaluate the certificate during the HTTPS probe** – the probe is cached per address and
  runs before the host name is known for manual entries; a separate check keeps both simple.
