# 0011 – IPv6-first VAPIX connections

- Status: accepted
- Date: 2026-12-11

## Context

Cameras often have IPv4 and IPv6; users with IPv6-only or broken IPv4 setups need IPv6, others
need IPv4 when IPv6 does not answer. Linux changes the dial target below the HTTP client
(ADR 0011 there); URLSession has no such hook.

## Decision

`AxisDevice.endpoints` lists IPv6 (link-local with zone), IPv4, then the host name.
`VapixClient` checks the candidates with a TCP connect (2 s each, the last one without limit),
remembers the one that answered and builds the URL with it – URLSession accepts zoned
link-local URLs (`[fe80::1%25en0]`) and strips the zone from the Host header. A candidate that
refuses the connection is skipped and the request is repeated once with the next one; read
timeouts are not retried (the request may have arrived). The HTTPS probe uses the chosen
address.

## Consequences

- Same behaviour as Linux; the first request to a dual-stack device with broken IPv6 waits up
  to 2 s longer.

## Alternatives considered

- **Network.framework HTTP client** – would mean reimplementing HTTP/TLS handling.
