// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// User-facing text is written in English in the code; `tr` translates it.
// The table lives in code (not in a resource bundle) so that `axisctl`, a single binary in
// /usr/local/bin, can use it as well. To add a language: extend `Language` and add a table.

/// UI language. Follows the system or per-app language setting (System Settings > General >
/// Language & Region > Applications).
public enum Language: String, Sendable, CaseIterable {
    case en, de

    public static let current: Language = {
        for id in Locale.preferredLanguages {
            if let l = Language(rawValue: String(id.prefix(2))) { return l }
        }
        return .en
    }()
}

/// Translates English UI text into `lang`. Unknown text stays English.
public func tr(_ english: String, _ lang: Language = .current) -> String {
    switch lang {
    case .en: english
    case .de: germanTable[english] ?? english
    }
}

/// Like `tr`, with `String(format:)` placeholders (%@, %d).
public func tr(format english: String, _ args: any CVarArg..., lang: Language = .current) -> String {
    String(format: tr(english, lang), arguments: args)
}

let germanTable: [String: String] = [
    // Device status
    "Offline": "Offline",
    "No HTTPS": "Kein HTTPS",
    "No password set": "Kein Passwort gesetzt",
    "Wrong password": "Passwort falsch",
    "Link-local address": "Link-Local-Adresse",
    "Logged in": "Angemeldet",
    "Not logged in": "Nicht angemeldet",

    // VAPIX errors
    "Wrong user name or password": "Benutzername oder Passwort falsch",
    "Wrong user name or password (no administrator rights)":
        "Benutzername oder Passwort falsch (keine Admin-Rechte)",
    "Wrong user name or password: the device has no user yet – set a password first":
        "Benutzername oder Passwort falsch: Gerät hat noch keinen Benutzer – zuerst ein Passwort setzen",
    "The device already has a user – the password can only be changed after logging in (web interface)":
        "Gerät hat bereits einen Benutzer – Passwort nur mit Anmeldung (Weboberfläche) änderbar",
    "Not supported by the firmware": "Von der Firmware nicht unterstützt",
    "The device is not reachable via HTTPS (setting “HTTPS only”)":
        "Gerät ist nicht per HTTPS erreichbar (Einstellung „Nur HTTPS“)",
    "%@: %@ (code %d)": "%@: %@ (Code %d)",
    "HTTP %d from %@": "HTTP %d von %@",
    "%@: invalid response": "%@: ungültige Antwort",
    "Invalid address %@": "Ungültige Adresse %@",
    "Host name: %@": "Hostname: %@",
    "The device did not apply the host name “%@”": "Gerät hat den Hostnamen „%@“ nicht übernommen",
    "The device returned no image (camera disabled or no video channel?)":
        "Gerät lieferte kein Bild (Kamera deaktiviert oder kein Videokanal?)",

    // Discovery
    "Local network access denied – allow it in System Settings › Privacy & Security › Local Network":
        "Zugriff aufs lokale Netzwerk verweigert – in Systemeinstellungen › Datenschutz & Sicherheit › Lokales Netzwerk erlauben",
    "Bonjour/mDNS not available: %@": "Bonjour/mDNS nicht verfügbar: %@",
    "SSDP: %@": "SSDP: %@",

    // Configuration errors
    "Invalid IP address “%@”": "Ungültige IP-Adresse „%@“",
    "Invalid prefix /%d": "Ungültiges Präfix /%d",
    "Invalid gateway “%@”": "Ungültiges Gateway „%@“",
    "The gateway is not in the subnet": "Gateway liegt nicht im Subnetz",
    "Host name missing": "Hostname fehlt",
    "Invalid DNS server “%@”": "Ungültiger DNS-Server „%@“",
    "Invalid NTP server “%@”": "Ungültiger NTP-Server „%@“",
    "Specify at least one NTP server or choose “via DHCP”":
        "Mindestens einen NTP-Server angeben oder „per DHCP“ wählen",
    "Invalid subnet mask “%@”": "Ungültige Subnetzmaske „%@“",

    // App
    "Refresh": "Aktualisieren",
    "Name": "Name",
    "Host name": "Hostname",
    "IP address": "IP-Adresse",
    "Serial number": "Seriennummer",
    "Model": "Modell",
    "Firmware": "Firmware",
    "Connection": "Verbindung",
    "Status": "Status",
    "No devices found": "Keine Geräte gefunden",
    "Discovery is not implemented yet.": "Die Suche ist noch nicht umgesetzt.",

    // axisctl
    """
    axisctl – find and set up Axis devices

    Commands:
      list      search for devices
      info      show device information
      init      create the first administrator
      net       configure the network
      time      set time zone, clock, NTP
      restart   restart a device
      reset     factory defaults
      batch     configure several devices
      version   show the version

    Password from $AXIS_PASSWORD or prompted. Global option: --https-only
    """: """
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

    Passwort aus $AXIS_PASSWORD oder per Abfrage. Globale Option: --https-only
    """,
    "axisctl: “%@” is not implemented yet": "axisctl: „%@“ ist noch nicht umgesetzt",
]
