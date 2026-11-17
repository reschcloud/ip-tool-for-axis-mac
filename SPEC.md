# Axis IP Tool für macOS – Spezifikation

> Quelle: Claude-Doc „Axis IP Tool für macOS – Spezifikation“
> (https://claude.ai/artifact/SiKoo61kDBVppNYVKg91FD), Stand 2026-11-17. Änderungen bitte dort
> und hier gleichziehen.

Ziel: eine vollständig native macOS-App plus Kommandozeilenwerkzeug, die funktional der Linux-Variante [axis-ip-tool-linux](https://github.com/reschcloud/axis-ip-tool-linux) (Stand v0.2.0) entspricht: Axis-Geräte im lokalen Netz finden, anzeigen und grundkonfigurieren, angelehnt an die AXIS IP Utility. Keine gemeinsame Codebasis mit Linux, aber gleiche Funktionen, gleiches Verhalten und dieselben Erkenntnisse zu VAPIX und Firmware-Eigenheiten. Kein offizielles Produkt der Axis Communications AB.

## 1. Rahmenbedingungen

- Name „Axis IP Tool“, Bundle-ID `io.github.reschcloud.AxisIpTool` (wie Linux), Repo `github.com/reschcloud/axis-ip-tool-macos`, Lizenz GPL-3.0-or-later
- Sprache: Swift 6 mit striktem Concurrency-Checking, UI: SwiftUI, AppKit nur wo nötig
- Minimum: macOS 14 (Sonoma), Universal Binary (Apple Silicon und Intel)
- Keine Fremdabhängigkeiten, nur Apple-Frameworks: Network, Foundation (URLSession), CryptoKit (Digest-Hashes), Security (Schlüsselbund), OSLog
- Reines Swift Package ohne `.xcodeproj`: Ein Makefile baut per `swift build`, packt das `.app`-Bundle mit Info.plist und signiert es; Xcode öffnet `Package.swift` direkt. **Xcode muss installiert sein**: Die Command Line Tools (Swift 6.4, SDK 27) liefern die Makro-Plugins für SwiftUI (`@State`) und Swift Testing (`@Test`) nicht mit; nur `axisctl` baut ohne Xcode. Der Build-Ordner liegt außerhalb des Repos (`~/Library/Caches`), weil `codesign` an den Dateiattributen des Nextcloud-Ordners scheitert
- Zwei Programme wie bei Linux: die App und das CLI `axisctl`
- Verteilung: DMG über GitHub Releases, signiert und notarisiert mit Developer ID; nicht im Mac App Store. Die App aktualisiert sich nicht selbst, die Version steht in „Über Axis IP Tool“ und `axisctl version`
- Lokalisierung: Deutsch (Hauptsprache, wie Linux) und Englisch. UI-Texte, Code-Kommentare und Commit-Messages auf Deutsch

## 2. Funktionsumfang (MVP)

Der MVP entspricht dem Funktionsumfang der Linux-Variante v0.2.0; mit \* markierte Punkte gibt es zusätzlich nur auf macOS.

| Funktion | Umsetzung |
| --- | --- |
| Geräte finden | Bonjour + SSDP, automatisch beim Start und laufend, ⌘R erneut suchen |
| Suche über IP-Bereiche\* | aktive Abfrage für geroutete Netze ohne Multicast (3.1) |
| Modell, Seriennummer, Firmware | `basicdeviceinfo.cgi`, bei gesperrten Geräten nach der Anmeldung |
| Werkszustand erkennen, Erstpasswort | `systemready.cgi`, `pwdgrp.cgi` |
| Anmelden | Zugangsdaten je Gerät, wahlweise für alle nicht angemeldeten Geräte; optional im Schlüsselbund\* |
| IPv4 (DHCP/statisch), Hostname, DNS | `network_settings.cgi`, Fallback `param.cgi` |
| Zeitzone und Uhrzeit | `time.cgi`, Fallback `date.cgi` |
| NTP-Server | `ntp.cgi`, Fallback `param.cgi` |
| Vorschaubild | `jpg/image.cgi`, 1 Bild/s |
| Mehrere Geräte auf einmal | Passwort, fortlaufende IPs, Hostname-Muster, Zeit/NTP; CSV-Plan; Protokoll als CSV |
| Webseite öffnen, Neustart | Standardbrowser, `restart.cgi` |
| Werkseinstellungen (wahlweise mit IP) | `factorydefault.cgi` / `hardfactorydefault.cgi` |
| Details kopieren, Liste als CSV\* | Zwischenablage, Dateiexport |
| Kommandozeile | `axisctl` mit denselben Unterbefehlen wie Linux (siehe 5) |

Später (nicht MVP): Firmware-Update, Identifizieren (LED/Signalton), MJPEG-Livestream, Menüleisten-Modus, Wahl der Netzwerkschnittstelle.

IP-Zuweisung per ARP/Ping entfällt vorerst: Die Linux-Variante hat sie am 2026-11-17 entfernt. Damit entfallen auch der privilegierte Helper und die Root-Rechte.

## 3. Geräteerkennung

- Bonjour mit `NWBrowser` auf `_axis-video._tcp` und `_vapix-http._tcp`, Endpunkte auf IPv4 auflösen (Loopback ignorieren). Seriennummer aus dem TXT-Eintrag `macaddress`, sonst aus dem Dienstnamen („AXIS M3045-V - ACCC8E123456“ → Name + Seriennummer). Der Dienstname liefert auch das Modell, wenn die Geräteinfos gesperrt sind. Verschwindet ein Dienst, wird das Gerät als offline markiert.
- SSDP/UPnP: M-SEARCH an 239.255.255.250:1900 sofort und dann alle 30 s; Antworten mit „AXIS“ im Server-Header oder in der Device-Description auswerten.
- Zusammenführen in einer Registry (wird von App und CLI genutzt): Schlüssel = Seriennummer, sonst IP; Einträge ohne Seriennummer werden umgeschlüsselt, sobald sie bekannt ist. Eine Link-Local-Adresse (169.254/16) verdrängt keine routbare. Der vom Gerät gelesene Hostname hat Vorrang vor dem mDNS-Namen (ältere Firmware kündigt immer `axis-<seriennummer>` an). Zustandsangaben gelten nur für die Adresse, unter der sie ermittelt wurden.
- Anreicherung je Fund (höchstens alle 30 s pro Adresse, Timeout 6 s), ohne Anmeldung:
  - `basicdeviceinfo.cgi`, Methode `getAllUnrestrictedProperties` → Modell, Firmware, Seriennummer. Neuere AXIS OS (gesehen an P3225-VE Mk II) antworten nach dem Anlegen eines Benutzers mit 401 → Gerät gilt als gesperrt; die Firmware wird nach der Anmeldung mit `getAllProperties` nachgeladen. Sehr alte Firmware ohne JSON-API: `param.cgi`.
  - Werkszustand über `systemready.cgi` (`needsetup`, ohne Anmeldung). AXIS OS 11 beantwortet `pwdgrp.cgi?action=get` auch im Werkszustand mit 401; die alte Heuristik der AXIS IP Utility (anonymes `pwdgrp.cgi` antwortet = kein Benutzer) ist nur Rückfall für alte Firmware.
  - Protokoll: TLS-Handshake auf Port 443, Ergebnis 2 min gecacht → HTTPS, sonst HTTP-Port des Funds. Nur melden, wenn das Gerät unter dieser Adresse geantwortet hat (sonst erscheint eine tote Link-Local-Adresse als „HTTP“).
- Info.plist: `NSLocalNetworkUsageDescription` und `NSBonjourServices` mit beiden Diensttypen. macOS fragt beim ersten Start nach Zugriff aufs lokale Netz; ohne Freigabe kommen weder Bonjour- noch SSDP-Antworten an → verständlichen Hinweis anzeigen. Das CLI hat keine eigene Info.plist; das Verhalten dort in Claude Code prüfen.
- SSDP-Antworten kommen auf einem zufälligen UDP-Port zurück; eine strenge Firewall kann sie blockieren, Bonjour ist davon nicht betroffen.

### 3.1 Suche über IP-Adressen (nur macOS)

- Bonjour und SSDP reichen nicht über Router hinweg, daher zusätzlich aktive Suche über IP-Bereiche
- Eingabe: CIDR (z. B. 10.20.0.0/22), Bereich von–bis oder einzelne Adressen; zuletzt genutzte Bereiche merken
- Ablauf je Adresse: TCP-Verbindung auf Port 80 und 443 prüfen (NWConnection, kurzer Timeout), dann `basicdeviceinfo.cgi`. Treffer sind gültige Axis-Antworten und auch ein 401, wenn `systemready.cgi` antwortet oder die Digest-Realm auf Axis hinweist (gesperrte Geräte, in Claude Code an echter Kamera prüfen)
- Parallel mit begrenzter Nebenläufigkeit (TaskGroup, z. B. 64 gleichzeitig), Fortschrittsanzeige und Abbrechen-Button
- Größenlimit mit Warnung ab /16, damit keine riesigen Netze versehentlich gescannt werden
- Gefundene Geräte landen in derselben Liste und Registry, Quelle „IP-Scan“. Im CLI als `axisctl list -range 10.20.0.0/22`

## 4. Konfiguration über VAPIX

### 4.1 Verbindung und Anmeldung

- Eigene HTTP-Digest-Implementierung mit MD5 und SHA-256 (CryptoKit), `qop=auth`, Basic nur wenn das Gerät es verlangt. Grund: URLSession beherrscht Digest mit SHA-256 nicht zuverlässig; die Linux-Variante löst das genauso.
- HTTPS bevorzugen, Rückfall auf HTTP. Einstellung „Nur HTTPS verwenden“ (App: Einstellungen, CLI: `--https-only`) verbietet den Rückfall; Geräte ohne HTTPS zeigen dann den Status „Kein HTTPS“.
- Selbst ausgestellte Zertifikate werden ohne Prüfung akzeptiert und auch nicht gemerkt (bewusste Entscheidung, wie Linux): verschlüsselt, aber kein Schutz gegen einen aktiven Angreifer im Netz. In der README so benennen.
- Zugangsdaten nur über `pwdgrp.cgi?action=get` prüfen (verlangt immer Admin). `basicdeviceinfo.cgi` und `param.cgi` antworten je nach Gerät auch anonym, also auch bei falschem Passwort. Jede 401 mit gespeicherten Zugangsdaten setzt „Passwort falsch“.
- Zugangsdaten liegen im Speicher; optional pro Gerät im Schlüsselbund (`kSecClassInternetPassword`, nur macOS). Beim Anmelden: „Diese Zugangsdaten auch bei allen anderen nicht angemeldeten Geräten verwenden (n)“.

### 4.2 Erstpasswort und Netzwerk

- Erstpasswort im Werkszustand: `POST /axis-cgi/pwdgrp.cgi` mit `action=add`, `grp=root` für root sonst `users`, `sgrp=admin:operator:viewer:ptz`, ohne Anmeldung. Antwortet die Firmware mit „error“ (ältere Geräte mit vorhandenem root ohne Passwort) → `action=update`. Eine 401 heißt: es gibt schon einen Benutzer.
- Netzwerk: `network_settings.cgi` mit `getNetworkInfo`, `setResolverConfiguration`, `setHostnameConfiguration`, zuletzt `setIPv4AddressConfiguration` (IPv4 statisch/DHCP, Präfix, Gateway, DNS, Hostname). Fallback für ältere Firmware: `param.cgi` (Network.\*). Greift der Hostname per JSON nicht, per `param.cgi` nachsetzen.
- Ein Verbindungsabbruch nach dem Setzen der IP gilt als Erfolg. Danach das Gerät unter der neuen Adresse neu anreichern.
- Eingaben validieren: IPv4-Format, Präfix oder Maske, Gateway im selben Netz, Hostname nach RFC 1123.

### 4.3 Datum, Zeit, NTP

- Zeitzone: `time.cgi` `setTimeZone` (IANA-Name, Vorschlag = Zeitzone des Macs); Uhrzeit vom Mac übernehmen: `setDateTime`, Fallback `date.cgi?action=set`.
- NTP: `ntp.cgi` `getNTPInfo`/`setNTPClientConfiguration` (aus, per DHCP, manuelle Server), Fallback `param.cgi`. Manuelle Uhrzeit nur ohne NTP sinnvoll.

### 4.4 Vorschaubild

- Schnappschuss per `GET /axis-cgi/jpg/image.cgi` (Breite wählbar, z. B. 640) mit Anmeldung, automatisch 1 Bild/s, solange das Fenster offen ist. Antwort auf JPEG-Signatur prüfen.
- Mehrkanal-Geräte und Encoder: Kanal wählbar (`camera=1…n`)
- Anzeige im Inspector und als eigenes Fenster, Bild speichern oder kopieren
- Zugangsdaten bei Bedarf abfragen; Fehler wie 401 oder kein Bild verständlich anzeigen

### 4.5 Neustart und Werkseinstellungen

- Neustart: `restart.cgi`, mit Bestätigung
- Werkseinstellungen: `factorydefault.cgi` (Netzwerkeinstellungen bleiben, Voreinstellung) oder `hardfactorydefault.cgi` (alles, das Gerät ist danach unter einer anderen Adresse). Abbruch der Verbindung gilt als Erfolg

### 4.6 Mehrfachkonfiguration

- Mehrere Geräte auswählen → gemeinsame Einstellungen: Erstpasswort bzw. Anmeldung, IP-Bereich (Start-IP/Präfix, Gateway, DNS) oder DHCP, Hostname-Muster, Zeitzone, NTP. Leere Felder bedeuten „nicht ändern“.
- Planung (`BatchPlanner`): Reihenfolge nach IP oder Seriennummer; fortlaufende IPs ab Start, überspringt belegte Adressen (bekannte Geräte und TCP 80/443 antwortet oder lehnt ab), Gateway, Netz- und Broadcast-Adresse.
- Hostname-Muster: fester Text plus `#` für eine fortlaufende Nummer (`kamera-##` → kamera-01, Startwert einstellbar) und/oder `@` für die letzte Zahl der IP (`cam-@` → cam-20). Großbuchstaben, Leerzeichen, `_` und Umlaute werden angepasst.
- Vorschau-Tabelle mit geplanter IP und Hostname, einzeln änderbar; Konflikte (doppelt, belegt, außerhalb des Netzes, ungültiger Hostname) werden nach jeder Änderung neu geprüft und markiert.
- Alternativ CSV-Plan: Spalten Seriennummer, IP, Hostname; Trennzeichen `;`, `,` oder Tab; Kopfzeile optional, Spalten in beliebiger Reihenfolge. Seriennummern ohne passendes Gerät melden.
- Ausführung nacheinander, je Gerät: Erstpasswort → Anmeldung prüfen → Zeitzone → NTP → Netzwerk (Hostname, IP zuletzt). Ein Fehler stoppt die übrigen Geräte nicht. Fortschritt je Gerät, am Ende Protokoll als CSV (Semikolon-getrennt) speichern.
- Die Linux-Tests in `internal/axis/batch_test.go` als Vorlage für die Swift-Tests übernehmen.

## 5. Architektur

Ein Swift Package mit drei Zielen, kein Helper mehr.

- `AxisCore` (Library, ohne UI): `AxisDevice` (inkl. Status und Verbindung), `DeviceRegistry`, `DiscoveryService` (Bonjour + SSDP + IP-Scan als `AsyncStream`), `VapixClient` (actor, async/await) mit `DigestAuth`, `BatchPlanner`/`BatchRunner`, CSV (Plan lesen, Liste und Protokoll schreiben), `KeychainStore`, `Settings` (UserDefaults: Nur HTTPS, letzte IP-Bereiche)
- `AxisIPTool` (ausführbar, SwiftUI-App): Views und `DeviceListModel` mit `@Observable`; das Makefile packt es mit `Info.plist` und Icon zu `Axis IP Tool.app`
- `axisctl` (ausführbar, CLI): Unterbefehle wie Linux – `list` (`-t` Suchdauer, `-range`\*), `info`, `init`, `net` (`-ip`, `-gw`, `-dns`, `-hostname`, `-dhcp`), `time` (`-tz`, `-sync`, `-ntp`), `restart`, `reset` (`-all`, `-y`), `batch` (`-init`, `-ip`, `-hostname`, `-ntp`, `-csv`, `-dry-run`), `version`; global `--https-only`. Passwort aus `$AXIS_PASSWORD` oder Terminal-Abfrage. Ohne Fremdbibliothek für das Argument-Parsing
- Logging mit OSLog, keine Passwörter loggen

## 6. Oberfläche

- Hauptfenster: `Table` mit den Spalten Name, Hostname, IP-Adresse (numerisch sortiert, Voreinstellung), Seriennummer, Modell, Firmware, Verbindung (HTTPS/HTTP), Status. Zellen aktualisieren sich live, ohne dass die Auswahl verloren geht
- Status in dieser Rangfolge: Offline → Kein HTTPS (nur bei „Nur HTTPS“) → Kein Passwort gesetzt → Passwort falsch → Link-Local-Adresse → Angemeldet → Nicht angemeldet. „Nicht angemeldet“ und „Passwort falsch“ sind klickbar und öffnen die Anmeldung; „Gesperrt“ nur als Tooltip
- Toolbar: Aktualisieren, Suchfeld (filtert alle Spalten), Mehrere konfigurieren, Netzwerk, Datum & Zeit, Vorschau, Im Browser öffnen; IP-Bereich durchsuchen\*
- Inspector rechts mit Gerätedetails und Vorschaubild, Kopieren in die Zwischenablage
- Sheets: Anmelden, Passwort setzen, Netzwerk, Datum & Zeit, Neustart und Werkseinstellungen (mit Bestätigung, Option „Netzwerkeinstellungen behalten“), Mehrfach-Assistent mit `NavigationStack` (Einstellungen → Vorschau mit Konflikten → Ausführung mit Protokoll)
- Mehrfachauswahl mit ⌘/⇧-Klick und ⌘A; Kontextmenü pro Zeile; Tastaturkürzel ⌘R aktualisieren, ⌘O im Browser öffnen, ⌘, Einstellungen
- Einstellungsfenster: „Nur HTTPS verwenden“, Zugangsdaten im Schlüsselbund speichern
- Hell/Dunkel automatisch wie native macOS-Apps

## 7. Tests

- Swift Testing (`import Testing`), läuft mit `make test` (braucht Xcode)
- Parser mit Beispielantworten als Fixtures: Dienstnamen, TXT-Einträge, SSDP-Header, Device-XML, `basicdeviceinfo`, `getNetworkInfo`, `getNTPInfo`, `param.cgi`-Listen, CSV-Plan
- Registry: Umschlüsseln, Link-Local-Vorrang, Hostname-Vorrang, Gesperrt-Status (Vorlage: Linux `registry_test.go`)
- `BatchPlanner`: IP-Vergabe, Überspringen, Hostname-Muster, Konfliktprüfung (Vorlage: Linux `batch_test.go`)
- `VapixClient` gegen eine Fake-Kamera im Test (lokaler HTTP-Server mit `NWListener`) inkl. Digest MD5/SHA-256, gesperrter Geräteinfos, Werkszustand, NTP, Snapshot (Vorlage: Linux `vapix_test.go`)
- Manuell an echten Kameras: AXIS P3225-VE Mk II und Q2101-TE (AXIS OS 11.11) sind vorhanden; zusätzlich eine ältere Firmware 9.x, falls verfügbar

## 8. Anleitung für Claude Code (Inhalt für CLAUDE.md)

- Projekt: native macOS-App „Axis IP Tool“ plus CLI `axisctl` in Swift/SwiftUI; diese Spezifikation liegt als SPEC.md im Repo
- Referenz für Verhalten und Fallstricke ist die Linux-Variante `axis_ip_tool_linux` (Pfad siehe CLAUDE.md; dort CLAUDE.md, `internal/axis`): bei Unklarheiten dort nachsehen, Ergebnisse gleich halten
- Keine Fremdabhängigkeiten, nur Apple-Frameworks; Kernlogik in `AxisCore`, App und CLI dünn
- Bauen und testen mit `make` bzw. `swift build` und `swift test`; nie nacktes `swift build` im Repo, der Build-Ordner gehört nach `~/Library/Caches`
- Reihenfolge:
  1. Package-Gerüst, Makefile, App-Bundle, Modelle und Registry mit Tests
  2. `VapixClient` mit Digest, Fake-Kamera-Tests
  3. Anreicherung (`basicdeviceinfo`, `systemready`, HTTPS-Erkennung)
  4. Bonjour, dann SSDP
  5. `axisctl list` und `info` – früher Test an echten Kameras
  6. SwiftUI-Tabelle mit Status und Anmelden
  7. Erstpasswort, Netzwerk, Datum/Zeit/NTP (jeweils CLI + App)
  8. Vorschaubild, Neustart, Werkseinstellungen
  9. Mehrfachkonfiguration (Planner, `axisctl batch`, Assistent)
  10. IP-Bereichssuche, CSV-Export, Schlüsselbund
  11. Release: DMG, Signatur, Notarisierung, GitHub-Actions-Workflow
- VAPIX-Endpunkte gegen die offizielle VAPIX-Doku und eine echte Kamera prüfen
- Nach jedem Schritt: bauen, Tests laufen lassen, kurz committen

## 9. Offene Fragen

- Gibt es eine Developer ID (Apple Developer Program)? Ohne sie bleibt das DMG ad hoc signiert, und Gatekeeper warnt beim ersten Start.
- Zusätzlich als Homebrew-Cask anbieten (Gegenstück zum `install.sh` der Linux-Variante)?
- Schlüsselbund nur für die App oder auch für `axisctl`?
