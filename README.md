# Axis IP Tool for macOS

Native macOS app and command line tool to find Axis network cameras and do their basic
setup – modelled on **AXIS IP Utility**, counterpart to the
[Linux version](https://github.com/reschcloud/axis-ip-tool-linux).
Not an official product of Axis Communications AB.

> **Status:** in development. See [SPEC.md](SPEC.md) for the planned features.

Languages: English, German (follows the system language or the per-app language setting).

## Security note

The cameras use self-signed certificates. Axis IP Tool prefers HTTPS but accepts these
certificates without verification and does not pin them: the connection is encrypted, but not
protected against an active attacker on the network.

## Building

Requirements: macOS 14 or later, Xcode (for the app; `axisctl` also builds with the Command Line
Tools).

```sh
make            # app + CLI to build/
make test
make run
sudo make install
```

## Layout

```
Sources/AxisCore     discovery, VAPIX client, data model, localization (no UI)
Sources/AxisIPTool   SwiftUI app
Sources/axisctl      CLI
Tests/AxisCoreTests  tests (Swift Testing)
Resources/           Info.plist, localized system dialog texts
```

## License

Copyright © 2026 Michael Resch

This program is free software: you can redistribute it and/or modify it under the terms of the
[GNU General Public License](LICENSE) as published by the Free Software Foundation, either
version 3 of the License, or (at your option) any later version. It is distributed without any
warranty.
