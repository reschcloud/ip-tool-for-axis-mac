# 0004 – VAPIX compatibility fallbacks, factory state and credentials

- Status: accepted
- Date: 2026-12-11

## Context

Axis firmware generations differ in their APIs, authentication and factory-state responses.
Device-info endpoints sometimes answer anonymously even with wrong credentials. URLSession's
digest support does not cover SHA-256 reliably.

## Decision

- Own digest implementation (MD5, SHA-256, `-sess`, qop=auth), basic only when asked for.
- Verify credentials only with `checkLogin` (`pwdgrp.cgi?action=get`, admin required).
- Prefer JSON APIs with fallbacks to `param.cgi`, `date.cgi`, `opticssetup.cgi`. Always send
  `"context"` in JSON requests.
- Factory state from `systemready.cgi`; the old heuristic's 401 means `.setupUnknown`.
  Distinguish `.noUser` from `.auth`.
- Create the first administrator in factory state; change a password only after login.
- Credentials stay in memory only – no keychain, nothing in UserDefaults (the original macOS
  specification planned an optional keychain; dropped to match Linux and keep one behaviour).
  The My Axis session cookie is stored with mode 0600. Passwords are never logged.

## Consequences

- One client handles old and new firmware without version checks in callers.
- Users log in again after every start of the app.

## Alternatives considered

- **Keychain** – convenient, but another storage place to explain and secure; may come back
  as a separate decision.
