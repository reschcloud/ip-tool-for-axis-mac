// SPDX-License-Identifier: GPL-3.0-or-later

import AxisCore
import Foundation

let usage = """
    axisctl – Axis-Geräte finden und grundkonfigurieren

    Befehle:
      list      Geräte suchen
      info      Geräteinformationen anzeigen
      init      ersten Administrator anlegen
      net       Netzwerk einstellen
      time      Zeitzone, Uhrzeit, NTP einstellen
      restart   Gerät neu starten
      reset     Werkseinstellungen
      batch     mehrere Geräte konfigurieren
      version   Version anzeigen

    Passwort aus $AXIS_PASSWORD oder per Abfrage. Global: --https-only
    """

var args = Array(CommandLine.arguments.dropFirst())
let httpsOnly = args.contains("--https-only")
args.removeAll { $0 == "--https-only" }

switch args.first ?? "" {
case "version", "--version":
    print("axisctl \(AxisIPToolVersion.string)")
case "", "-h", "--help", "help":
    print(usage)
case let cmd:
    FileHandle.standardError.write(Data("axisctl: „\(cmd)“ ist noch nicht umgesetzt\n".utf8))
    exit(2)
}
_ = httpsOnly
