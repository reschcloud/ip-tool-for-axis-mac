# 0003 – Observable window model, live updates and login gating

- Status: accepted
- Date: 2026-12-11

## Context

SwiftUI re-renders from observable state; network work must not block the main actor and
results of an older search must not leak into a new one. Users need a clear way to log in before
privileged actions.

## Decision

- `DeviceList` is `@MainActor @Observable`; network work runs in tasks/actors and results are
  applied on the main actor. A discovery generation counter drops results of older searches.
- The table identifies rows by device key; selection follows re-keying, so routine updates
  (pings every 2 s) keep selection and filter.
- Login gating like Linux: when a user exists but no valid login is known, actions show a lock
  and open the login first; afterwards the original action continues (`open(_:_:)`,
  `withLogin`). Website and live view are exempt; live view tries anonymous access first.
- Known credentials are re-checked silently every 10 s; the status spinner only shows on the
  first check or user actions.

## Consequences

- The model is fully testable without a UI; tests drive the login flow against the fake camera.
- Destructive actions still ask for confirmation after the login.

## Alternatives considered

- **State in the views** – untestable and lost when views are rebuilt.
