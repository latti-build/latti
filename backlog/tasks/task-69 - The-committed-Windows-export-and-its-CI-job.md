---
id: TASK-69
title: The committed Windows export and its CI job
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:48Z'
labels:
  - windows-export
  - windows
  - repo-ci
dependencies:
  - TASK-68
  - TASK-29
type: chore
ordinal: 137000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The export is made with `--locked`, and `latti.lock` covers the host's platform only: on Windows the plan adds `temporary` and `zlib-clib`. So a committed Windows export waits for a lock that covers Windows (`DESIGN.md` §5, universal resolution, TASK-29; the declared platforms, TASK-28).

Needs a Windows machine with GHC, `ninja` and an MSYS `sh`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A Windows export is committed under `bootstrap/`, made with `--locked` from the one `latti.lock`
- [ ] #2 The `bootstrap` workflow has a Windows job, and its fixpoint check passes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
