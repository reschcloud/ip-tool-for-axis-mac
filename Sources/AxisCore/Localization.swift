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

/// Help text of axisctl (English original; key of its translation).
public let axisctlUsage = """
    axisctl – find and set up Axis devices

    Usage: axisctl [--https-only] COMMAND …

    Commands:
      list     [-t 5s]                                  search for devices on the network
      info     <ip>[:port] [-u root]                    show model, firmware, network
      init     <ip> [-u root]                           create the first administrator (factory state)
      net      <ip> (-dhcp | -ip A/PREFIX [-gw G])
                    [-hostname H] [-dns A,B]            configure the network
      time     <ip> [-tz Europe/Vienna] [-sync=true]
                    [-ntp dhcp|off|SERVER,SERVER]       set time zone/clock/NTP
      restart  <ip>                                     restart
      reset    <ip> [-all] [-y]                         factory defaults (-all: including IP settings)
      batch    [DEVICE …] [-csv PLAN] …                 configure several devices
      version                                           show the version

    Login: -u USER (default root), password from $AXIS_PASSWORD or prompted.
    Connection: HTTPS if the device offers it (certificate not verified), otherwise HTTP.
      --https-only or AXIS_HTTPS_ONLY=1 forbids falling back to HTTP.
    Not implemented yet: init, net, time, restart, reset, batch.

    """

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
    "%@: no user yet – set a password first": "%@: noch kein Benutzer angelegt – bitte zuerst ein Passwort setzen",
    "%@: logged in": "%@: angemeldet",
    "Use HTTPS only": "Nur HTTPS verwenden",
    "Never fall back to unencrypted HTTP. Devices without HTTPS show “No HTTPS”.":
        "Nie auf unverschlüsseltes HTTP zurückfallen. Geräte ohne HTTPS zeigen „Kein HTTPS“.",
    "Credentials valid on all %d other devices": "Zugangsdaten bei allen %d weiteren Geräten gültig",
    "Credentials not valid on any other device": "Zugangsdaten bei keinem weiteren Gerät gültig",
    "Credentials valid on %d of %d other devices": "Zugangsdaten bei %d von %d weiteren Geräten gültig",
    "Searching for devices …": "Geräte werden gesucht …",
    "Bonjour and SSDP only find devices on this network segment.":
        "Bonjour und SSDP finden nur Geräte in diesem Netzwerksegment.",
    "Querying …": "Wird abgefragt …",
    "Checking login …": "Anmeldung wird geprüft …",
    "Login required": "Anmeldung erforderlich",
    "User name": "Benutzername",
    "Password": "Passwort",
    "Also use these credentials for all other devices not logged in (%d)":
        "Diese Zugangsdaten auch bei allen anderen nicht angemeldeten Geräten verwenden (%d)",
    "Cancel": "Abbrechen",
    "Log In": "Anmelden",
    "Log In …": "Anmelden …",
    "Open in Browser": "Im Browser öffnen",
    "Copy IP Address": "IP-Adresse kopieren",
    "Copy Serial Number": "Seriennummer kopieren",
    "Copy Details": "Details kopieren",
    "Filter by name, IP, serial number …": "Filtern nach Name, IP, Seriennummer …",
    "%d devices": "%d Geräte",
    "1 device": "1 Gerät",
    "Encrypted (certificate is not verified)": "Verschlüsselt (Zertifikat wird nicht geprüft)",
    "Unencrypted – the device does not offer HTTPS": "Unverschlüsselt – Gerät bietet kein HTTPS an",
    "User name or password rejected (or no administrator rights) – click to log in again":
        "Benutzername oder Passwort abgelehnt (oder keine Admin-Rechte) – klicken zum erneuten Anmelden",
    "Credentials checked": "Zugangsdaten geprüft",
    "The device is set up, password not entered yet – click to log in":
        "Gerät ist eingerichtet, Passwort noch nicht eingegeben – klicken zum Anmelden",
    "The device only shows firmware and exact model after logging in.":
        "Das Gerät zeigt Firmware und genaues Modell erst nach der Anmeldung.",
    "No administrator yet – the initial password will be settable in a later version":
        "Noch kein Administrator – das Erstpasswort lässt sich in einer späteren Version setzen",

    // axisctl
    "Invalid value for -%@: %@": "Ungültiger Wert für -%@: %@",
    "Option -%@ needs a value": "Option -%@ braucht einen Wert",
    "Unknown option %@": "Unbekannte Option %@",
    "Specify exactly one IP address": "Genau eine IP-Adresse angeben",
    "off": "aus",
    "via DHCP": "per DHCP",
    "active: %@": "aktiv: %@",
    "synchronized": "synchronisiert",
    "HTTP (unencrypted)": "HTTP (unverschlüsselt)",
    "factory state, no password set yet (axisctl init)": "Werkszustand, noch kein Passwort gesetzt (axisctl init)",
    "%@/%d (%@), gateway %@": "%@/%d (%@), Gateway %@",
    "static": "statisch",
    "Invalid search duration “%@”": "Ungültige Suchdauer „%@“",
    "No devices found.": "Keine Geräte gefunden.",
    "Note: %@": "Hinweis: %@",
    "Error: %@": "Fehler: %@",
    "Unknown command “%@” (see axisctl help)": "Unbekannter Befehl „%@“ (siehe axisctl help)",
    "Password for %@@%@: ": "Passwort für %@@%@: ",
    "No password entered": "Kein Passwort eingegeben",
    "Device %@ is not reachable (%@)": "Gerät %@ ist nicht erreichbar (%@)",
    axisctlUsage: """
    axisctl – Axis-Geräte finden und konfigurieren

    Aufruf: axisctl [--https-only] BEFEHL …

    Befehle:
      list     [-t 5s]                                  Geräte im Netz suchen
      info     <ip>[:port] [-u root]                    Modell, Firmware, Netzwerk anzeigen
      init     <ip> [-u root]                           Ersten Admin anlegen (Werkszustand)
      net      <ip> (-dhcp | -ip A/PRÄFIX [-gw G])
                    [-hostname H] [-dns A,B]            Netzwerk konfigurieren
      time     <ip> [-tz Europe/Vienna] [-sync=true]
                    [-ntp dhcp|off|SERVER,SERVER]       Zeitzone/Uhrzeit/NTP setzen
      restart  <ip>                                     Neustart
      reset    <ip> [-all] [-y]                         Werkseinstellungen (-all: auch IP-Einstellungen)
      batch    [GERÄT …] [-csv PLAN] …                  Mehrere Geräte konfigurieren
      version                                           Version anzeigen

    Anmeldung: -u BENUTZER (Standard root), Passwort aus $AXIS_PASSWORD oder Abfrage.
    Verbindung: HTTPS, wenn das Gerät es anbietet (Zertifikat wird nicht geprüft), sonst HTTP.
      --https-only bzw. AXIS_HTTPS_ONLY=1 verbietet den Rückfall auf HTTP.
    Noch nicht umgesetzt: init, net, time, restart, reset, batch.

    """,
    "axisctl: “%@” is not implemented yet": "axisctl: „%@“ ist noch nicht umgesetzt",
]
