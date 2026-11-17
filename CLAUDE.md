# CLAUDE.md – Axis IP Tool for macOS

Native macOS app (SwiftUI) + CLI `axisctl` to find Axis cameras and do their basic setup
(modelled on AXIS IP Utility). Full specification: **SPEC.md**.

- **Language: English** for everything – UI texts, error messages, CLI output, code comments,
  tests, commit messages, docs. German exists only as a UI translation (`tr()`, see below).
- The repo will be public: **no absolute or personal paths, user or server names in tracked
  files.** Local things belong in `CLAUDE.local.md` (excluded via `.gitignore`). A local
  pre-commit hook (`.git/hooks/pre-commit`, not tracked) blocks such additions.

## Reference: Linux version

`axis_ip_tool_linux` (Go, GTK) is the functional model. Its local path is in `CLAUDE.local.md`
(read only), otherwise github.com/reschcloud/axis-ip-tool-linux. No shared code base, but the
same behaviour. When in doubt, look there first: `CLAUDE.md` (pitfalls!), `internal/axis/*.go`
(VAPIX, discovery, registry, batch configuration) and the Go tests as templates for Swift tests.
Its code, comments and UI are German – translate when porting.

## Commands

```sh
make             # app + CLI (universal) -> build/
make test        # swift test
make run         # build and launch the app
make cli         # axisctl only (builds without Xcode, too)
./build/axisctl version
./build/axisctl help -AppleLanguages '(en)'   # force a language (also works for the app)
```

- **Xcode is required** for the app and the tests: the Command Line Tools (Swift 6.4, SDK 27) do
  not contain or load the macro plugins for SwiftUI (`@State`) and Swift Testing (`@Test`).
  After installing: `sudo xcode-select -s /Applications/Xcode.app`. `axisctl` also builds with
  the Command Line Tools. There is deliberately no `.xcodeproj` – Xcode opens `Package.swift`.
- **The build folder lives outside the repo** (`~/Library/Caches/axis_ip_tool_macos/build`,
  `SCRATCH` in the Makefile). Sync services such as Nextcloud set extended attributes that make
  `codesign` fail (“resource fork, Finder information, or similar detritus not allowed”).
  Always pass `--scratch-path` to direct calls, never a bare `swift build`.

## Architecture

- `Sources/AxisCore` – everything device-specific, no UI. So far: `AxisDevice` (model, merge,
  `status()` → `DeviceStatus` enum with localized `label`), `DeviceRegistry` (merging; key =
  serial number, otherwise IP), `Version`, `VapixClient` (actor; all VAPIX calls as in Linux
  `vapix.go` incl. param.cgi fallbacks, `VapixError.isAuth` = “log in again”), `DigestAuth`
  (MD5/SHA-256, CryptoKit), `NetworkConfig`/`NTPConfig` (+ `validate()`, mask helpers),
  `Enrichment` + `EnrichThrottle`, `Discovery` (`Discovery.events(opts)` → `AsyncStream` of
  `.device`/`.warning`; Bonjour + SSDP + enrichment; ending the stream cancels everything),
  `Localization`.
- Discovery details: Bonjour via `NWBrowser` (both service types, removal → offline), resolved
  with `dns_sd` (`DNSServiceResolve` + `DNSServiceGetAddrInfo`, IPv4, loopback ignored) to get
  the mDNS host name. SSDP via a plain BSD UDP socket (Network.framework cannot receive the
  unicast replies to a multicast M-SEARCH); SSDP target and listen time are options so tests
  run on loopback. TXT `macaddress` takes precedence over the MAC in the service name.
- **Localization:** UI text is English in the code and goes through `tr("…")` /
  `tr(format: "… %@", x)`; German lives in `germanTable` in `Localization.swift`. The table is in
  code, not in a resource bundle, because `axisctl` is a single binary without a bundle. Language
  = first match in `Locale.preferredLanguages` (honours the per-app language setting). Every new
  user-facing string needs a German entry; a test checks that placeholders match.
  System dialogs (local network access) use `Resources/{en,de}.lproj/InfoPlist.strings`.
- HTTPS: `HTTPSProbe` checks via TLS handshake (NWConnection, cached 2 min), otherwise HTTP.
  A shared `URLSession` without proxy/cookies/credential storage accepts any certificate.
  URLSession never answers a 401 itself (`performDefaultHandling`); `VapixClient` does.
  URLSession combines several `WWW-Authenticate` headers into one → `AuthChallenge.parse`
  splits them.
