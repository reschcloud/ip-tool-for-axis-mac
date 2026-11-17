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
  `Enrichment` + `EnrichThrottle`, `Localization`.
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
- `Sources/AxisIPTool` – SwiftUI app, packaged by the Makefile with `Resources/Info.plist` and
  the `.lproj` folders as `Axis IP Tool.app` (bundle ID `io.github.reschcloud.AxisIpTool`).
- `Sources/axisctl` – CLI, subcommands as on Linux.
- `Tests/AxisCoreTests` – Swift Testing. `FakeCamera` = local HTTP(S) server on `NWListener`
  (port of Linux `fakeCamera`, plus SHA-256 and hang modes). The HTTPS test uses
  `Fixtures/fake-camera.p12` (self-signed, password “test”, imported in memory only → macOS 15+).
  Pass `httpsPort: 1` in tests (closed → HTTP); tests run in parallel. Compare statuses as
  `DeviceStatus` cases, never as text.

## Status

- Steps 1–3 of SPEC.md §8 done: package skeleton, Makefile, models + registry; `VapixClient`
  with digest + fake camera tests (all Go tests from `vapix_test.go`, RFC 7616 vectors, HTTPS);
  enrichment (6 s limit, partial result on timeout, `nil` only if discovery was cancelled) and
  throttling (30 s per IP:port). Switched to English with German translation. 36 tests green.
- Nothing has been tried against a real camera yet.
- Next step per SPEC.md §8: 4. Bonjour, then SSDP (`DiscoveryService`); reference: Linux
  `discovery.go`.
