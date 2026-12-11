# 0013 – Record architecture decisions as ADRs

- Status: accepted
- Date: 2026-12-11

## Context

Reasons behind fallbacks, the thread model, HTTPS policy and packaging were only in commit
messages, `CLAUDE.md` and the original specification (`docs/spec-2026-11.md`).

## Decision

Decisions with real alternatives or a non-obvious reason are recorded as ADRs in
`docs/adr/NNNN-kebab-title.md` (template, index in `README.md`). Status: proposed, accepted,
superseded by NNNN, deprecated. Accepted ADRs are not rewritten. The original specification is
kept as historical document; where it differs from an ADR, the ADR wins.

## Consequences

Every larger change starts with reading the ADRs of the area.

## Alternatives considered

- **Keeping SPEC.md current** – mixes plans, decisions and the current state.
