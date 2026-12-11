# 0010 – Detect new releases of the app and inform the user

- Status: accepted
- Date: 2026-12-11

## Context

The app is installed by hand; nothing tells users about new releases. The standard asks for a
check that informs but never installs.

## Decision

At most once every 24 hours `https://api.github.com/repos/reschcloud/ip-tool-for-axis-macos/releases/latest`
is asked (timeout 5 s, silent when offline). Only standard headers and
`User-Agent: ip-tool-for-axis/<version>` are sent. Development builds (not `X.Y.Z`) don't check.
A newer release shows “Update Available” in the toolbar; the dialog links the release notes and
can be dismissed per version. Settings: “Check GitHub for app updates”; menu “Check for Updates
Now”. Nothing is installed automatically.

## Consequences

- The release workflow must publish the GitHub release only after the assets exist.

## Alternatives considered

- **Sparkle** – a third-party dependency and self-updating, both against the project rules.
