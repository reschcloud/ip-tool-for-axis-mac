# 0007 – DMG, install script, version from the Git tag

- Status: accepted
- Date: 2026-12-11

## Context

The app is distributed outside the App Store. There is no Developer ID yet, so it can only be
signed ad hoc; Gatekeeper blocks ad-hoc signed apps that carry a quarantine attribute (browser
downloads). The CLI is a single binary without a bundle.

## Decision

- The version comes from the Git tag (`scripts/version.sh`); the Makefile writes it into the
  app's Info.plist and embeds an Info.plist into the CLI (`__TEXT,__info_plist`), from which
  `AppVersion` reads it. No version constant in the source.
- `make dist` builds `IP-Tool-for-AXIS.dmg`, `ip-tool-for-axis-cli.zip`, `install.sh` and
  `SHA256SUMS` (fixed names). The release workflow publishes them on a tag; the GitHub release
  is created last (the update check trusts `releases/latest`).
- `packaging/install.sh` installs/updates from `releases/latest` (curl sets no quarantine
  attribute) and uninstalls with `--uninstall`, keeping user data.
- Signing stays ad hoc until a Developer ID exists; then `SIGN_ID` and notarization are added.

## Consequences

- Users install with one command; a DMG downloaded in a browser needs “Open anyway” in the
  Privacy & Security settings until the app is notarized.

## Alternatives considered

- **Homebrew cask** – possible later; needs a tap and the same signing question.
