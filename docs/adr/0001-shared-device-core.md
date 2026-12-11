# 0001 – One shared, UI-independent device core

- Status: accepted
- Date: 2026-12-11

## Context

The project ships a SwiftUI app and a CLI. Discovery, VAPIX, the device model, monitoring,
batch planning and firmware handling must behave identically in both. SwiftUI and Swift
Testing macros need Xcode; the CLI should build with the Command Line Tools.

## Decision

All device-specific logic lives in the library target `AxisCore`, without SwiftUI or AppKit.
`IPToolForAxis` (app) and `IPToolForAxisCLI` (`ip-tool-for-axis-cli`) are thin layers over it.
The window model (`DeviceList`, `@MainActor @Observable`) also lives in `AxisCore` so that the
login flow and the actions are tested without a UI.

## Consequences

- New device features are implemented and tested once in `AxisCore`.
- Views only render state and call model methods; anything worth testing moves into the core.

## Alternatives considered

- **Logic in the views** – not testable, duplicated between app and CLI.
