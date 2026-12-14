# 0014 – The Linux version is the functional reference; deviations are recorded

- Status: accepted
- Date: 2026-12-11

## Context

Both apps serve the same users and cameras. Diverging behaviour confuses users and loses camera
findings.

## Decision

The Linux version (`internal/axis`, its `AGENTS.md` and ADRs) defines behaviour, VAPIX usage,
CLI commands and flags. New findings go into both. Deliberate macOS deviations:

- German translation of the UI (ADR 0008).
- Status order: “No HTTPS” before “No VAPIX response” (with HTTPS only, the device is never
  queried, so “No VAPIX response” would hide the reason); a refused HTTPS-only device is not
  classified as “Different subnet”.
- A login result keeps the serial number known in the list (the fake camera of the tests and
  re-keyed devices would otherwise create duplicates); the login only supplies it for
  address-only entries.
- Settings in UserDefaults instead of `settings.json`; My Axis session in Application Support.
- Foreign-subnet command `ifconfig … alias` instead of `ip addr add` (ADR 0009); IPv6 neighbors
  via `ndp` instead of netlink; IPv6-first via URL host instead of dial hook (ADR 0011).
- Host names validated per RFC 1123 in the network dialog (Linux only checks “not empty”).
- Device table: host names and addresses are links that open the web interface via that
  address (link-local IPv6: the URL with zone is copied); route shown as a symbol in the ping
  column; manually added devices carry an “M” badge; the connection lock is green for a
  certificate valid for the host name (ADR 0015); a help window in the Help menu.
- “New address → refresh” compares with the configured address, not the connection address
  (NAT/port forwarding).

## Consequences

- Users get the same features and texts on both platforms; findings from one apply to the other.
- Fixes found here that also apply to Linux are reported there.

## Alternatives considered

- **Independent evolution** – the two would drift apart quickly.
