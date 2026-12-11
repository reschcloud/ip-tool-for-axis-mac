# Backlog

Open points and ideas. Done items are removed (the release notes record them); decisions
go into an ADR.

## Next

- [ ] Test everything against real cameras (P3225-VE Mk II 9.80, Q2101-TE 11.11, I8116-E 12.11):
      discovery incl. SSDP through the macOS firewall, monitoring/offline transitions, login,
      network/time, commissioning, identify, live view/PTZ/optics, batch, firmware update.
- [ ] Does the CLI need local network permission for the terminal app? Behaviour with and
      without it.
- [ ] My Axis sign-in with a real account (WKWebView, MFA, cookie lifetime).
- [ ] MJPEG part mode: check `expectedContentLength` per part on real cameras (frames are
      otherwise delivered when the next part starts).
- [ ] First release: tag, release workflow, `install.sh` end to end.

## Later

- [ ] Developer ID signing and notarization (ADR 0007), then a Homebrew cask.
- [ ] German translation of `batch -h` and `firmware -h` (CLI help texts of the subcommands).
- [ ] App icon (without Axis branding).

## Ideas, not decided

- Keychain for credentials (dropped for now, ADR 0004).
- Menu bar mode.
- ARP/ping IP assignment for cameras without a usable address (removed on Linux 2026-11-17).