- `AxisCore/DeviceList.swift` (+ `DeviceActions.swift`) – `@MainActor @Observable` model of the main window (no SwiftUI,
  so it is testable): registry, selection (follows re-keying), discovery generation (results
  of an older search are dropped), in-memory credentials, login flow (`requestLogin` →
  `loginRequest` → `submitLogin`, wrong password reopens the dialog with the error, “use for
  all” → `unlockOthers`), `refreshInfo` (locked info with known credentials), notices.
  Ported from Linux `window.go`/`actions.go` (`withLogin`, `unlockOthers`, `loginInfo`).
- `Sources/AxisIPTool` – SwiftUI app (views only): `DeviceListView` (sortable `Table`, IP
  numeric by default, status/connection cells, context menu, double click = browser),
  `LoginSheet`, settings (“Use HTTPS only”, UserDefaults). Packaged by the Makefile with
  `Resources/Info.plist` and the `.lproj` folders as `Axis IP Tool.app` (bundle ID
  `io.github.reschcloud.AxisIpTool`). Don't name types `Settings` (hides the SwiftUI scene).
- Screenshots of the app window are not possible from Claude Code here (VS Code lacks the
  screen recording permission) – ask the user to look.
- `Sources/axisctl` – CLI, subcommands as on Linux (same flags, single dash). Thin: parsing,
  formatting and the `info` logic live in `AxisCore/CLISupport.swift` (`Arguments`,
  `parseDuration`, `parseHostPort`, `formatTable`/`formatFields`, `deviceTable`, `deviceInfo`,
  `userMessage`) so they are testable. Exit codes: 0 ok, 1 error, 2 usage. Password from
  `$AXIS_PASSWORD` or `readpassphrase` (TTY only). `info` also accepts `ip:port`.
  `-AppleLanguages '(en)'` is stripped from the arguments.
- `Tests/AxisCoreTests` – Swift Testing. `FakeCamera` = local HTTP(S) server on `NWListener`
  (port of Linux `fakeCamera`, plus SHA-256 and hang modes). The HTTPS test uses
  `Fixtures/fake-camera.p12` (self-signed, password “test”, imported in memory only → macOS 15+).
  Pass `httpsPort: 1` in tests (closed → HTTP); tests run in parallel. Compare statuses as
  `DeviceStatus` cases, never as text. `FakeSSDPResponder` answers M-SEARCH on loopback.
- Real Bonjour tests only run with `AXIS_NETWORK_TESTS=1 swift test --scratch-path …` (need
  local network access; macOS may ask for VS Code/Terminal). They check browse + resolve only:
  with the macOS firewall on, the fake camera is not reachable via the LAN address (loopback
  is exempt). Fake cameras on Bonjour must use distinct serials in their service names.

## Status

- Steps 1–3 of SPEC.md §8 done: package skeleton, Makefile, models + registry; `VapixClient`
  with digest + fake camera tests (all Go tests from `vapix_test.go`, RFC 7616 vectors, HTTPS);
  enrichment (6 s limit, partial result on timeout, `nil` only if discovery was cancelled) and
  throttling (30 s per IP:port). Switched to English with German translation.
- Step 4 done: `Discovery` (Bonjour + SSDP + enrichment). 41 tests green (2 network tests
  opt-in, also green). `AxisDevice.merge` now keeps the first `source` (Linux ignores it).
- Nothing has been tried against a real camera yet. On the home network neither SSDP nor
  Bonjour got any response (also not with python/dns-sd) – check SSDP replies vs. the macOS
  firewall next to real devices.
- Step 5 done: `axisctl list [-t 5s]` and `axisctl info <ip>[:port] [-u root]`, verified
  against the fake camera (factory state, locked + login, wrong password, HTTPS only,
  unreachable). Other subcommands print “not implemented yet” (exit 2).
- **Still open: test `axisctl list`/`info` against the real cameras** (P3225-VE Mk II,
  Q2101-TE) – incl. whether SSDP replies get through the macOS firewall and whether the CLI
  needs local network permission for the terminal app.
- Step 6 done: SwiftUI table with live discovery, status, login (incl. “use for all”),
  settings “HTTPS only”. 58 tests green. Clicking “No password set” only shows a notice so
  far (initial password comes with step 7).
- Step 7 done: initial password, network, date & time/NTP in CLI (`init`, `net`, `time`, same
  flags as Linux; `net` without options is a usage error) and app (`AxisCore/DeviceActions.swift`:
  `open(action, key)` asks for login first if needed and continues with the action – Linux
  `withLogin`; dialogs in `AxisIPTool/ConfigSheets.swift`). Host names validated per RFC 1123
  (Linux only checks “not empty”). “New address → refresh” compares with the previously
  configured address, not the connection address (NAT/port forwarding; Linux compares with
  the connection IP). 67 tests green.
- Next step per SPEC.md §8: 8. Snapshot preview, restart, factory defaults.
