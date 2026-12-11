# 0008 – English with German translation, unofficial-Axis branding, EUPL-1.2

- Status: accepted
- Date: 2026-12-11

## Context

The project was “Axis IP Tool” under GPL-3.0. The Linux version was renamed to “IP Tool for
AXIS” (trademark: the name must not suggest an Axis product) and relicensed under EUPL-1.2
(Linux ADR 0008/0009). Michael Resch is the only copyright holder.

## Decision

- Name “IP Tool for AXIS”, bundle ID `io.github.reschcloud.iptoolforaxis`, CLI
  `ip-tool-for-axis-cli` (was `axisctl`). The app states that it is not an Axis product and
  ships no Axis logos.
- License EUPL-1.2 from this version on, SPDX headers in every source file, `REUSE.toml` for the
  rest.
- Artifacts in English. The UI is English with a German translation (`tr()`, table in code,
  shared with the CLI) – a deliberate deviation from Linux, which is English only (Linux ADR
  0013 plans German). Exported and scripted values (CSV/JSON status) stay English.

## Consequences

- Settings of earlier builds (old bundle ID) are not taken over – there was no release yet.
- README, Info.plist, About dialog and SPDX headers change together with a future license change.

## Alternatives considered

- **Keeping the old name** – inconsistent with Linux and closer to an Axis product name.
