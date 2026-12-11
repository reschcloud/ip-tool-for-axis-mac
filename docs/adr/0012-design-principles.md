# 0012 – Follow the macOS Human Interface Guidelines and the shared design principles

- Status: accepted
- Date: 2026-12-11

## Context

The reschcloud apps should feel like one family, but this is a native macOS app.

## Decision

- Layout, controls, colors and icons come from SwiftUI/AppKit and SF Symbols; light/dark follows
  the system. Status colors are system colors.
- The Linux action bar becomes toolbar buttons plus a “Device” menu with keyboard shortcuts
  and a context menu; settings live in the Settings window (⌘,), the version in “About”, the
  update hint in the toolbar.
- Same columns and status texts as Linux. Double click opens the network settings (as on Linux).

## Consequences

- New UI uses standard SwiftUI controls; custom colors need a reason.

## Alternatives considered

- **Copying the GNOME layout** – would feel foreign on macOS.
