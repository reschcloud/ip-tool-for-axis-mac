# IP Tool for AXIS (macOS) – agent guide

Instructions for coding agents working on IP Tool for AXIS (macOS). This file is the single
source of truth; `CLAUDE.md` only points here. Keep it current: when a command, an invariant or
a convention changes, change it here in the same commit.

Follows the reschcloud project standard 1.0
(<https://github.com/reschcloud/project-template/blob/main/STANDARD.md>).

## Overview

Native macOS app (SwiftUI) + CLI `ip-tool-for-axis-cli` for finding Axis cameras and doing their
basic configuration (model: AXIS IP Utility). Functional counterpart of
[IP Tool for AXIS (Linux)](https://github.com/reschcloud/ip-tool-for-axis-linux) – no shared
code, but the same behaviour and the same VAPIX/firmware findings (ADR 0014). Repository
artifacts (code, comments, docs, ADRs, commit messages) are in English; the maintainer may talk
to the agent in German.

Stack: Swift 6 (strict concurrency), SwiftUI, Apple frameworks only (Foundation/URLSession,
Network, CryptoKit, dns_sd, WebKit for the My Axis sign-in). macOS 14+, universal binary.

**The repo is public: no absolute or personal paths, user or server names in tracked files.**
Local things belong in `CLAUDE.local.md` (ignored by Git). A local pre-commit hook
(`.git/hooks/pre-commit`, not tracked) blocks such additions.

## Commands

```sh
make             # app + CLI (universal) -> build/
make test        # swift test
make run         # build and launch the app
make cli         # CLI only (builds without Xcode, too)
make dist        # DMG, CLI zip, install.sh, SHA256SUMS -> dist/
make version     # version from the Git tag (scripts/version.sh)
./build/ip-tool-for-axis-cli list -t 5
./build/ip-tool-for-axis-cli help -AppleLanguages '(en)'   # force a language (also works for the app)

reuse lint                  # licensing check (CI runs it too)
./scripts/release.sh X.Y.Z  # release (see "Release")
```

- **Xcode is required** for the app and the tests: the Command Line Tools do not contain or
  load the macro plugins for SwiftUI (`@State`, `@Observable`) and Swift Testing (`@Test`).
  After installing: `sudo xcode-select -s /Applications/Xcode.app`. The CLI also builds with the
  Command Line Tools. There is deliberately no `.xcodeproj` – Xcode opens `Package.swift`.
- **The build folder lives outside the repo** (`~/Library/Caches/ip-tool-for-axis-macos/build`,
  `SCRATCH` in the Makefile). Sync services such as Nextcloud set extended attributes that make
  `codesign` fail (“resource fork, Finder information, or similar detritus not allowed”). Always
  pass `--scratch-path` to direct calls, never a bare `swift build`.
- SwiftPM's universal build writes the deployment target as SDK version into the binary
  (`otool -l … | grep -A4 LC_BUILD_VERSION` shows `sdk 14.0`); AppKit then runs the app in
  compatibility mode without Liquid Glass. `make app` fixes it with `vtool -set-build-version`
  before signing – a bare `swift build` of the app shows the old design.
- CI and the release build run on `macos-26` runners: the code uses macOS 26 SDK APIs behind
  `#available` (`ToolbarSpacer`, `safeAreaBar`, `.glassProminent`), which Xcode 16 cannot
  compile.
- `swift build --build-tests` compiles all targets, the app included – a broken view also breaks
  the test build.
- Screenshots of the app window need the Screen Recording permission for the editor/terminal
  running the agent (`screencapture -o -l <window id>`, id via `CGWindowListCopyWindowInfo`);
  resizing the window via System Events and moving the pointer also need Accessibility. The app
  started by `make run` has its own local network permission (SSDP notice otherwise).
- Real Bonjour tests only run with `AXIS_NETWORK_TESTS=1 swift test --scratch-path …` (need local
  network access; macOS may ask for VS Code/Terminal). With the macOS firewall on, a fake camera
  is not reachable via the LAN address (loopback is exempt).

## Architecture

`Sources/AxisCore` – everything device-specific, no UI (ADR 0001):

- `AxisDevice` (model incl. manual URL scheme/port, resolved addresses, IPv6 lists, ping, route
  classification, `merge`, `status()` → `DeviceStatus`), `DeviceRegistry` (key = serial, else
  address incl. non-default port; re-keying; `expire`), `Monitoring` (intervals).
- `Discovery` (`Discovery.start(opts)` → `DiscoverySession` with `events` stream and `add` for
  manual devices) runs the `Discoverer` actor: Bonjour (`Bonjour.swift`, NWBrowser + dns_sd),
  SSDP (`SSDP.swift`, BSD UDP socket), enrichment every 10 s (`Enrichment`), ping every 2 s
  (`Ping.swift`, unprivileged ICMP), DNS for host names, IPv6 neighbors (`ndp -an`). ADR 0002.
- `VapixClient` (actor; HTTP + digest in `VapixClient.swift`/`DigestAuth.swift`, settings in
  `VapixSettings.swift`, commissioning `InitialSetup.swift`, `Identify.swift`, `PTZ.swift`,
  `Stream.swift`, `Firmware.swift`), `NetUtil.swift` (IP parsing, local prefixes, route,
  foreign-subnet hint), `ManualDevices.swift`, `Batch.swift`, `Export.swift`, `AppUpdate.swift`,
  `Forwarder.swift` (link-local IPv6 for the browser), `Preferences.swift` (UserDefaults),
  `Localization.swift`, `CLISupport.swift`.
- `DeviceList.swift` + `DeviceActions.swift` – `@MainActor @Observable` model of the main window
  without SwiftUI, so it is testable: registry, selection (follows re-keying), discovery
  generation, in-memory credentials, login flow and login gating, actions. ADR 0003.

`Sources/IPToolForAxis` – SwiftUI views only: `DeviceListView`/`DeviceTable`, sheets
(`ConfigSheets`, `OtherSheets`, `LoginSheet`), `LiveView`, `BatchSheet`, `FirmwareSheet` (incl.
My Axis sign-in with WKWebView), `HelpView` (Help menu: every function in a sentence or two –
update it when a menu entry, toolbar action or column changes), `AppState` (app-level state,
export, update check). The
Makefile packages it with `Resources/Info.plist` and the `.lproj` folders as
`IP Tool for AXIS.app` (bundle ID `io.github.reschcloud.iptoolforaxis`). Don't name types
`Settings` (hides the SwiftUI scene).

`Sources/IPToolForAxisCLI` – CLI `ip-tool-for-axis-cli` with the Linux subcommands and flags
(single dash): `list`, `info`, `init`, `net`, `time`, `identify`, `restart`, `reset`, `batch`,
`firmware`, `ptz`, `version`. Thin: parsing and formatting live in `AxisCore/CLISupport.swift`.
Exit codes: 0 ok, 1 error, 2 usage. Password from `$AXIS_PASSWORD` or `readpassphrase` (TTY
only). `-AppleLanguages '(en)'` is stripped from the arguments.

## Invariants and pitfalls

- Keep device logic in `AxisCore`; no SwiftUI/AppKit there. The CLI must build with the Command
  Line Tools.
- **Linux is the reference.** When in doubt, check the Linux repo (`internal/axis/*.go`,
  `AGENTS.md`) first and keep results identical; record deliberate deviations in ADR 0014.
- Discovery emits partial updates; only `DeviceRegistry` merges them. `merge` sets `online` only
  to true, or false on `gone`; `expire` clears it (10 s, 25 s for devices that never answer
  pings). Routine ping updates must not reset selection or state.
- `checkLogin` (pwdgrp.cgi) is the only credential check; device-info endpoints can answer
  anonymously even with a wrong password. Always send `"context"` in JSON requests (P3225-VE
  Mk II rejects systemready.cgi without it). A heuristic `pwdgrp.cgi` 401 means `.setupUnknown`,
  not “configured”. Distinguish `.noUser` from `.auth` before showing “wrong password”. ADR 0004.
- Login gating: when a user exists but no valid login is known, actions open the login first
  and continue afterwards (`DeviceList.open`, `withLogin`). Website and live view are exempt;
  live view tries anonymous access first. Never ask for the same login twice in parallel.
- HTTPS is probed by TLS handshake on 443 (cached 10 s); fall back to HTTP unless HTTPS-only;
  certificates are not verified or pinned (`certValid` is a separate check for the green lock
  only, ADR 0015). A manual URL's scheme/port wins. Warn before sending
  passwords over HTTP. URLSession never answers a 401 itself (`performDefaultHandling`);
  `VapixClient` does; URLSession merges several `WWW-Authenticate` headers – `AuthChallenge.parse`
  splits them. ADR 0005.
- IPv6-first VAPIX: `AxisDevice.endpoints` (IPv6 with zone, then IPv4, then host name);
  `VapixClient` picks the first candidate that accepts a TCP connection (2 s each) and puts the
  address into the URL – URLSession accepts `[fe80::1%25en0]` and strips the zone from the Host
  header. A candidate that refuses the connection is skipped once. ADR 0011.
- URLSession splits `multipart/x-mixed-replace` itself and reports every MJPEG part as its own
  response; `StreamConnection` detects that from the first bytes and falls back to
  `MJPEGParser` otherwise. A frame is complete at the part's Content-Length.
- `Table` cells must not read observable objects with `@Environment`: when a filter removes the
  last row, SwiftUI updates the cells being torn down without the environment and traps. Pass
  the model into the cell views.
- UI: standard controls only, so Liquid Glass applies by itself on macOS 26; newer APIs
  (`ToolbarSpacer`, `safeAreaBar`, `.glassProminent`, `presentationSizing`, `pointerStyle`) sit
  behind `#available` with a macOS 14 fallback. Dialogs share one grid (`ConfigSheet`,
  `DialogButtons`); colour marks glyphs, not text – except clickable cells, which look like
  links (`LinkText`, `CellLabel(link:)`: link colour, on selected rows primary and underlined). English titles end in “…” without a space,
  the German translations keep the space.
- Device table: columns fill the window width without horizontal scrolling
  (`TableWidthFitter` reaches into the NSTableView behind `Table`; keep the summed minimum
  widths below the window's minimum width). A click on a host name or address (a link) opens
  the web interface via that address; a link-local IPv6 URL with `%25<zone>` is copied instead.
  A double click on the row (or Return) opens the network settings.
- Typed-throws function *types* need the macOS 15 runtime: closure types (`PingFunction`) use
  plain `throws`.
- ICMP on macOS: unprivileged datagram sockets work, but the kernel neither sets nor filters the
  identifier, IPv4 replies include the IP header and the IPv4 checksum is ours to compute.
- Foreign-subnet hint (ADR 0009): only for mDNS/SSDP finds; never change the network
  configuration automatically; the suggested command is `sudo ifconfig <if> alias <addr> netmask
  <mask>`.
- Credentials are kept in memory only (no keychain, nothing in UserDefaults). The My Axis session
  cookie is stored with mode 0600 in `~/Library/Application Support/ip-tool-for-axis/` (shared
  with the CLI) or comes from `$AXIS_MYAXIS_SESSION`.
- **Localization:** UI text is English in the code and goes through `tr("…")` /
  `tr(format: "… %@", x)`; German lives in `germanTable` in `Localization.swift` (in code, because
  the CLI is a single binary without a bundle). Every new user-facing string needs a German entry;
  a test checks that placeholders match. Exported/scripted values (CSV/JSON status, ADR 0008)
  stay English. System dialogs use `Resources/{en,de}.lproj/InfoPlist.strings`.
- Tests: Swift Testing. `FakeCamera` (local HTTP(S) server on `NWListener`, port of the Linux
  `fakeCamera`) and `FakeHTTP` (axis.com/GitHub stand-in). Pass `httpsPort: 1` (closed → HTTP);
  tests run in parallel. Use `testPreferences()` – tests must not touch the user's UserDefaults.
  Compare statuses as `DeviceStatus` cases, never as text.

## Camera compatibility notes

The notes in the Linux `AGENTS.md` (“Camera compatibility notes”) apply unchanged: factory state
via `systemready.cgi`; locked device info on AXIS OS 11/12; commissioning parameters
(`ImageSource.I<n>.CaptureFrequency`, `CameraTiltOrientation`, `Network.IPv6.*Enable*`);
legacy optics via `opticssetup.cgi` (literal `+` in `+minstep`, `nonblocking=yes`); `ptz.cgi` on
fixed cameras only counts when the position query returns values; `opticscontrol.cgi` error 2105
= “Allow anonymous viewers” is on; firmware catalog and My Axis cookie. Real cameras used: AXIS
P3225-VE Mk II (9.80.x), Q2101-TE (AXIS OS 11.11), I8116-E (12.11.x).

## Tests

- Automated (`make test`): model/registry/merge/expiry, manual input, IP helpers, ndp parser,
  VAPIX flows against the fake camera (digest MD5/SHA-256, HTTPS, factory state, network, NTP,
  commissioning, IPv6 switch, password change, identify incl. LED fallback, PTZ, MJPEG stream,
  firmware upload), discovery/monitoring with fake ping/DNS, SSDP on loopback, window model
  (login, gating, actions), batch planner/CSV/run, firmware catalog/download/checksum, app update
  check, localization placeholders.
- **Not tested against real cameras yet** on macOS: everything. Open points:
  [`docs/backlog.md`](docs/backlog.md).

## Release

- Write `docs/release-notes/vX.Y.Z.md` first (user's point of view, section `## Upgrade notes`,
  "None." if there are none); template: `docs/release-notes/vX.Y.Z.md.template`. Then run
  `./scripts/release.sh X.Y.Z`: it checks the tree and the notes, commits "Release vX.Y.Z", tags
  and pushes after asking.
- The version comes from the Git tag (`scripts/version.sh`); there is no version constant to
  bump. `.github/workflows/release.yml` runs CI, builds `make dist` on macOS and publishes the
  GitHub release last (the update check trusts `releases/latest`). Fixed asset names
  (`IP-Tool-for-AXIS.dmg`, `ip-tool-for-axis-cli.zip`, `install.sh`, `SHA256SUMS`) are consumed by
  `packaging/install.sh`; change both together. ADR 0007.
- Signing is ad hoc until a Developer ID exists. README and release notes name the DMG first
  (simplest for users, needs “Open Anyway” once); `install.sh` (curl sets no quarantine
  attribute) is the alternative that also installs the CLI. ADR 0007.

## Architecture decisions

Read the ADRs before changing fundamental behaviour. Index:
[`docs/adr/README.md`](docs/adr/README.md), template `docs/adr/template.md`.

## Conventions

- Language: code, comments, commit messages, this file, ADRs, script output and workflow files
  in English; UI in English with German translation (ADR 0008).
<!-- REUSE-IgnoreStart -->
- Every new source file starts with `SPDX-FileCopyrightText: 2026 Michael Resch` and
  `SPDX-License-Identifier: EUPL-1.2`. Documentation and files without comment syntax are
  covered by `REUSE.toml`; CI runs `reuse lint`.
<!-- REUSE-IgnoreEnd -->
- No third-party dependencies (Apple frameworks only). If that ever changes, add
  `THIRD_PARTY_NOTICES.md`.
- UI follows the macOS Human Interface Guidelines and the shared design principles (ADR 0012).
- `packaging/install.sh` must also uninstall (`--uninstall`) everything it installs; the README
  Quickstart shows install, update and uninstall (DMG first, then the script). Uninstalling keeps user data; the README says
  where it lives.
- The app loads nothing from third parties in the UI; the server-side fetches (update check,
  axis.com firmware catalog) send only what they need and can be switched off.
- Never commit `.env` or other secrets, files from `backups/`, or real personal data; use
  made-up example data (`ACCC8E000001` etc.).
- Do not change behaviour described in an accepted ADR without writing a new ADR.
