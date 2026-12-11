# 0006 – Manual devices, host names/URLs/ranges and their monitoring

- Status: accepted
- Date: 2026-12-11

## Context

Not every camera is discoverable (other subnets, VPN, host names, non-standard ports). The
original macOS specification planned a separate “IP range scan”; Linux solved the same need
with manual devices (ADR 0006 there).

## Decision

- Manual input accepts addresses (IPv4/IPv6, link-local with zone), host names, complete
  `http(s)://` URLs, CIDR prefixes, ranges and last-octet wildcards, separated by commas,
  semicolons and/or whitespace; expanded atomically, at most 1024 addresses.
- Manual devices run through the same monitoring as discovered ones; the entries are stored in
  the preferences and can be removed in the dialog or with the context menu.
- The separate IP range scan of the specification is replaced by this.

## Consequences

- One concept for “not found automatically” on both platforms.
- DNS failures show “Hostname not resolved”; non-Axis devices “No VAPIX response”.

## Alternatives considered

- **Active IP range scan** – duplicates manual ranges with ping/VAPIX monitoring.
