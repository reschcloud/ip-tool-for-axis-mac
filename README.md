# Axis IP Tool für macOS

Native macOS-App und Kommandozeilenwerkzeug zum Finden und Grundkonfigurieren von
Axis-Netzwerkkameras – angelehnt an die **AXIS IP Utility**, Gegenstück zur
[Linux-Variante](https://github.com/reschcloud/axis-ip-tool-linux).
Kein offizielles Produkt der Axis Communications AB.

> **Status:** in Entwicklung. Siehe [SPEC.md](SPEC.md) für den geplanten Funktionsumfang.

## Bauen

Voraussetzungen: macOS 14 oder neuer, Xcode (für die App; `axisctl` baut auch mit den
Command Line Tools).

```sh
make            # App + CLI nach build/
make test
make run
sudo make install
```

## Aufbau

```
Sources/AxisCore     Suche, VAPIX-Client, Datenmodell (ohne UI)
Sources/AxisIPTool   SwiftUI-App
Sources/axisctl      CLI
Tests/AxisCoreTests  Tests (Swift Testing)
Resources/           Info.plist
```

## Lizenz

Copyright © 2026 Michael Resch

Dieses Programm ist freie Software: Sie können es unter den Bedingungen der
[GNU General Public License](LICENSE), Version 3 oder (nach Ihrer Wahl) jeder späteren Version,
weitergeben und/oder verändern. Es wird ohne jede Gewährleistung bereitgestellt.
