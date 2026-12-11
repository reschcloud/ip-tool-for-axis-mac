// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// User-facing text is written in English in the code; `tr` translates it.
// The table lives in code (not in a resource bundle) so that `ip-tool-for-axis-cli`, a single binary in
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

/// Help text of ip-tool-for-axis-cli (English original; key of its translation).
public let cliUsage = """
    ip-tool-for-axis-cli – find and configure Axis devices

    Usage: ip-tool-for-axis-cli [--https-only] COMMAND …

    Commands:
      list     [-t 5s] [-ip TARGET …] [-json | -csv]    discover devices on the network
                                                         (TARGET: address, host name, URL,
                                                         CIDR or range; repeatable)
      info     <ip>[:port] [-u root]                    show model, firmware, network
      init     <ip> [-u root]                           create the first administrator (factory state),
                    [-freq 50] [-mount ceiling]         set power line frequency/mounting position
                    [-ipv6=true]                        and enable/disable IPv6
      net      <ip> (-dhcp | -ip A/PREFIX [-gw G])
                    [-hostname H] [-dns A,B]            configure the network
      time     <ip> [-tz Europe/Vienna] [-sync=true]
                    [-ntp dhcp|off|SERVER,SERVER]       set time zone/clock/NTP
      identify <ip> [-d 30s] [-stop]                    flash the status LED to find the device
      restart  <ip>                                     restart
      reset    <ip> [-all] [-y]                         factory defaults (-all: including IP settings)
      batch    [DEVICE …] [-csv PLAN] …                 configure several devices (batch -h)
      firmware <ip> … [-version V | -file F.bin]        compare with axis.com / update the firmware,
                    [-factory none|soft|hard] [-y]      several devices one after another (firmware -h)
      ptz      <ip> [-zoom in|out] [-af] [-calibrate]   show PTZ/lens capabilities, test zoom/AF/calibration
      version                                           show the version

    Login: -u USER (default root), password from $AXIS_PASSWORD or prompted.
    Connection: HTTPS if the device offers it (certificate not verified), otherwise HTTP.
      --https-only or AXIS_HTTPS_ONLY=1 forbids falling back to HTTP.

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
    "Invalid host name “%@” (letters, digits and hyphens only)":
        "Ungültiger Hostname „%@“ (nur Buchstaben, Ziffern und Bindestriche)",
    "User name and password required": "Benutzername und Passwort erforderlich",
    "Passwords do not match": "Passwörter stimmen nicht überein",
    "Please use at least 8 characters": "Bitte mindestens 8 Zeichen verwenden",
    "User “%@” created on %@": "Benutzer „%@“ auf %@ angelegt",
    "New address %@ set – the list will be refreshed": "Neue Adresse %@ gesetzt – Liste wird aktualisiert",
    "Switched to DHCP – the list will be refreshed": "Auf DHCP umgestellt – Liste wird aktualisiert",
    "Network settings saved": "Netzwerkeinstellungen gespeichert",
    "Date & time saved": "Datum & Zeit gespeichert",
    "New password: ": "Neues Passwort: ",
    "Repeat: ": "Wiederholen: ",
    "Warning: the device does not offer HTTPS – the password is sent unencrypted.":
        "Warnung: Gerät bietet kein HTTPS – das Passwort wird unverschlüsselt übertragen.",
    "User “%@” created.": "Benutzer „%@“ angelegt.",
    "Nothing to change – use -dhcp, -ip, -hostname or -dns": "Nichts zu ändern – -dhcp, -ip, -hostname oder -dns angeben",
    "Network settings applied.": "Netzwerkeinstellungen übernommen.",
    "Date & time set.": "Datum & Zeit gesetzt.",

    // App: configuration dialogs
    "Password – %@": "Passwort – %@",
    "This device already has a user. To change the password, use the web interface or reset the device.":
        "Auf diesem Gerät ist bereits ein Benutzer eingerichtet. Zum Ändern des Passworts bitte die Weboberfläche verwenden oder das Gerät zurücksetzen.",
    "Close": "Schließen",
    "Set": "Setzen",
    "Apply": "Übernehmen",
    "Creates the first administrator on a device in factory state. From AXIS OS 10 on, a user name other than “root” is possible.":
        "Legt den ersten Administrator auf einem Gerät im Werkszustand an. Ab AXIS OS 10 ist auch ein anderer Benutzername als „root“ möglich.",
    "⚠ This device is only reachable via HTTP. The password is sent unencrypted and can be read on the local network.":
        "⚠ Dieses Gerät ist nur per HTTP erreichbar. Das Passwort wird unverschlüsselt übertragen und kann im lokalen Netz mitgelesen werden.",
    "Repeat password": "Passwort wiederholen",
    "Network – %@": "Netzwerk – %@",
    "Obtain IPv4 via DHCP": "IPv4 per DHCP beziehen",
    "Subnet mask / prefix": "Subnetzmaske / Präfix",
    "Default gateway": "Standard-Gateway",
    "Host name via DHCP": "Hostname per DHCP",
    "DNS servers via DHCP": "DNS-Server per DHCP",
    "DNS server 1": "DNS-Server 1",
    "DNS server 2": "DNS-Server 2",
    "Older firmware: configuration via param.cgi": "Ältere Firmware: Konfiguration über param.cgi",
    "Date & Time – %@": "Datum & Zeit – %@",
    "Time zone": "Zeitzone",
    "Time zone (IANA, e.g. Europe/Vienna)": "Zeitzone (IANA, z. B. Europe/Vienna)",
    "Unknown time zone": "Unbekannte Zeitzone",
    "Time synchronization (NTP)": "Zeitsynchronisierung (NTP)",
    "NTP settings could not be read: %@": "NTP-Einstellungen konnten nicht gelesen werden: %@",
    "Synchronize the clock via NTP": "Uhrzeit per NTP synchronisieren",
    "Obtain NTP servers via DHCP": "NTP-Server per DHCP beziehen",
    "NTP server 1": "NTP-Server 1",
    "NTP server 2": "NTP-Server 2",
    "Manual": "Manuell",
    "Set the clock from this Mac now": "Uhrzeit jetzt von diesem Mac übernehmen",
    "Only useful without NTP": "Nur ohne NTP sinnvoll",
    "Servers in use: %@": "Verwendete Server: %@",
    "The clock is synchronized.": "Uhrzeit ist synchronisiert.",
    "The clock is not synchronized yet.": "Uhrzeit ist noch nicht synchronisiert.",
    "Older firmware: only one NTP server via param.cgi.": "Ältere Firmware: nur ein NTP-Server über param.cgi.",
    "Set Password …": "Passwort setzen …",
    "Network …": "Netzwerk …",
    "Date & Time …": "Datum & Zeit …",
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
    "No administrator yet – click to set the initial password":
        "Noch kein Administrator – klicken, um das Erstpasswort zu setzen",

    // ip-tool-for-axis-cli
    "Invalid value for -%@: %@": "Ungültiger Wert für -%@: %@",
    "Option -%@ needs a value": "Option -%@ braucht einen Wert",
    "Unknown option %@": "Unbekannte Option %@",
    "Specify exactly one IP address": "Genau eine IP-Adresse angeben",
    "off": "aus",
    "via DHCP": "per DHCP",
    "active: %@": "aktiv: %@",
    "synchronized": "synchronisiert",
    "HTTP (unencrypted)": "HTTP (unverschlüsselt)",
    "factory state, no password set yet (ip-tool-for-axis-cli init)": "Werkszustand, noch kein Passwort gesetzt (ip-tool-for-axis-cli init)",
    "%@/%d (%@), gateway %@": "%@/%d (%@), Gateway %@",
    "static": "statisch",
    "Invalid search duration “%@”": "Ungültige Suchdauer „%@“",
    "No devices found.": "Keine Geräte gefunden.",
    "Note: %@": "Hinweis: %@",
    "Error: %@": "Fehler: %@",
    "Unknown command “%@” (see ip-tool-for-axis-cli help)": "Unbekannter Befehl „%@“ (siehe ip-tool-for-axis-cli help)",
    "Password for %@@%@: ": "Passwort für %@@%@: ",
    "No password entered": "Kein Passwort eingegeben",
    "Device %@ is not reachable (%@)": "Gerät %@ ist nicht erreichbar (%@)",
    cliUsage: """
    ip-tool-for-axis-cli – Axis-Geräte finden und konfigurieren

    Aufruf: ip-tool-for-axis-cli [--https-only] BEFEHL …

    Befehle:
      list     [-t 5s] [-ip ZIEL …] [-json | -csv]      Geräte im Netz suchen
                                                         (ZIEL: Adresse, Hostname, URL,
                                                         CIDR oder Bereich; mehrfach möglich)
      info     <ip>[:port] [-u root]                    Modell, Firmware, Netzwerk anzeigen
      init     <ip> [-u root]                           Ersten Admin anlegen (Werkszustand),
                    [-freq 50] [-mount ceiling]         Netzfrequenz/Montageposition setzen
                    [-ipv6=true]                        und IPv6 ein-/ausschalten
      net      <ip> (-dhcp | -ip A/PRÄFIX [-gw G])
                    [-hostname H] [-dns A,B]            Netzwerk konfigurieren
      time     <ip> [-tz Europe/Vienna] [-sync=true]
                    [-ntp dhcp|off|SERVER,SERVER]       Zeitzone/Uhrzeit/NTP setzen
      identify <ip> [-d 30s] [-stop]                    Status-LED blinken lassen, um das Gerät zu finden
      restart  <ip>                                     Neustart
      reset    <ip> [-all] [-y]                         Werkseinstellungen (-all: auch IP-Einstellungen)
      batch    [GERÄT …] [-csv PLAN] …                  Mehrere Geräte konfigurieren (batch -h)
      firmware <ip> … [-version V | -file F.bin]        Mit axis.com vergleichen / Firmware aktualisieren,
                    [-factory none|soft|hard] [-y]      mehrere Geräte nacheinander (firmware -h)
      ptz      <ip> [-zoom in|out] [-af] [-calibrate]   PTZ-/Objektivfunktionen anzeigen, Zoom/AF/Kalibrierung testen
      version                                           Version anzeigen

    Anmeldung: -u BENUTZER (Standard root), Passwort aus $AXIS_PASSWORD oder Abfrage.
    Verbindung: HTTPS, wenn das Gerät es anbietet (Zertifikat wird nicht geprüft), sonst HTTP.
      --https-only bzw. AXIS_HTTPS_ONLY=1 verbietet den Rückfall auf HTTP.

    """,
    "ip-tool-for-axis-cli: “%@” is not implemented yet": "ip-tool-for-axis-cli: „%@“ ist noch nicht umgesetzt",
    "Stop": "Stopp",
    "Encrypted connections (HTTPS) only": "Nur verschlüsselte Verbindungen (HTTPS)",
    "HTTP is allowed again if a device doesn't offer HTTPS": "HTTP ist wieder erlaubt, wenn ein Gerät kein HTTPS anbietet",
    "Manual camera %@: %@": "Manuelle Kamera %@: %@",
    "Credentials forgotten – log in again when needed": "Zugangsdaten vergessen – bei Bedarf erneut anmelden",
    "These cameras are already being monitored": "Diese Kameras werden bereits überwacht",
    "Monitoring 1 camera": "1 Kamera wird überwacht",
    "Monitoring %d cameras": "%d Kameras werden überwacht",
    "No longer monitoring %@": "%@ wird nicht mehr überwacht",
    "No address": "Keine Adresse",
    "The factory state cannot be determined": "Der Werkszustand lässt sich nicht feststellen",
    "This firmware cannot switch IPv6": "Diese Firmware kann IPv6 nicht umschalten",
    "LED control: %@": "LED-Steuerung: %@",
    "No address, host name, URL or range given": "Keine Adresse, kein Hostname, keine URL und kein Bereich angegeben",
    "More than %d addresses – please narrow the range": "Mehr als %d Adressen – bitte den Bereich eingrenzen",
    "Invalid address, host name, URL or range “%@”": "Ungültige Adresse, Hostname, URL oder Bereich „%@“",
    "Invalid IP address “%@” (not a camera address)": "Ungültige IP-Adresse „%@“ (keine Kameraadresse)",
    "Link-local IPv6 address “%@” needs an interface, e.g. %@%%en0": "Link-lokale IPv6-Adresse „%@“ braucht eine Schnittstelle, z. B. %@%%en0",
    "Invalid URL “%@”": "Ungültige URL „%@“",
    "URL “%@” contains user name/password – use the login dialog instead": "URL „%@“ enthält Benutzername/Passwort – bitte stattdessen den Anmeldedialog verwenden",
    "Only http:// and https:// URLs are supported, not “%@”": "Nur http://- und https://-URLs werden unterstützt, nicht „%@“",
    "URL “%@” has no host": "URL „%@“ hat keinen Host",
    "Invalid port in “%@”": "Ungültiger Port in „%@“",
    "Invalid host “%@” in URL": "Ungültiger Host „%@“ in der URL",
    "Invalid address range “%@”": "Ungültiger Adressbereich „%@“",
    "Invalid address range “%@”: host bits set (did you mean %@?)": "Ungültiger Adressbereich „%@“: Host-Bits gesetzt (gemeint war wohl %@?)",
    "Invalid address range “%@” (only the last octet may be “*”)": "Ungültiger Adressbereich „%@“ (nur das letzte Oktett darf „*“ sein)",
    "Invalid last octet “%@”": "Ungültiges letztes Oktett „%@“",
    "Range “%@” ends before it starts": "Bereich „%@“ endet vor seinem Anfang",
    "Invalid range end “%@”": "Ungültiges Bereichsende „%@“",
    "Range “%@” mixes IPv4 and IPv6": "Bereich „%@“ mischt IPv4 und IPv6",
    "Invalid address range": "Ungültiger Adressbereich",
    "Ping not possible (%@) – reachability via HTTP only": "Ping nicht möglich (%@) – Erreichbarkeit nur über HTTP",
    "Restart triggered": "Neustart ausgelöst",
    "%@ is being reset and restarts (about 1–2 minutes)": "%@ wird zurückgesetzt und startet neu (etwa 1–2 Minuten)",
    "%@ is being reset – search again afterwards, the IP address changes": "%@ wird zurückgesetzt – danach neu suchen, die IP-Adresse ändert sich",
    "%@ flashes its status LED for %d s": "%@ lässt die Status-LED %d s lang blinken",
    "A user already exists on this device – please log in": "Auf diesem Gerät gibt es bereits einen Benutzer – bitte anmelden",
    "power line frequency/mounting position/IPv6 not set: %@": "Netzfrequenz/Montageposition/IPv6 nicht gesetzt: %@",
    "Password for %@ changed": "Passwort für %@ geändert",
    "%@: this firmware stops the LED by itself": "%@: diese Firmware beendet das Blinken selbst",
    "Web interface via %@ (interface %@), forwarded locally": "Weboberfläche über %@ (Schnittstelle %@), lokal weitergeleitet",
    "Forwarding not possible: %@": "Weiterleitung nicht möglich: %@",
    "IPv6 enabled": "IPv6 aktiviert",
    "IPv6 disabled": "IPv6 deaktiviert",
    "no reply": "keine Antwort",
    "Different subnet": "Anderes Subnetz",
    "Hostname not resolved": "Hostname nicht aufgelöst",
    "No VAPIX response": "Keine VAPIX-Antwort",
    "Ceiling": "Decke",
    "Wall": "Wand",
    "Desk": "Tisch",
    "Unknown mounting position “%@” (ceiling, wall, desk, none)": "Unbekannte Montageposition „%@“ (ceiling, wall, desk, none)",
    "Invalid power line frequency %d Hz (50 or 60)": "Ungültige Netzfrequenz %d Hz (50 oder 60)",
    "power line frequency %d Hz": "Netzfrequenz %d Hz",
    "mounting position %@": "Montageposition %@",
    "Power line frequency": "Netzfrequenz",
    "Mounting position": "Montageposition",
    "no route": "keine Route",
    "remote": "entfernt",
    "local": "lokal",
    "Note: %@ is in %@, but this Mac has no address in that subnet.": "Hinweis: %@ liegt in %@, dieser Mac hat aber keine Adresse in diesem Subnetz.",
    "To reach it temporarily:": "So ist es vorübergehend erreichbar:",
    "IPv4 address": "IPv4-Adresse",
    "IPv6 address": "IPv6-Adresse",
    "Interface": "Schnittstelle",
    "Route": "Route",
    "Ping": "Ping",
    "Ping via": "Ping über",
    "Copy IPv4 Address": "IPv4-Adresse kopieren",
    "Copy IPv6 Address": "IPv6-Adresse kopieren",
    "Remove from List": "Aus der Liste entfernen",
    "Remove Manual Entry %@": "Manuellen Eintrag %@ entfernen",
    "Firmware …": "Firmware …",
    "Configure Multiple …": "Mehrere konfigurieren …",
    "No IPv6 address known": "Keine IPv6-Adresse bekannt",
    "Context menu: open the web interface via IPv6": "Kontextmenü: Weboberfläche über IPv6 öffnen",
    "All IPv6 addresses:": "Alle IPv6-Adressen:",
    "not reachable – different subnet": "nicht erreichbar – anderes Subnetz",
    "via router": "über Router",
    "local network": "lokales Netz",
    "Last ping: %@ (every 2 s)": "Letzter Ping: %@ (alle 2 s)",
    "No reply": "Keine Antwort",
    "No reply from %@": "Keine Antwort von %@",
    "via %@": "über %@",
    "Unencrypted – explicitly selected in the manual URL": "Unverschlüsselt – in der manuellen URL ausdrücklich gewählt",
    "The camera is on this network, but its address is in a subnet this Mac has no address in.": "Die Kamera ist in diesem Netz, ihre Adresse liegt aber in einem Subnetz, in dem dieser Mac keine Adresse hat.",
    "Click for a command that makes it reachable.": "Klicken für einen Befehl, der sie erreichbar macht.",
    "The host name could not be resolved. Check DNS or enter an IP address.": "Der Hostname ließ sich nicht auflösen. DNS prüfen oder eine IP-Adresse eingeben.",
    "The device answers, but not with the Axis VAPIX API.": "Das Gerät antwortet, aber nicht mit der Axis-VAPIX-API.",
    "Export Device List": "Geräteliste exportieren",
    "Device list saved: %@": "Geräteliste gespeichert: %@",
    "Export failed: %@": "Export fehlgeschlagen: %@",
    "About IP Tool for AXIS": "Über IP Tool for AXIS",
    "Check for Updates Now": "Jetzt nach Updates suchen",
    "Search Again": "Erneut suchen",
    "Manual Cameras …": "Manuelle Kameras …",
    "Export Device List …": "Geräteliste exportieren …",
    "Forget Stored Credentials": "Gespeicherte Zugangsdaten vergessen",
    "Device": "Gerät",
    "Live View": "Live-Ansicht",
    "Open Website": "Webseite öffnen",
    "Open Website via IPv6": "Webseite über IPv6 öffnen",
    "Live View …": "Live-Ansicht …",
    "Identify": "Identifizieren",
    "Restart …": "Neu starten …",
    "Reset to Factory Defaults …": "Auf Werkseinstellungen zurücksetzen …",
    "Change Password …": "Passwort ändern …",
    "Check axis.com for firmware updates": "Auf axis.com nach Firmware-Updates suchen",
    "Check GitHub for app updates": "Auf GitHub nach App-Updates suchen",
    "Both checks only send the model or the app version. Nothing is installed automatically.": "Beide Prüfungen senden nur das Modell bzw. die App-Version. Es wird nichts automatisch installiert.",
    "Live view": "Live-Ansicht",
    "Manual Cameras": "Manuelle Kameras",
    "Add": "Hinzufügen",
    "Adds cameras that discovery doesn't find – for example in another subnet, via host name or IPv6. Entries may be IP addresses, host names, complete http(s) URLs, CIDR prefixes (192.168.0.0/24), ranges (192.168.0.10-192.168.0.20, 192.168.0.10-20) or wildcards (192.168.0.*). Separate several entries with comma, semicolon and/or spaces. Ping, offline detection and the VAPIX queries run exactly like for discovered devices. For a link-local IPv6 address append the interface, e.g. fe80::1234%en0.": "Fügt Kameras hinzu, die die Suche nicht findet – etwa in einem anderen Subnetz, per Hostname oder IPv6. Einträge können IP-Adressen, Hostnamen, vollständige http(s)-URLs, CIDR-Präfixe (192.168.0.0/24), Bereiche (192.168.0.10-192.168.0.20, 192.168.0.10-20) oder Platzhalter (192.168.0.*) sein. Mehrere Einträge mit Komma, Strichpunkt und/oder Leerzeichen trennen. Ping, Offline-Erkennung und VAPIX-Abfragen laufen genau wie bei gefundenen Geräten. Bei einer link-lokalen IPv6-Adresse die Schnittstelle anhängen, z. B. fe80::1234%en0.",
    "Addresses, host names, URLs or ranges": "Adressen, Hostnamen, URLs oder Bereiche",
    "Monitored entries": "Überwachte Einträge",
    "Stop monitoring this entry": "Diesen Eintrag nicht mehr überwachen",
    "Right-click a manually added camera in the list to stop monitoring it.": "Rechtsklick auf eine manuell hinzugefügte Kamera in der Liste beendet ihre Überwachung.",
    "Camera in a different subnet": "Kamera in einem anderen Subnetz",
    "%@ was found on the local network, but its address %@ is in %@ – this Mac has no address in that subnet, so the camera cannot be reached.": "%@ wurde im lokalen Netz gefunden, ihre Adresse %@ liegt aber in %@ – dieser Mac hat in diesem Subnetz keine Adresse, daher ist die Kamera nicht erreichbar.",
    "A temporary secondary address makes it reachable:": "Eine vorübergehende zweite Adresse macht sie erreichbar:",
    "Temporary: the address disappears on disconnect or restart. The list updates within a few seconds afterwards.": "Vorübergehend: Die Adresse verschwindet beim Trennen oder Neustart. Die Liste aktualisiert sich danach innerhalb weniger Sekunden.",
    "Undo: %@": "Rückgängig: %@",
    "Permanent alternative: add %@ in System Settings › Network › (interface) › Details › TCP/IP, or use a second network service for the interface.": "Dauerhafte Alternative: %@ in Systemeinstellungen › Netzwerk › (Schnittstelle) › Details › TCP/IP eintragen oder einen zweiten Netzwerkdienst für die Schnittstelle anlegen.",
    "Copy Command": "Befehl kopieren",
    "Command copied – paste it into Terminal": "Befehl kopiert – im Terminal einfügen",
    "Camera not reachable": "Kamera nicht erreichbar",
    "%@ was found on the local network, but it cannot be reached. Check whether the camera is in a different subnet than this Mac and add an address for that subnet in the network settings.": "%@ wurde im lokalen Netz gefunden, ist aber nicht erreichbar. Prüfen, ob die Kamera in einem anderen Subnetz als dieser Mac liegt, und in den Netzwerkeinstellungen eine Adresse für dieses Subnetz hinzufügen.",
    "Restart device?": "Gerät neu starten?",
    "%@ (%@) will be restarted. The device is unavailable for about a minute.": "%@ (%@) wird neu gestartet. Das Gerät ist etwa eine Minute nicht erreichbar.",
    "Reset to factory defaults?": "Auf Werkseinstellungen zurücksetzen?",
    "%@ (%@): all settings, users and passwords will be deleted. The device restarts and must then be set up again with an initial password.": "%@ (%@): Alle Einstellungen, Benutzer und Passwörter werden gelöscht. Das Gerät startet neu und muss dann mit einem Erstpasswort neu eingerichtet werden.",
    "Keep network settings (IP address)": "Netzwerkeinstellungen (IP-Adresse) beibehalten",
    "The device stays reachable at %@.": "Das Gerät bleibt unter %@ erreichbar.",
    "The device then obtains an address via DHCP; without a DHCP server it uses 192.168.0.90.": "Das Gerät bezieht dann eine Adresse per DHCP; ohne DHCP-Server verwendet es 192.168.0.90.",
    "Restart": "Neu starten",
    "Reset": "Zurücksetzen",
    "Version %@": "Version %@",
    "Finds Axis network cameras and does their basic configuration – modelled on AXIS IP Utility.": "Findet Axis-Netzwerkkameras und übernimmt ihre Grundkonfiguration – nach dem Vorbild von AXIS IP Utility.",
    "Not an official product of Axis Communications AB. AXIS is a trademark of Axis AB.": "Kein offizielles Produkt von Axis Communications AB. AXIS ist eine Marke von Axis AB.",
    "European Union Public Licence 1.2 (EUPL-1.2)": "Europäische Union Public Licence 1.2 (EUPL-1.2)",
    "Searching for Axis devices …": "Suche nach Axis-Geräten …",
    "Devices on the local network are found via Bonjour/mDNS and SSDP. Cameras in other networks can be added manually.": "Geräte im lokalen Netz werden per Bonjour/mDNS und SSDP gefunden. Kameras in anderen Netzen lassen sich manuell hinzufügen.",
    "Add Cameras Manually …": "Kameras manuell hinzufügen …",
    "No devices match the filter": "Keine Geräte passen zum Filter",
    "Change the search text or clear the filter to see all devices.": "Suchtext ändern oder Filter leeren, um alle Geräte zu sehen.",
    "Clear Filter": "Filter leeren",
    "Filter by model, serial number, host name, IP …": "Nach Modell, Seriennummer, Hostname, IP filtern …",
    "1 device – filter …": "1 Gerät – filtern …",
    "%d of %d devices – filter …": "%d von %d Geräten – filtern …",
    "%d devices – filter …": "%d Geräte – filtern …",
    "Search again (⌘R)": "Erneut suchen (⌘R)",
    "Add Cameras": "Kameras hinzufügen",
    "Add cameras manually": "Kameras manuell hinzufügen",
    "Network": "Netzwerk",
    "Date & Time": "Datum & Uhrzeit",
    "Compare with axis.com and update the firmware": "Mit axis.com vergleichen und die Firmware aktualisieren",
    "Configure Multiple": "Mehrere konfigurieren",
    "Configure several devices at once (select at least two)": "Mehrere Geräte auf einmal konfigurieren (mindestens zwei auswählen)",
    "Update Available": "Update verfügbar",
    "Version %@ of IP Tool for AXIS is available": "Version %@ von IP Tool for AXIS ist verfügbar",
    "Log in required – click to log in": "Anmeldung erforderlich – klicken zum Anmelden",
    "Opens the web interface – log in there if required": "Öffnet die Weboberfläche – dort bei Bedarf anmelden",
    "Tries anonymous access; asks for a login only if the camera requires it": "Versucht anonymen Zugriff; fragt nur nach einer Anmeldung, wenn die Kamera sie verlangt",
    "Flashes the status LED for %d s (some models also play a sound)": "Lässt die Status-LED %d s lang blinken (manche Modelle spielen auch einen Ton)",
    "Change the password of a user": "Passwort eines Benutzers ändern",
    "Create the first administrator (factory state)": "Ersten Administrator anlegen (Werkszustand)",
    "Monitoring": "Überwachung läuft",
    "Devices are monitored continuously: ping every %d s, query every %d s. Offline after %d s without a reply (%d s if the device never answers pings).": "Geräte werden laufend überwacht: Ping alle %d s, Abfrage alle %d s. Offline nach %d s ohne Antwort (%d s, wenn das Gerät nie auf Ping antwortet).",
    "Last reply: %@": "Letzte Antwort: %@",
    "%d selected": "%d ausgewählt",
    "Set Password – %@": "Passwort setzen – %@",
    "Commissioning": "Inbetriebnahme",
    "don't change": "nicht ändern",
    "Prevents flicker under artificial light": "Verhindert Flimmern bei Kunstlicht",
    "Enable IPv6": "IPv6 aktivieren",
    "Reach the camera via IPv6 (recommended)": "Kamera über IPv6 erreichen (empfohlen)",
    "Change Password – %@": "Passwort ändern – %@",
    "Change": "Ändern",
    "Changes the password of an existing user. Administrator rights are required.": "Ändert das Passwort eines bestehenden Benutzers. Dafür sind Administratorrechte nötig.",
    "New password": "Neues Passwort",
    "This firmware doesn't offer the setting": "Diese Firmware bietet die Einstellung nicht an",
    "Lets clients reach the camera via IPv6 (recommended)": "Clients erreichen die Kamera über IPv6 (empfohlen)",
    "“%@” is not implemented yet": "„%@“ ist noch nicht umgesetzt",
    "-json and -csv exclude each other": "-json und -csv schließen einander aus",
    "Power line frequency: %d Hz": "Netzfrequenz: %d Hz",
    "enabled": "aktiviert",
    "disabled": "deaktiviert",
    "Mounting position: %@": "Montageposition: %@",
    "%@: not supported by the device": "%@: vom Gerät nicht unterstützt",
    "power line frequency/mounting position: %@": "Netzfrequenz/Montageposition: %@",
    "Invalid duration “%@”": "Ungültige Dauer „%@“",
    "This firmware cannot stop early – the LED stops by itself": "Diese Firmware kann nicht vorzeitig stoppen – die LED hört von selbst auf",
    "Stopped.": "Gestoppt.",
    "%@ signals for %d s (status LED, on some models a sound).": "%@ signalisiert %d s lang (Status-LED, bei manchen Modellen ein Ton).",
    "Restart triggered.": "Neustart ausgelöst.",
    "All settings, users, passwords AND the IP settings": "Alle Einstellungen, Benutzer, Passwörter UND die IP-Einstellungen",
    "All settings, users and passwords (IP settings are kept)": "Alle Einstellungen, Benutzer und Passwörter (IP-Einstellungen bleiben)",
    "%@ on %@ will be deleted. Continue? [y/N] ": "%@ auf %@ werden gelöscht. Fortfahren? [j/N] ",
    "Cancelled": "Abgebrochen",
    "Loading factory defaults, the device restarts (about 1–2 minutes).": "Werkseinstellungen werden geladen, das Gerät startet neu (etwa 1–2 Minuten).",
    "-freq: 50, 60 or 0 (don't change)": "-freq: 50, 60 oder 0 (nicht ändern)",
    "Stream frame too large": "Einzelbild im Stream zu groß",
    "Unexpected stream format “%@”": "Unerwartetes Stream-Format „%@“",
    "Stream ended": "Stream beendet",
    "The device reports no zoom position": "Das Gerät meldet keine Zoomposition",
    "The device reports no focus position": "Das Gerät meldet keine Fokusposition",
    "%@: %@ – disable “Allow anonymous viewers” on the device": "%@: %@ – am Gerät „Anonyme Betrachter zulassen“ deaktivieren",
    "Lens busy or camera temperature out of range – try again later": "Objektiv beschäftigt oder Kameratemperatur außerhalb des Bereichs – später erneut versuchen",
    "opticssetup.cgi: %@ rejected": "opticssetup.cgi: %@ abgelehnt",
    "Optics “%@” not found": "Objektiv „%@“ nicht gefunden",
    "Connecting …": "Verbinde …",
    "Paused": "Angehalten",
    "Stream ended – reconnecting …": "Stream beendet – verbinde neu …",
    "Stream interrupted (%@) – reconnecting …": "Stream unterbrochen (%@) – verbinde neu …",
    "Image not readable": "Bild nicht lesbar",
    "%@ · %d fps · live": "%@ · %d fps · live",
    "%@ · still image as of %@": "%@ · Standbild von %@",
    "VAPIX via %@ (%@)": "VAPIX über %@ (%@)",
    "Calibrating …": "Kalibriere …",
    "Lens moving …": "Objektiv bewegt sich …",
    "Pause the live image": "Livebild anhalten",
    "Resume the live image": "Livebild fortsetzen",
    "Copy image": "Bild kopieren",
    "Save image …": "Bild sichern …",
    "Live View – %@": "Live-Ansicht – %@",
    "Click to center the image there, double-click to zoom in, ⌥-click to zoom out": "Klicken zentriert das Bild dort, Doppelklick zoomt hinein, ⌥-Klick zoomt heraus",
    "Pan / tilt": "Schwenken / Neigen",
    "Home position": "Grundstellung",
    "Click in the image to center it there, double-click to zoom in, ⌥-click to zoom out.": "Ins Bild klicken zentriert es dort, Doppelklick zoomt hinein, ⌥-Klick zoomt heraus.",
    "Speed": "Geschwindigkeit",
    "Zoom": "Zoom",
    "Zoom out a step": "Einen Schritt herauszoomen",
    "Zoom in a step": "Einen Schritt hineinzoomen",
    "Zoom out (hold)": "Herauszoomen (halten)",
    "Zoom in (hold)": "Hineinzoomen (halten)",
    "Focus": "Fokus",
    "Focus nearer": "Fokus näher",
    "Focus farther": "Fokus weiter",
    "Autofocus": "Autofokus",
    "Focus automatically on the image center": "Automatisch auf die Bildmitte fokussieren",
    "Focus nearer (hold)": "Fokus näher (halten)",
    "Focus farther (hold)": "Fokus weiter (halten)",
    "Presets": "Positionen",
    "Go to Preset": "Position anfahren",
    "Lens calibration": "Objektivkalibrierung",
    "Re-establishes the reference positions of the zoom and focus motors, e.g. after the lens was moved by hand or the image stays out of focus. Takes about a minute.": "Stellt die Referenzpositionen der Zoom- und Fokusmotoren neu her, z. B. nachdem das Objektiv von Hand verstellt wurde oder das Bild dauerhaft unscharf bleibt. Dauert etwa eine Minute.",
    "Calibrate Lens …": "Objektiv kalibrieren …",
    "Calibrate lens?": "Objektiv kalibrieren?",
    "Calibrate": "Kalibrieren",
    "The zoom and focus motors move to their end positions; the image is blurred meanwhile. Afterwards the focus may need to be set again.": "Zoom- und Fokusmotor fahren in ihre Endlagen; das Bild ist währenddessen unscharf. Danach muss der Fokus eventuell neu eingestellt werden.",
    "Hold to move": "Gedrückt halten zum Bewegen",
    "-step: 1…9999": "-step: 1…9999",
    "-zoom: in or out": "-zoom: in oder out",
    "No motorized lens found": "Kein motorisiertes Objektiv gefunden",
    "%@: lens still moving after 2 minutes": "%@: Objektiv bewegt sich nach 2 Minuten immer noch",
    "Autofocus …": "Autofokus …",
]
