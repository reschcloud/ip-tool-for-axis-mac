# Architecture decision records

Decisions behind IP Tool for AXIS (macOS) with their reasons. Format and rules:
[template.md](template.md) and [AGENTS.md](../../AGENTS.md) ("Architecture decisions"). Follows the
reschcloud project standard 1.0, section 5. Accepted ADRs are not rewritten; a changed decision
gets a new ADR that supersedes the old one. The Linux version has its own ADRs; ADR 0014 lists
where this app deviates.

| ADR | Decision | Status |
|---|---|---|
| [0001](0001-shared-device-core.md) | One shared, UI-independent device core | accepted |
| [0002](0002-discovery-and-monitoring.md) | Dual-track discovery, continuous monitoring and the registry | accepted |
| [0003](0003-swiftui-model-and-login-gating.md) | Observable window model, live updates and login gating | accepted |
| [0004](0004-vapix-compatibility-and-auth.md) | VAPIX compatibility fallbacks, factory state and credentials | accepted |
| [0005](0005-https-ipv6-forwarding.md) | HTTPS policy, IPv6/link-local handling and browser forwarding | accepted |
| [0006](0006-manual-devices-and-input.md) | Manual devices, host names/URLs/ranges and their monitoring | accepted |
| [0007](0007-packaging-and-release.md) | DMG, install script, version from the Git tag | accepted |
| [0008](0008-language-branding-license.md) | English with German translation, unofficial-Axis branding, EUPL-1.2 | accepted |
| [0009](0009-foreign-subnet-hint.md) | Cameras in a foreign subnet – hint instead of automatic address configuration | accepted |
| [0010](0010-app-update-check.md) | Detect new releases of the app and inform the user | accepted |
| [0011](0011-ipv6-first-vapix.md) | IPv6-first VAPIX connections | accepted |
| [0012](0012-design-principles.md) | Follow the macOS Human Interface Guidelines and the shared design principles | accepted |
| [0013](0013-record-architecture-decisions.md) | Record architecture decisions as ADRs | accepted |
| [0014](0014-linux-as-reference.md) | The Linux version is the functional reference; deviations are recorded | accepted |
| [0015](0015-certificate-check-for-display.md) | Check the HTTPS certificate against the host name, for display only | accepted |
