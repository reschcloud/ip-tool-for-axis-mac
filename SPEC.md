# Axis IP Tool for macOS – Specification

> Originally written as the Claude doc “Axis IP Tool für macOS – Spezifikation” (German,
> 2026-11-17). Since the switch to English (2026-11-17) this file is the authoritative version.

Goal: a fully native macOS app plus command line tool that is functionally equivalent to the Linux version [axis-ip-tool-linux](https://github.com/reschcloud/axis-ip-tool-linux) (as of v0.2.0): find Axis devices on the local network, list them and do the basic setup, modelled on AXIS IP Utility. No shared code base with Linux, but the same features, the same behaviour and the same findings about VAPIX and firmware quirks. Not an official product of Axis Communications AB.

## 1. Constraints

- Name “Axis IP Tool”, bundle ID `io.github.reschcloud.AxisIpTool` (as on Linux), repo `github.com/reschcloud/axis-ip-tool-macos`, licence GPL-3.0-or-later
- Language: Swift 6 with strict concurrency checking, UI: SwiftUI, AppKit only where needed
- Minimum: macOS 14 (Sonoma), universal binary (Apple silicon and Intel)
- No third-party dependencies, Apple frameworks only: Network, Foundation (URLSession), CryptoKit (digest hashes), Security (keychain), OSLog
- Plain Swift package without `.xcodeproj`: a Makefile builds via `swift build`, packages the `.app` bundle with Info.plist and signs it; Xcode opens `Package.swift` directly. **Xcode must be installed**: the Command Line Tools (Swift 6.4, SDK 27) do not ship the macro plugins for SwiftUI (`@State`) and Swift Testing (`@Test`); only `axisctl` builds without Xcode. The build folder lives outside the repo (`~/Library/Caches`) because `codesign` fails on the extended attributes that sync services (e.g. Nextcloud) set
- Two programs as on Linux: the app and the CLI `axisctl`
- Distribution: DMG via GitHub Releases, signed and notarized with a Developer ID; not in the Mac App Store. The app does not update itself; the version is shown in “About Axis IP Tool” and by `axisctl version`
- Localization: **English is the primary language**, German as a translation. Code comments, commit messages and documentation in English. UI texts are written in English in the code and translated via `tr()` (table in `AxisCore`, so the CLI can use it too)

## 2. Features (MVP)

The MVP matches the features of the Linux version v0.2.0; items marked \* exist on macOS only.

| Feature | Implementation |
| --- | --- |
| Find devices | Bonjour + SSDP, automatically at launch and continuously, ⌘R to search again |
| Search IP ranges\* | active queries for routed networks without multicast (3.1) |
| Model, serial number, firmware | `basicdeviceinfo.cgi`, for locked devices after logging in |
| Detect factory state, initial password | `systemready.cgi`, `pwdgrp.cgi` |
| Log in | credentials per device, optionally for all devices not logged in; optionally in the keychain\* |
| IPv4 (DHCP/static), host name, DNS | `network_settings.cgi`, fallback `param.cgi` |
| Time zone and clock | `time.cgi`, fallback `date.cgi` |
| NTP servers | `ntp.cgi`, fallback `param.cgi` |
| Snapshot preview | `jpg/image.cgi`, 1 frame/s |
| Several devices at once | password, consecutive IPs, host name pattern, time/NTP; CSV plan; log as CSV |
| Open web page, restart | default browser, `restart.cgi` |
| Factory defaults (optionally incl. IP) | `factorydefault.cgi` / `hardfactorydefault.cgi` |
| Copy details, list as CSV\* | clipboard, file export |
| Command line | `axisctl` with the same subcommands as on Linux (see 5) |

Later (not MVP): firmware update, identify (LED/beep), MJPEG live stream, menu bar mode, choice of network interface.

IP assignment via ARP/ping is dropped for now: the Linux version removed it on 2026-11-17. This also removes the privileged helper and the need for root.

## 3. Device discovery

- Bonjour with `NWBrowser` on `_axis-video._tcp` and `_vapix-http._tcp`, resolve endpoints to IPv4 (ignore loopback). Serial number from the TXT record `macaddress`, otherwise from the service name (“AXIS M3045-V - ACCC8E123456” → name + serial number). The service name also provides the model when the device information is locked. When a service disappears, the device is marked offline.
- SSDP/UPnP: M-SEARCH to 239.255.255.250:1900 immediately and then every 30 s; evaluate responses with “AXIS” in the server header or in the device description.
- Merging in a registry (used by app and CLI): key = serial number, otherwise IP; entries without a serial number are re-keyed as soon as it is known. A link-local address (169.254/16) never replaces a routable one. The host name read from the device takes precedence over the mDNS name (older firmware always announces `axis-<serial>`). State only applies to the address it was determined for.
- Enrichment per find (at most every 30 s per address, timeout 6 s), without login:
  - `basicdeviceinfo.cgi`, method `getAllUnrestrictedProperties` → model, firmware, serial number. Newer AXIS OS (seen on P3225-VE Mk II) answer with 401 once a user exists → the device counts as locked; the firmware is loaded with `getAllProperties` after logging in. Very old firmware without the JSON API: `param.cgi`.
  - Factory state via `systemready.cgi` (`needsetup`, no login). AXIS OS 11 answers `pwdgrp.cgi?action=get` with 401 even in factory state; the old AXIS IP Utility heuristic (anonymous `pwdgrp.cgi` answers = no user) is only a fallback for old firmware.
  - Protocol: TLS handshake on port 443, result cached for 2 min → HTTPS, otherwise the HTTP port of the find. Only report it if the device answered at this address (otherwise a dead link-local address shows up as “HTTP”).
- Info.plist: `NSLocalNetworkUsageDescription` and `NSBonjourServices` with both service types. macOS asks for local network access at first launch; without permission neither Bonjour nor SSDP responses arrive → show a clear hint. The CLI has no Info.plist of its own; check its behaviour in Claude Code.
- SSDP responses arrive on a random UDP port; a strict firewall can block them, Bonjour is not affected.

### 3.1 Searching IP addresses (macOS only)

- Bonjour and SSDP do not cross routers, hence an additional active search over IP ranges
- Input: CIDR (e.g. 10.20.0.0/22), from–to range or single addresses; remember recently used ranges
- Per address: check TCP connection on ports 80 and 443 (NWConnection, short timeout), then `basicdeviceinfo.cgi`. Hits are valid Axis responses and also a 401 if `systemready.cgi` answers or the digest realm points to Axis (locked devices; verify against a real camera in Claude Code)
- In parallel with limited concurrency (TaskGroup, e.g. 64 at a time), progress display and cancel button
- Size limit with a warning from /16 on, so that huge networks are not scanned by accident
- Found devices go into the same list and registry, source “IP scan”. In the CLI as `axisctl list -range 10.20.0.0/22`

## 4. Configuration via VAPIX

### 4.1 Connection and login

- Own HTTP digest implementation with MD5 and SHA-256 (CryptoKit), `qop=auth`, basic only if the device asks for it. Reason: URLSession does not reliably support digest with SHA-256; the Linux version does the same.
- Prefer HTTPS, fall back to HTTP. The setting “Use HTTPS only” (app: settings, CLI: `--https-only`) forbids the fallback; devices without HTTPS then show the status “No HTTPS”.
- Self-signed certificates are accepted without verification and are not pinned either (deliberate decision, as on Linux): encrypted, but no protection against an active attacker on the network. State this in the README.
- Check credentials only via `pwdgrp.cgi?action=get` (always requires admin). `basicdeviceinfo.cgi` and `param.cgi` may answer anonymously depending on the device, i.e. even with a wrong password. Every 401 with stored credentials sets “Wrong password”.
- Credentials are kept in memory; optionally per device in the keychain (`kSecClassInternetPassword`, macOS only). When logging in: “Also use these credentials for all other devices not logged in (n)”.

### 4.2 Initial password and network

- Initial password in factory state: `POST /axis-cgi/pwdgrp.cgi` with `action=add`, `grp=root` for root, otherwise `users`, `sgrp=admin:operator:viewer:ptz`, without login. If the firmware answers with “error” (older devices with an existing root without password) → `action=update`. A 401 means: a user already exists.
- Network: `network_settings.cgi` with `getNetworkInfo`, `setResolverConfiguration`, `setHostnameConfiguration`, and finally `setIPv4AddressConfiguration` (IPv4 static/DHCP, prefix, gateway, DNS, host name). Fallback for older firmware: `param.cgi` (Network.\*). If the host name does not stick via JSON, set it via `param.cgi`.
- A dropped connection after setting the IP counts as success. Afterwards enrich the device again at its new address.
- Validate input: IPv4 format, prefix or mask, gateway in the same network, host name per RFC 1123.

### 4.3 Date, time, NTP

- Time zone: `time.cgi` `setTimeZone` (IANA name, suggestion = the Mac's time zone); take the clock from the Mac: `setDateTime`, fallback `date.cgi?action=set`.
- NTP: `ntp.cgi` `getNTPInfo`/`setNTPClientConfiguration` (off, via DHCP, manual servers), fallback `param.cgi`. Setting the clock manually only makes sense without NTP.

### 4.4 Snapshot preview

- Snapshot via `GET /axis-cgi/jpg/image.cgi` (selectable width, e.g. 640) with login, automatically 1 frame/s while the window is open. Check the response for the JPEG signature.
- Multi-channel devices and encoders: selectable channel (`camera=1…n`)
- Shown in the inspector and as a separate window; save or copy the image
- Ask for credentials if needed; show errors such as 401 or no image in plain words

### 4.5 Restart and factory defaults

- Restart: `restart.cgi`, with confirmation
- Factory defaults: `factorydefault.cgi` (network settings are kept, default) or `hardfactorydefault.cgi` (everything; the device ends up at a different address). A dropped connection counts as success

### 4.6 Batch configuration

- Select several devices → common settings: initial password or login, IP range (start IP/prefix, gateway, DNS) or DHCP, host name pattern, time zone, NTP. Empty fields mean “do not change”.
- Planning (`BatchPlanner`): order by IP or serial number; consecutive IPs from the start address, skipping used addresses (known devices and TCP 80/443 answers or refuses), gateway, network and broadcast address.
- Host name pattern: fixed text plus `#` for a running number (`camera-##` → camera-01, adjustable start value) and/or `@` for the last number of the IP (`cam-@` → cam-20). Upper case, spaces, `_` and umlauts are adjusted.
- Preview table with planned IP and host name, editable per row; conflicts (duplicate, in use, outside the network, invalid host name) are checked again and marked after every change.
- Alternatively a CSV plan: columns serial number, IP, host name; separator `;`, `,` or tab; header row optional, columns in any order. Report serial numbers without a matching device.
- Run sequentially, per device: initial password → check login → time zone → NTP → network (host name, IP last). An error does not stop the other devices. Progress per device; at the end save the log as CSV (semicolon-separated).
- Use the Linux tests in `internal/axis/batch_test.go` as a template for the Swift tests.

## 5. Architecture

One Swift package with three targets, no helper any more.

- `AxisCore` (library, no UI): `AxisDevice` (incl. status and connection), `DeviceRegistry`, `DiscoveryService` (Bonjour + SSDP + IP scan as an `AsyncStream`), `VapixClient` (actor, async/await) with `DigestAuth`, `BatchPlanner`/`BatchRunner`, CSV (read plan, write list and log), `KeychainStore`, `Settings` (UserDefaults: HTTPS only, recent IP ranges), localization (`tr`)
- `AxisIPTool` (executable, SwiftUI app): views and `DeviceListModel` with `@Observable`; the Makefile packages it with `Info.plist`, the `.lproj` folders and the icon as `Axis IP Tool.app`
- `axisctl` (executable, CLI): subcommands as on Linux – `list` (`-t` search duration, `-range`\*), `info`, `init`, `net` (`-ip`, `-gw`, `-dns`, `-hostname`, `-dhcp`), `time` (`-tz`, `-sync`, `-ntp`), `restart`, `reset` (`-all`, `-y`), `batch` (`-init`, `-ip`, `-hostname`, `-ntp`, `-csv`, `-dry-run`), `version`; global `--https-only`. Password from `$AXIS_PASSWORD` or prompted in the terminal. No third-party library for argument parsing
- Logging with OSLog, never log passwords

## 6. User interface

- Main window: `Table` with the columns Name, Host name, IP address (sorted numerically, default), Serial number, Model, Firmware, Connection (HTTPS/HTTP), Status. Cells update live without losing the selection
- Status in this order of precedence: Offline → No HTTPS (only with “HTTPS only”) → No password set → Wrong password → Link-local address → Logged in → Not logged in. “Not logged in” and “Wrong password” are clickable and open the login; “Locked” only as a tooltip
- Toolbar: Refresh, search field (filters all columns), Configure several, Network, Date & Time, Preview, Open in browser; Search IP range\*
- Inspector on the right with device details and snapshot, copy to clipboard
- Sheets: Log in, Set password, Network, Date & Time, Restart and Factory defaults (with confirmation, option “Keep network settings”), batch assistant with `NavigationStack` (settings → preview with conflicts → run with log)
- Multiple selection with ⌘/⇧-click and ⌘A; context menu per row; keyboard shortcuts ⌘R refresh, ⌘O open in browser, ⌘, settings
- Settings window: “Use HTTPS only”, save credentials in the keychain
- Light/dark automatically like native macOS apps

## 7. Tests

- Swift Testing (`import Testing`), run with `make test` (needs Xcode)
- Parsers with sample responses as fixtures: service names, TXT records, SSDP headers, device XML, `basicdeviceinfo`, `getNetworkInfo`, `getNTPInfo`, `param.cgi` lists, CSV plan
- Registry: re-keying, link-local precedence, host name precedence, locked status (template: Linux `registry_test.go`)
- `BatchPlanner`: IP assignment, skipping, host name patterns, conflict checks (template: Linux `batch_test.go`)
- `VapixClient` against a fake camera in the tests (local HTTP server with `NWListener`) incl. digest MD5/SHA-256, locked device information, factory state, NTP, snapshot (template: Linux `vapix_test.go`)
- Localization: every translation keeps the placeholders of the English text
- Manually on real cameras: AXIS P3225-VE Mk II and Q2101-TE (AXIS OS 11.11) are available; additionally an older firmware 9.x if possible

## 8. Instructions for Claude Code (content for CLAUDE.md)

- Project: native macOS app “Axis IP Tool” plus CLI `axisctl` in Swift/SwiftUI; this specification is SPEC.md in the repo
- The reference for behaviour and pitfalls is the Linux version `axis_ip_tool_linux` (path see CLAUDE.md; there: CLAUDE.md, `internal/axis`): check there when in doubt, keep results identical
- No third-party dependencies, Apple frameworks only; core logic in `AxisCore`, app and CLI thin
- Build and test with `make` or `swift build` and `swift test`; never a bare `swift build` in the repo, the build folder belongs in `~/Library/Caches`
- Order:
  1. Package skeleton, Makefile, app bundle, models and registry with tests
  2. `VapixClient` with digest, fake camera tests
  3. Enrichment (`basicdeviceinfo`, `systemready`, HTTPS detection)
  4. Bonjour, then SSDP
  5. `axisctl list` and `info` – early test with real cameras
  6. SwiftUI table with status and login
  7. Initial password, network, date/time/NTP (CLI + app each)
  8. Snapshot preview, restart, factory defaults
  9. Batch configuration (planner, `axisctl batch`, assistant)
  10. IP range search, CSV export, keychain
  11. Release: DMG, signing, notarization, GitHub Actions workflow
- Verify VAPIX endpoints against the official VAPIX documentation and a real camera
- After every step: build, run the tests, commit briefly

## 9. Open questions

- Is there a Developer ID (Apple Developer Program)? Without it the DMG stays ad-hoc signed and Gatekeeper warns at first launch.
- Also offer a Homebrew cask (counterpart to the `install.sh` of the Linux version)?
- Keychain only for the app or for `axisctl` as well?
