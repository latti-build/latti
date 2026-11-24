---
id: TASK-67
title: latti build on Windows
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:46Z'
labels:
  - windows-export
  - windows
  - engine
dependencies: []
type: chore
ordinal: 135000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti build`, the engine's own run of the graph, has not been run on Windows at all.

Needs a Windows machine with GHC, `ninja` and an MSYS `sh`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 On Windows, `latti build` builds this repository and the `latti-projects` fixtures
- [ ] #2 A second `latti build` there runs nothing
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
