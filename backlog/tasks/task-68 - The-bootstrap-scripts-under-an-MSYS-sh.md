---
id: TASK-68
title: The bootstrap scripts under an MSYS sh
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:47Z'
labels:
  - windows-export
  - windows
  - repo-ci
dependencies: []
type: chore
ordinal: 136000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`bootstrap/bootstrap.sh`, `bootstrap/export.sh` and `bootstrap/check.sh` have run on Linux only, and the export's generated scripts need `sh` on Windows.

Needs a Windows machine with GHC, `ninja` and an MSYS `sh`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `bootstrap.sh`, `export.sh` and `check.sh` run under an MSYS `sh` on Windows
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
