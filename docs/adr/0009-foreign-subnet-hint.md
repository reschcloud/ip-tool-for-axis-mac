# 0009 – Cameras in a foreign subnet – hint instead of automatic address configuration

- Status: accepted
- Date: 2026-12-11

## Context

mDNS/SSDP find cameras whose IPv4 address is in a subnet this Mac has no address in; every
unicast operation then fails. Adding a secondary address needs administrator rights.

## Decision

As on Linux (ADR 0010 there): mDNS/SSDP finds that don't answer and whose IPv4 is outside every
local prefix get the status “Different subnet”; the app shows a copyable command
`sudo ifconfig <interface> alias <address> netmask <mask>` (undo `-alias`) with an address in the
camera's /24 (/16 for link-local); the CLI prints it in `list` and after connection errors. The
app never changes the network configuration itself. A successful ping clears the status.

## Consequences

- “Found, but nothing works” becomes an actionable message; no privileged helper.

## Alternatives considered

- **Privileged helper (SMAppService)** – installation step and permanent root component for a
  rare case.
