# IP Tool for AXIS (macOS)

Native macOS app and command line tool for finding Axis network cameras, monitoring them and
doing their basic configuration – modelled on the **AXIS IP Utility**, counterpart of
[IP Tool for AXIS (Linux)](https://github.com/reschcloud/ip-tool-for-axis-linux).
Not an official product of Axis Communications AB.

## Quickstart

You need macOS 14 (Sonoma) or later, Apple silicon or Intel.

1. Download **`IP-Tool-for-AXIS.dmg`** from the
   [latest release](https://github.com/reschcloud/ip-tool-for-axis-mac/releases/latest).
2. Open it and drag **IP Tool for AXIS** into the Applications folder.
3. Start the app. It is not notarized yet, so macOS blocks the first start: open
   System Settings › Privacy & Security and click **Open Anyway** next to “IP Tool for AXIS”.
4. macOS asks for access to the local network – allow it, otherwise no cameras are found.

**Update:** download the new disk image and replace the app; your settings stay (details:
[Update](#update)).

**Uninstall:** move the app to the Trash; your settings stay unless you delete them (details:
[Uninstall](#uninstall)).

### Other installation methods

**Install script** – installs the app *and* the command line tool `ip-tool-for-axis-cli`
(into `/usr/local/bin`, it asks for your password if needed). The app installed this way starts
without the “Open Anyway” step:

```sh
curl -fsSL https://github.com/reschcloud/ip-tool-for-axis-mac/releases/latest/download/install.sh | sh
```

Run the same command again to update. To remove the app and the command line tool:

```sh
curl -fsSL https://github.com/reschcloud/ip-tool-for-axis-mac/releases/latest/download/install.sh | sh -s -- --uninstall
```

**From source** (needs Xcode):

```sh
make            # app + CLI into build/
sudo make install
```

## Features

- Finds cameras via Bonjour/mDNS and SSDP and monitors them continuously: ping every 2 s, VAPIX
  query every 10 s, offline detection, IPv4 and IPv6 addresses, interface, route.
- Cameras that discovery doesn't find can be added manually: addresses, host names, URLs,
  CIDR prefixes, ranges (`192.168.0.10-20`) and wildcards (`192.168.0.*`).
- Status per device: factory state, logged in, wrong password, different subnet (with the
  command that makes the camera reachable), no HTTPS, …
- Initial password with commissioning (power line frequency, mounting position, IPv6), change
  password, network (IPv4, host name, DNS, IPv6), date & time and NTP, identify (status LED),
  restart, factory defaults.
- Live view (MJPEG) with pan/tilt/zoom, focus, autofocus, presets and lens calibration.
- Configure several cameras at once: consecutive addresses, host name patterns, CSV plan, log.
- Firmware: compares with axis.com, downloads with your My Axis account (checksum verified),
  updates one or several cameras.
- Export the device list as CSV or JSON.
- English and German (follows the system language or the per-app language setting).

## Command line

```sh
ip-tool-for-axis-cli list -t 5s                 # discover devices
ip-tool-for-axis-cli list -ip 10.0.20.0/24 -csv # also monitor a range, CSV output
ip-tool-for-axis-cli info 192.168.0.90
ip-tool-for-axis-cli init 192.168.0.90 -u root -freq 50 -mount ceiling
ip-tool-for-axis-cli net 192.168.0.90 -ip 10.0.0.20/24 -gw 10.0.0.1 -hostname cam-01
ip-tool-for-axis-cli batch -init -ip 10.0.0.20/24 -hostname cam-## ACCC8E000001 ACCC8E000002
ip-tool-for-axis-cli firmware 10.0.0.20 10.0.0.21 -version track
ip-tool-for-axis-cli help
```

Passwords come from `$AXIS_PASSWORD` or are asked for. `--https-only` (or `AXIS_HTTPS_ONLY=1`)
forbids the fallback to HTTP. Firmware downloads need a My Axis sign-in: sign in once in the app
(Firmware › Sign In) or set `$AXIS_MYAXIS_SESSION`.

## Update

Download the new `IP-Tool-for-AXIS.dmg` and drag the app into the Applications folder again,
replacing the old one – or, if you used the install script, run it again. Settings and manually
added cameras stay. The app checks GitHub once a day and shows
**Update Available** in the toolbar; it never updates itself. You can switch the check off in
the settings. The installed version is in “About IP Tool for AXIS” or
`ip-tool-for-axis-cli version`; the changes of every version are on the
[release page](https://github.com/reschcloud/ip-tool-for-axis-mac/releases).

## Uninstall

Move **IP Tool for AXIS** from the Applications folder to the Trash. If you installed with the
script, `install.sh --uninstall` (see [Other installation methods](#other-installation-methods))
removes the app and the command line tool; `sudo make uninstall` does the same for a build from
source. Your data stays where it is; delete it by hand if you no longer need it:

- settings and manually added cameras: `~/Library/Preferences/io.github.reschcloud.iptoolforaxis.plist`
- My Axis session: `~/Library/Application Support/ip-tool-for-axis/`
- downloaded firmware: `~/Library/Caches/ip-tool-for-axis/`

Passwords are never stored.

## Security note

Axis cameras ship with self-signed certificates, so the app prefers HTTPS but accepts any
certificate without verification and does not pin it: the connection is encrypted, but not
protected against an active attacker on the network. This also applies to cameras with a
certificate from a public or company CA.

The lock in the Connection column only shows the certificate: green if it is trusted by this
Mac and valid for the camera's host name, grey otherwise (e.g. self-signed), red for
unencrypted HTTP. A green lock does not mean that the app's own connections are verified.

“Use HTTPS only” in the settings forbids unencrypted HTTP. Before a password would be sent over
HTTP, the dialog warns.

## Privacy

Camera traffic stays on your network. Two optional checks talk to the internet and can be
switched off in the settings: the firmware comparison with axis.com (sends nothing but the
request for the public firmware listings) and the daily update check on GitHub (sends only the
app version in the User-Agent).

## Development

Requirements: Xcode (for the app and the tests; the CLI also builds with the Command Line
Tools).

```sh
make test
make run
make dist        # DMG, CLI zip and install.sh into dist/
```

Instructions for contributors and coding agents: [AGENTS.md](AGENTS.md). Decisions and their
reasons: [docs/adr/](docs/adr/README.md). Open points: [docs/backlog.md](docs/backlog.md).

```
Sources/AxisCore          discovery, monitoring, VAPIX, model, batch, firmware (no UI)
Sources/IPToolForAxis     SwiftUI app
Sources/IPToolForAxisCLI  ip-tool-for-axis-cli
Tests/AxisCoreTests       tests (Swift Testing) with a fake camera
Resources/                Info.plist, localized system dialog texts
packaging/install.sh      installer for releases
```

## License

Copyright © 2026 Michael Resch

Licensed under the [European Union Public Licence 1.2](LICENSE) (EUPL-1.2). Versions before the
rename to “IP Tool for AXIS” were published under GPL-3.0-or-later.
AXIS is a trademark of Axis AB; this project is not affiliated with Axis Communications AB.
