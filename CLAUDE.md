# CLAUDE.md – Axis IP Tool für macOS

Native macOS-App (SwiftUI) + CLI `axisctl` zum Finden und Grundkonfigurieren von Axis-Kameras
(Vorbild: AXIS IP Utility). Vollständige Spezifikation: **SPEC.md** (Quelle: Claude-Doc
„Axis IP Tool für macOS – Spezifikation“, https://claude.ai/artifact/SiKoo61kDBVppNYVKg91FD).
Sprache für UI-Texte, Kommentare und Commit-Messages: **Deutsch**.
Das Repo wird öffentlich: **keine absoluten oder persönlichen Pfade, Benutzer- oder Servernamen
in versionierte Dateien.** Lokales gehört in `CLAUDE.local.md` (per `.gitignore` ausgeschlossen).

## Referenz: Linux-Variante

`axis_ip_tool_linux` (Go, GTK) ist funktional das Vorbild. Lokaler Pfad steht in
`CLAUDE.local.md` (nicht im Repo; nur lesen), sonst github.com/reschcloud/axis-ip-tool-linux. Keine gemeinsame Codebasis, aber
gleiches Verhalten. Bei Unklarheiten zuerst dort nachsehen: `CLAUDE.md` (Fallstricke!),
`internal/axis/*.go` (VAPIX, Suche, Registry, Mehrfachkonfiguration) und die Go-Tests als
Vorlage für Swift-Tests.

## Befehle

```sh
make             # App + CLI (Universal) -> build/
make test        # swift test
make run         # App bauen und starten
make cli         # nur axisctl (baut auch ohne Xcode)
./build/axisctl version
```

- **Xcode ist nötig** für App und Tests: Die Command Line Tools (Swift 6.4, SDK 27) enthalten die
  Makro-Plugins für SwiftUI (`@State`) und Swift Testing (`@Test`) nicht bzw. binden sie nicht ein.
  Nach der Installation: `sudo xcode-select -s /Applications/Xcode.app`. `axisctl` baut auch mit
  den Command Line Tools. Es gibt bewusst kein `.xcodeproj` – Xcode öffnet `Package.swift` direkt.
- **Build-Ordner liegt außerhalb des Repos** (`~/Library/Caches/axis_ip_tool_macos/build`, im
  Makefile `SCRATCH`). Das Repo lag früher in Nextcloud; dessen File Provider setzt erweiterte
  Attribute, an denen `codesign` scheitert („resource fork, Finder information, or similar
  detritus not allowed“). Inzwischen liegt es ungesynct unter `~/Documents`, die Regel bleibt
  trotzdem: direkte Aufrufe immer mit `--scratch-path`, kein nacktes `swift build`.

## Architektur

- `Sources/AxisCore` – alles Geräte-Spezifische, ohne UI. Bisher: `AxisDevice` (Modell, Merge,
  Status), `DeviceRegistry` (Zusammenführen; Schlüssel = Seriennummer, sonst IP), `Version`,
  `VapixClient` (actor; alle VAPIX-Aufrufe wie Linux `vapix.go` inkl. param.cgi-Rückfällen,
  `VapixError.isAuth` = „neu anmelden“), `DigestAuth` (MD5/SHA-256, CryptoKit),
  `NetworkConfig`/`NTPConfig` (+ `validate()`, Masken-Helfer).
- HTTPS: `HTTPSProbe` prüft per TLS-Handshake (NWConnection, 2 min gecacht), sonst HTTP.
  Gemeinsame `URLSession` ohne Proxy/Cookies/Credential-Storage akzeptiert jedes Zertifikat.
  401 beantwortet nie URLSession selbst (`performDefaultHandling`), sondern `VapixClient`.
  URLSession fasst mehrere `WWW-Authenticate`-Header zu einem zusammen → `AuthChallenge.parse`
  zerlegt das.
- `Sources/AxisIPTool` – SwiftUI-App, wird vom Makefile mit `Resources/Info.plist` zum Bundle
  `Axis IP Tool.app` gepackt (Bundle-ID `io.github.reschcloud.AxisIpTool`).
- `Sources/axisctl` – CLI, Unterbefehle wie Linux.
- `Tests/AxisCoreTests` – Swift Testing. `FakeCamera` = lokaler HTTP(S)-Server auf `NWListener`
  (Port von Linux `fakeCamera`, zusätzlich SHA-256-Modus). HTTPS-Test nutzt
  `Fixtures/fake-camera.p12` (selbst signiert, Passwort „test“, nur im Speicher importiert →
  macOS 15+). In Tests `httpsPort: 1` übergeben (geschlossen → HTTP), Tests laufen parallel.

## Stand

- Schritt 1 der Reihenfolge aus SPEC.md §8 erledigt: Package-Gerüst, Makefile, Info.plist,
  `AxisDevice` + `DeviceRegistry` (portiert inkl. Tests aus `registry_test.go`), App zeigt leere
  Tabelle, `axisctl version`.
- Mit Xcode 27.2: `make test` (8 Tests grün), `make` (App + CLI, Universal arm64/x86_64,
  ad hoc signiert) und `make run` laufen.
- Schritt 2 erledigt: `VapixClient` mit Digest + Fake-Kamera-Tests (alle Go-Tests aus
  `vapix_test.go` portiert, dazu RFC-7616-Testvektoren und HTTPS); 24 Tests grün.
  Noch nicht an einer echten Kamera geprüft.
- Schritt 3 erledigt: `Enrichment.enrich` (wie Linux `enrich`, 6 s Zeitgrenze, liefert auch
  dann ein Teilergebnis; `nil` nur bei abgebrochener Suche) + `EnrichThrottle` (30 s je IP:Port).
- Nächster Schritt laut SPEC.md §8: 4. Bonjour, dann SSDP (`DiscoveryService`).
